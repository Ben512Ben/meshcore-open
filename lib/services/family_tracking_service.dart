import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../connector/meshcore_connector.dart';
import '../helpers/family_publish_policy.dart';
import '../helpers/location_message.dart';
import '../models/channel.dart';
import '../storage/family_tracking_store.dart';
import '../utils/app_logger.dart';

enum FamilyTrackingStatus {
  off,
  waitingForRadio,
  channelMissing,
  noGps,
  gpsOff,
  acquiring,
  noFreshFix,
  unmoved,
  sent,
  sendFailed,
}

/// Samples the radio's GPS on a schedule and publishes to the family channel.
class FamilyTrackingService extends ChangeNotifier {
  FamilyTrackingService(this._connector) {
    _connector.addListener(_onConnectorChanged);
    _onConnectorChanged();
    // Short ticks against the wall clock, so a tick delayed by Android
    // power saving is made up on the next one.
    _ticker = Timer.periodic(
      const Duration(seconds: 10),
      (_) => unawaited(_runIfDue()),
    );
  }

  final MeshCoreConnector _connector;
  final FamilyTrackingStore _store = FamilyTrackingStore();
  final Random _random = Random();
  late final Timer _ticker;

  String _radioKey = '';
  FamilyTrackingConfig _config = const FamilyTrackingConfig();
  FamilyTrackingStatus _status = FamilyTrackingStatus.off;
  DateTime? _nextAttempt;
  bool _running = false;
  bool _disposed = false;

  /// Bumped whenever settings change, to abandon a cycle already in flight.
  int _generation = 0;

  FamilyTrackingConfig get config => _config;
  FamilyTrackingStatus get status => _status;

  /// The radio's position at the last read, whether or not it was sent.
  PositionE6? get lastReading => _lastReading;
  DateTime? get lastReadingAt => _lastReadingAt;
  PositionE6? _lastReading;
  DateTime? _lastReadingAt;

  void _recordReading(PositionE6 reading) {
    _lastReading = reading;
    _lastReadingAt = DateTime.now();
    if (!_disposed) notifyListeners();
  }

  bool isFamilyChannel(Channel channel) =>
      _config.channelId != null && channel.storageId == _config.channelId;

  Future<void> setChannel(Channel? channel) => _update(
    FamilyTrackingConfig(
      channelId: channel?.storageId,
      intervalMinutes: _config.intervalMinutes,
      trailHours: _config.trailHours,
    ),
  );

  Future<void> setShare(bool share) => _update(_config.copyWith(share: share));

  Future<void> setIntervalMinutes(int minutes) =>
      _update(_config.copyWith(intervalMinutes: minutes));

  Future<void> setTrailHours(int hours) =>
      _update(_config.copyWith(trailHours: hours));

  Future<void> clearTrails() =>
      _update(_config.copyWith(clearedBefore: DateTime.now()));

  Future<void> _update(FamilyTrackingConfig next) async {
    if (_radioKey.isEmpty) return;
    final restart =
        next.channelId != _config.channelId ||
        next.share != _config.share ||
        next.intervalMinutes != _config.intervalMinutes;
    _config = next;
    _connector.familyChannelId = next.channelId;
    if (restart) {
      _generation++;
      _nextAttempt = null;
      if (!next.share) _status = FamilyTrackingStatus.off;
    }
    notifyListeners();
    await _store.save(_radioKey, next);
    if (restart) unawaited(_runIfDue());
  }

