import 'package:latlong2/latlong.dart';

import 'location_message.dart';

typedef PositionE6 = ({int latitude, int longitude});

enum PublishDecision { publish, noFreshFix, unmoved }

/// Movement below this is treated as GPS noise.
const double familyMinMoveMeters = 25;

/// A member who has not moved is re-announced this often.
const Duration familyHeartbeat = Duration(minutes: 30);

/// The radio reports coordinates with no fix flag or fix time, and keeps
/// returning the last (or a saved, or a hand-entered) position without a fix.
/// A live receiver jitters, so a position is only trusted when it changed
/// between [probe] and [current].
PublishDecision decidePublish({
  required PositionE6 probe,
  required PositionE6 current,
  required PositionE6? lastSent,
  required DateTime? lastSentAt,
  required DateTime now,
}) {
  if (!isValidCoordinateE6(current.latitude, current.longitude) ||
      probe == current) {
    return PublishDecision.noFreshFix;
  }
  if (lastSent == null || lastSentAt == null) return PublishDecision.publish;
  if (current == lastSent) return PublishDecision.unmoved;
  final moved = const Distance().as(
    LengthUnit.Meter,
    LatLng(lastSent.latitude / 1e6, lastSent.longitude / 1e6),
    LatLng(current.latitude / 1e6, current.longitude / 1e6),
  );
  if (moved >= familyMinMoveMeters ||
      now.difference(lastSentAt) >= familyHeartbeat) {
    return PublishDecision.publish;
  }
  return PublishDecision.unmoved;
}
