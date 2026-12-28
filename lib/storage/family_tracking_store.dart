import 'dart:convert';

import '../helpers/family_publish_policy.dart';
import 'prefs_manager.dart';

class FamilyTrackingConfig {
  /// [Channel.storageId] of the family channel, so it survives slot moves.
  final String? channelId;
  final bool share;
  final int intervalMinutes;

  /// Trail length shown on the map; 0 shows all history.
  final int trailHours;
  final DateTime? clearedBefore;
  final PositionE6? lastSent;
  final DateTime? lastSentAt;

  const FamilyTrackingConfig({
    this.channelId,
    this.share = false,
    this.intervalMinutes = 5,
    this.trailHours = 24,
    this.clearedBefore,
    this.lastSent,
    this.lastSentAt,
  });

  FamilyTrackingConfig copyWith({
    bool? share,
    int? intervalMinutes,
    int? trailHours,
    DateTime? clearedBefore,
    PositionE6? lastSent,
    DateTime? lastSentAt,
  }) => FamilyTrackingConfig(
    channelId: channelId,
    share: share ?? this.share,
    intervalMinutes: intervalMinutes ?? this.intervalMinutes,
    trailHours: trailHours ?? this.trailHours,
    clearedBefore: clearedBefore ?? this.clearedBefore,
    lastSent: lastSent ?? this.lastSent,
    lastSentAt: lastSentAt ?? this.lastSentAt,
  );

  Map<String, dynamic> toJson() => {
    'channelId': channelId,
    'share': share,
    'intervalMinutes': intervalMinutes,
    'trailHours': trailHours,
    'clearedBefore': clearedBefore?.millisecondsSinceEpoch,
    'lastLat': lastSent?.latitude,
    'lastLon': lastSent?.longitude,
    'lastSentAt': lastSentAt?.millisecondsSinceEpoch,
  };

  factory FamilyTrackingConfig.fromJson(Map<String, dynamic> json) {
    DateTime? time(Object? ms) =>
        ms is int ? DateTime.fromMillisecondsSinceEpoch(ms) : null;
    final lat = json['lastLat'];
    final lon = json['lastLon'];
    final interval = json['intervalMinutes'];
    return FamilyTrackingConfig(
      channelId: json['channelId'] as String?,
      share: json['share'] as bool? ?? false,
      intervalMinutes: interval is int && interval >= 1 ? interval : 5,
      trailHours: json['trailHours'] as int? ?? 24,
      clearedBefore: time(json['clearedBefore']),
      lastSent: lat is int && lon is int
          ? (latitude: lat, longitude: lon)
          : null,
      lastSentAt: time(json['lastSentAt']),
    );
  }
}

/// Stored per radio, keyed by the first 10 hex chars of its public key.
class FamilyTrackingStore {
  String _key(String publicKeyHex) =>
      'family_tracking_${publicKeyHex.substring(0, 10)}';

  FamilyTrackingConfig load(String publicKeyHex) {
    final raw = PrefsManager.instance.getString(_key(publicKeyHex));
    if (raw == null) return const FamilyTrackingConfig();
    try {
      return FamilyTrackingConfig.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (_) {
      return const FamilyTrackingConfig();
    }
  }

  Future<void> save(String publicKeyHex, FamilyTrackingConfig config) async {
    await PrefsManager.instance.setString(
      _key(publicKeyHex),
      jsonEncode(config.toJson()),
    );
  }
}