  void _onConnectorChanged() {
    final key = _connector.selfPublicKeyHex;
    if (key.length < 10 || key == _radioKey) return;
    _radioKey = key;
    _lastReading = null;
    _lastReadingAt = null;
    _config = _store.load(key);
    _connector.familyChannelId = _config.channelId;
    _generation++;
    _nextAttempt = null;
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

  /// The reason nothing can be sampled right now, or null when ready.
  FamilyTrackingStatus? _blocker() {
    if (!_config.share || _config.channelId == null) {
      return FamilyTrackingStatus.off;
    }
    if (!_connector.isConnected) return FamilyTrackingStatus.waitingForRadio;
    if (_familyChannel() == null) return FamilyTrackingStatus.channelMissing;
    final vars = _connector.currentCustomVars;
    if (vars == null) return FamilyTrackingStatus.waitingForRadio;
    if (!vars.containsKey('gps')) return FamilyTrackingStatus.noGps;
    if (vars['gps'] != '1') return FamilyTrackingStatus.gpsOff;
    return null;
  }

  Future<void> _runIfDue() async {
    if (_running || _disposed) return;
    final blocker = _blocker();
    if (blocker != null) {
      _setStatus(blocker);
      return;
    }
    final start = DateTime.now();
    final interval = Duration(minutes: _config.intervalMinutes);
    if (_nextAttempt != null && start.isBefore(_nextAttempt!)) return;
    // Survives restarts and reconnects, so neither causes an extra send.
    final lastSentAt = _config.lastSentAt;
    if (lastSentAt != null) {
      final since = start.difference(lastSentAt);
      if (!since.isNegative && since < interval) return;
    }

    _running = true;
    try {
      await _cycle(start, interval);
    } catch (e) {
      appLogger.warn('Family tracking update failed: $e');
      _setStatus(FamilyTrackingStatus.sendFailed);
      _nextAttempt = start.add(interval);
    } finally {
      _running = false;
    }
  }

  Future<void> _cycle(DateTime start, Duration interval) async {
    final generation = _generation;
    bool abandoned() =>
        _disposed || generation != _generation || _blocker() != null;

    _setStatus(FamilyTrackingStatus.acquiring);
    // A slow GPS refresh (the app defaults to 15 minutes) leaves the radio
    // reporting an old position, so cap it while sharing. 60 s is the lowest
    // value the Location settings accept.
    final refresh = int.tryParse(
      _connector.currentCustomVars?['gps_interval'] ?? '',
    );
    if (refresh != null && refresh > 60) {
      await _connector.setCustomVar('gps_interval:60');
      if (abandoned()) return;
    }
    final probe = await _connector.readDeviceLocation();
    if (probe == null) {
      _nextAttempt = start.add(const Duration(minutes: 1));
      return;
    }
    if (abandoned()) return;
    _recordReading(probe);

    // Wait long enough for the radio to refresh its position at least once.
    final gpsSeconds =
        int.tryParse(_connector.currentCustomVars?['gps_interval'] ?? '') ?? 0;
    final gap = max(20, min(gpsSeconds + 5, interval.inSeconds ~/ 2));
    await Future<void>.delayed(Duration(seconds: gap));
    if (abandoned()) return;
    final current = await _connector.readDeviceLocation();
    if (current == null) {
      _nextAttempt = start.add(const Duration(minutes: 1));
      return;
    }
    if (abandoned()) return;
    final sampledAt = DateTime.now();
    _recordReading(current);

    // Jitter keeps family radios from settling into the same send slot.
    _nextAttempt = start.add(
      interval + Duration(seconds: _random.nextInt(15)),
    );

    final decision = decidePublish(
      probe: probe,
      current: current,
      lastSent: _config.lastSent,
      lastSentAt: _config.lastSentAt,
      now: sampledAt,
    );
    if (decision != PublishDecision.publish) {
      _setStatus(
        decision == PublishDecision.unmoved
            ? FamilyTrackingStatus.unmoved
            : FamilyTrackingStatus.noFreshFix,
      );
      return;
    }

    await Future<void>.delayed(Duration(seconds: _random.nextInt(10)));
    if (abandoned()) return;
    await _connector.sendChannelMessage(
      _familyChannel()!,
      encodeLocationMessage(current.latitude, current.longitude, sampledAt),
      allowResend: false,
    );
    if (generation != _generation) return;
    _config = _config.copyWith(lastSent: current, lastSentAt: sampledAt);
    await _store.save(_radioKey, _config);
    _setStatus(FamilyTrackingStatus.sent);
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker.cancel();
    _connector.removeListener(_onConnectorChanged);
    super.dispose();
  }
}
