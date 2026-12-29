import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../connector/meshcore_connector.dart';
import '../helpers/family_publish_policy.dart';
import '../helpers/location_message.dart';
import '../l10n/app_localizations.dart';
import '../models/channel.dart';
import '../storage/family_tracking_store.dart';
import '../utils/app_logger.dart';
import 'phone_location.dart';

enum FamilyTrackingStatus {
  off,
  waitingForRadio,
  channelMissing,
  noPermission,
  locationOff,
  approximate,
  waitingForFix,
  waitingHeard,
  heard,
  unmoved,
  gaveUp,
  sendFailed,
}

/// Publishes the phone's position to the family channel.
class FamilyTrackingService extends ChangeNotifier {
  FamilyTrackingService(this._connector) {
    _connector.addListener(_onConnectorChanged);
    _onConnectorChanged();
    // Short ticks against the wall clock, so a tick delayed by Android
    // power saving is made up on the next one.
    _ticker = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(_tick()),
    );
  }

  final MeshCoreConnector _connector;
  final FamilyTrackingStore _store = FamilyTrackingStore();
  final PhoneLocation _phone = PhoneLocation();
  late final Timer _ticker;

  String _radioKey = '';
  FamilyTrackingConfig _config = const FamilyTrackingConfig();
  FamilyTrackingStatus _status = FamilyTrackingStatus.off;
  bool _busy = false;
  bool _disposed = false;

  /// Message texts sent since the last one a repeater passed on.
  final List<String> _pending = [];

  /// Bumped whenever settings change, to abandon work already in flight.
  int _generation = 0;

  FamilyTrackingConfig get config => _config;
  FamilyTrackingStatus get status => _status;
  PhoneFix? get phoneFix => _phone.latest;

  bool isFamilyChannel(Channel channel) =>
      _config.channelId != null && channel.storageId == _config.channelId;

  Future<void> setChannel(Channel? channel) => _update(
    FamilyTrackingConfig(
      channelId: channel?.storageId,
      intervalMinutes: _config.intervalMinutes,
      trailHours: _config.trailHours,
    ),
  );

  /// Turning sharing on starts a new round, so a position goes out promptly.
  Future<void> setShare(bool share) =>
      _update(_config.copyWith(share: share, clearRound: share));

  Future<void> setIntervalMinutes(int minutes) =>
      _update(_config.copyWith(intervalMinutes: minutes));

  Future<void> setTrailHours(int hours) =>
      _update(_config.copyWith(trailHours: hours));

  Future<void> clearTrails() =>
      _update(_config.copyWith(clearedBefore: DateTime.now()));

  Future<void> _update(FamilyTrackingConfig next) async {
    if (_radioKey.isEmpty) return;
    final restart =
        next.channelId != _config.channelId || next.share != _config.share;
    _config = next;
    _connector.familyChannelId = next.channelId;
    if (restart) {
      _generation++;
      _pending.clear();
      _status = next.share
          ? FamilyTrackingStatus.waitingForFix
          : FamilyTrackingStatus.off;
    }
    notifyListeners();
    await _store.save(_radioKey, next);
    unawaited(_tick());
  }

  void _onConnectorChanged() {
    final key = _connector.selfPublicKeyHex;
    if (key.length >= 10 && key != _radioKey) {
      _radioKey = key;
      _config = _store.load(key);
      _connector.familyChannelId = _config.channelId;
      _generation++;
      _pending.clear();
      notifyListeners();
    }
    _checkHeard();
  }

  /// A repeat of any message in [_pending] means a repeater has the position.
  void _checkHeard() {
    final round = _config.round;
    final channel = _familyChannel();
    if (_pending.isEmpty || round == null || channel == null) return;
    final heard = _connector
        .getChannelMessages(channel)
        .any(
          (m) =>
              m.isOutgoing && m.repeatCount > 0 && _pending.contains(m.text),
        );
    if (!heard) return;
    _pending.clear();
    _config = _config.copyWith(round: round.asHeard());
    unawaited(_store.save(_radioKey, _config));
    _status = FamilyTrackingStatus.heard;
    notifyListeners();
  }

  void _setStatus(FamilyTrackingStatus status) {
    if (_disposed || _status == status) return;
    _status = status;
    notifyListeners();
  }

  Channel? _familyChannel() {
    for (final channel in _connector.channels) {
      if (isFamilyChannel(channel) && channel.isPrivateChannel) return channel;
    }
    return null;
  }

  Future<void> _tick() async {
    if (_busy || _disposed) return;
    _busy = true;
    try {
      await _run();
    } catch (e) {
      appLogger.warn('Family tracking update failed: $e');
      _setStatus(FamilyTrackingStatus.sendFailed);
    } finally {
      _busy = false;
    }
  }

  Future<void> _run() async {
    final generation = _generation;
    if (!_config.share || _config.channelId == null) {
      await _phone.stop();
      _setStatus(FamilyTrackingStatus.off);
      return;
    }
    final access = await PhoneLocation.access();
    if (generation != _generation) return;
    if (access != PhoneLocationAccess.granted) {
      await _phone.stop();
      _setStatus(switch (access) {
        PhoneLocationAccess.serviceOff => FamilyTrackingStatus.locationOff,
        PhoneLocationAccess.approximate => FamilyTrackingStatus.approximate,
        _ => FamilyTrackingStatus.noPermission,
      });
      return;
    }
    final l10n = await AppLocalizations.delegate.load(
      basicLocaleListResolution(
        ui.PlatformDispatcher.instance.locales,
        AppLocalizations.supportedLocales,
      ),
    );
    if (generation != _generation || _disposed) return;
    // Keeps running through radio dropouts: Android will not start a location
    // service from the background.
    _phone.start(
      notificationTitle: l10n.family_title,
      notificationText: l10n.family_sharing,
      onFix: () {
        if (!_disposed) notifyListeners();
      },
    );

    if (!_connector.isConnected) {
      _setStatus(FamilyTrackingStatus.waitingForRadio);
      return;
    }
    final channel = _familyChannel();
    if (channel == null) {
      _setStatus(FamilyTrackingStatus.channelMissing);
      return;
    }
    final fix = _phone.latest;
    final now = DateTime.now();
    if (fix == null || !fix.usableAt(now)) {
      _setStatus(FamilyTrackingStatus.waitingForFix);
      return;
    }
    final next = nextSend(
      last: _config.round,
      position: _positionOf(fix),
      accuracyMeters: fix.accuracy,
      now: now,
      interval: Duration(minutes: _config.intervalMinutes),
    );
    if (next == null) {
      _setStatus(_idleStatus(now));
      return;
    }
    await _send(channel, fix, next);
  }

  PositionE6 _positionOf(PhoneFix fix) => (
    latitude: (fix.latitude * 1e6).round(),
    longitude: (fix.longitude * 1e6).round(),
  );

  FamilyTrackingStatus _idleStatus(DateTime now) {
    final round = _config.round;
    if (round == null) return FamilyTrackingStatus.waitingForFix;
    if (round.heard) {
      return now.difference(round.at) <
              Duration(minutes: _config.intervalMinutes)
          ? FamilyTrackingStatus.heard
          : FamilyTrackingStatus.unmoved;
    }
    return round.stillRetries >= familyMaxStillRetries
        ? FamilyTrackingStatus.gaveUp
        : FamilyTrackingStatus.waitingHeard;
  }

  Future<void> _send(Channel channel, PhoneFix fix, SendRound round) async {
    final generation = _generation;
    final position = _positionOf(fix);
    final text = encodeLocationMessage(
      position.latitude,
      position.longitude,
      DateTime.now(),
    );
    // Recorded before sending, so a failure is also retried a minute later
    // and a fast repeat finds the round in place.
    _config = _config.copyWith(round: round);
    _pending.add(text);
    if (_pending.length > 30) _pending.removeAt(0);
    _setStatus(FamilyTrackingStatus.waitingHeard);
    await _store.save(_radioKey, _config);
    if (generation != _generation) return;
    await _connector.sendChannelMessage(channel, text, allowResend: false);
  }

  /// Sends the current position without waiting. False if that is not
  /// possible right now.
  Future<bool> sendNow() async {
    final channel = _familyChannel();
    final fix = _phone.latest;
    final now = DateTime.now();
    if (_busy ||
        !_config.share ||
        !_connector.isConnected ||
        channel == null ||
        fix == null ||
        !fix.usableAt(now)) {
      return false;
    }
    _busy = true;
    try {
      await _send(channel, fix, SendRound(anchor: _positionOf(fix), at: now));
      return true;
    } catch (e) {
      appLogger.warn('Family tracking send failed: $e');
      _setStatus(FamilyTrackingStatus.sendFailed);
      return false;
    } finally {
      _busy = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker.cancel();
    unawaited(_phone.stop());
    _connector.removeListener(_onConnectorChanged);
    super.dispose();
  }
}
