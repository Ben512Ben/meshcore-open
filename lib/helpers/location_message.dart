/// Family tracking location text: `ft:<lat>,<lon>,<unix seconds>`.
/// The `ft:` prefix only marks the message as a location update.
const String locationMessagePrefix = 'ft:';

class LocationFix {
  final double latitude;
  final double longitude;
  final DateTime time;

  const LocationFix(this.latitude, this.longitude, this.time);
}

final RegExp _locationPattern = RegExp(
  r'^ft:(-?\d{1,2}\.\d{4,6}),(-?\d{1,3}\.\d{4,6}),(\d{10})$',
);

/// Coordinates are in millionths of a degree, as the radio reports them.
bool isValidCoordinateE6(int latE6, int lonE6) =>
    (latE6 != 0 || lonE6 != 0) &&
    latE6.abs() <= 90000000 &&
    lonE6.abs() <= 180000000;

String encodeLocationMessage(int latE6, int lonE6, DateTime time) =>
    '$locationMessagePrefix${(latE6 / 1e6).toStringAsFixed(6)},'
    '${(lonE6 / 1e6).toStringAsFixed(6)},'
    '${time.millisecondsSinceEpoch ~/ 1000}';

LocationFix? parseLocationMessage(String text) {
  if (!text.startsWith(locationMessagePrefix)) return null;
  final match = _locationPattern.firstMatch(text.trim());
  if (match == null) return null;
  final latitude = double.parse(match.group(1)!);
  final longitude = double.parse(match.group(2)!);
  if (!isValidCoordinateE6(
    (latitude * 1e6).round(),
    (longitude * 1e6).round(),
  )) {
    return null;
  }
  return LocationFix(
    latitude,
    longitude,
    DateTime.fromMillisecondsSinceEpoch(int.parse(match.group(3)!) * 1000),
  );
}
