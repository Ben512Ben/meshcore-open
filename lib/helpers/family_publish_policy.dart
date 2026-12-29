import 'package:latlong2/latlong.dart';

import 'location_message.dart';

typedef PositionE6 = ({int latitude, int longitude});

enum PublishDecision { publish, noFreshFix, unmoved }

/// Movement below this is treated as GPS noise.
const double familyMinMoveMeters = 25;

/// A member who has not moved is re-announced this often.
const Duration familyHeartbeat = Duration(minutes: 30);

/// The radio reports coordinates with no fix flag or fix time. A position
/// [familyMinMoveMeters] or more from the last one sent is taken as new.
/// Otherwise (and for the first send) it must have changed between [probe]
/// and [current], so a frozen position is never re-announced.
PublishDecision decidePublish({
  required PositionE6 probe,
  required PositionE6 current,
  required PositionE6? lastSent,
  required DateTime? lastSentAt,
  required DateTime now,
}) {
  if (!isValidCoordinateE6(current.latitude, current.longitude)) {
    return PublishDecision.noFreshFix;
  }
  final live = probe != current;
  if (lastSent == null || lastSentAt == null) {
    return live ? PublishDecision.publish : PublishDecision.noFreshFix;
  }
  final moved = const Distance().as(
    LengthUnit.Meter,
    LatLng(lastSent.latitude / 1e6, lastSent.longitude / 1e6),
    LatLng(current.latitude / 1e6, current.longitude / 1e6),
  );
  if (moved >= familyMinMoveMeters) return PublishDecision.publish;
  if (!live) return PublishDecision.noFreshFix;
  if (current != lastSent && now.difference(lastSentAt) >= familyHeartbeat) {
    return PublishDecision.publish;
  }
  return PublishDecision.unmoved;
}
