import 'dart:async';

import 'package:geolocator/geolocator.dart';

import '../utils/app_logger.dart';
import '../utils/platform_info.dart';

enum PhoneLocationAccess { granted, serviceOff, denied, approximate }

class PhoneFix {
  final double latitude;
  final double longitude;
  final double accuracy;
  final DateTime fixTime;
  final DateTime receivedAt;

  const PhoneFix({
    required this.latitude,
    required this.longitude,
    required this.accuracy,
    required this.fixTime,
    required this.receivedAt,
  });

  /// Recent and accurate enough to publish.
  bool usableAt(DateTime now) =>
      accuracy <= 50 &&
      now.difference(receivedAt) <= const Duration(seconds: 60) &&
      now.difference(fixTime) <= const Duration(minutes: 2);
}

/// The phone's own GPS. On Android the stream runs its own location
/// foreground service so it continues with the screen locked.
class PhoneLocation {
  StreamSubscription<Position>? _subscription;
  PhoneFix? latest;

  static Future<PhoneLocationAccess> access() => _access(request: false);

  /// Shows the system permission prompt if needed.
  static Future<PhoneLocationAccess> request() => _access(request: true);

  static Future<PhoneLocationAccess> _access({required bool request}) async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        return PhoneLocationAccess.serviceOff;
      }
      var permission = await Geolocator.checkPermission();
      if (request && permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission != LocationPermission.whileInUse &&
          permission != LocationPermission.always) {
        return PhoneLocationAccess.denied;
      }
      if (await Geolocator.getLocationAccuracy() ==
          LocationAccuracyStatus.reduced) {
        return PhoneLocationAccess.approximate;
      }
      return PhoneLocationAccess.granted;
    } catch (e) {
      appLogger.warn('Phone location unavailable: $e');
      return PhoneLocationAccess.denied;
    }
  }

  void start({
    required String notificationTitle,
    required String notificationText,
    required void Function() onFix,
  }) {
    if (_subscription != null) return;
    final LocationSettings settings = PlatformInfo.isAndroid
        ? AndroidSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 0,
            intervalDuration: const Duration(seconds: 10),
            foregroundNotificationConfig: ForegroundNotificationConfig(
              notificationTitle: notificationTitle,
              notificationText: notificationText,
              enableWakeLock: true,
              setOngoing: true,
            ),
          )
        : const LocationSettings(accuracy: LocationAccuracy.high);
    _subscription = Geolocator.getPositionStream(locationSettings: settings)
        .listen(
          (position) {
            latest = PhoneFix(
              latitude: position.latitude,
              longitude: position.longitude,
              accuracy: position.accuracy,
              fixTime: position.timestamp,
              receivedAt: DateTime.now(),
            );
            onFix();
          },
          onError: (Object error) {
            appLogger.warn('Phone location stream failed: $error');
            unawaited(stop()); // The next tick starts it again.
          },
        );
  }

  Future<void> stop() async {
    final subscription = _subscription;
    _subscription = null;
    latest = null;
    await subscription?.cancel();
  }
}
