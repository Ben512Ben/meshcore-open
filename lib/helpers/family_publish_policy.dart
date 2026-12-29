import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

typedef PositionE6 = ({int latitude, int longitude});

/// Movement below this is treated as GPS noise.
const double familyMinMoveMeters = 25;

/// A member who has not moved is re-announced this often.
const Duration familyHeartbeat = Duration(minutes: 30);

/// Time between attempts while no repeater has been heard.
const Duration familyRetryEvery = Duration(minutes: 1);

/// Retries allowed while standing still and unheard.
const int familyMaxStillRetries = 5;

/// The send round in progress or last completed.
class SendRound {
  /// Where the sender stood when the round (or latest movement) began.
  final PositionE6 anchor;

  /// Latest attempt.
  final DateTime at;

  /// A repeater was heard passing the message on.
  final bool heard;
  final int stillRetries;

  const SendRound({
    required this.anchor,
    required this.at,
    this.heard = false,
    this.stillRetries = 0,
  });

  SendRound asHeard() => SendRound(
    anchor: anchor,
    at: at,
    heard: true,
    stillRetries: stillRetries,
  );
}

/// The round to record if [position] should be sent now, or null to wait.
SendRound? nextSend({
  required SendRound? last,
  required PositionE6 position,
  required double accuracyMeters,
  required DateTime now,
  required Duration interval,
}) {
  final fresh = SendRound(anchor: position, at: now);
  if (last == null) return fresh;
  var since = now.difference(last.at);
  if (since.isNegative) since = familyHeartbeat; // Clock was moved back.
  final moved =
      const Distance().as(
        LengthUnit.Meter,
        LatLng(last.anchor.latitude / 1e6, last.anchor.longitude / 1e6),
        LatLng(position.latitude / 1e6, position.longitude / 1e6),
      ) >=
      math.max(familyMinMoveMeters, accuracyMeters);

  if (last.heard) {
    if (since < interval) return null;
    return moved || since >= familyHeartbeat ? fresh : null;
  }
  if (since < familyRetryEvery) return null;
  if (moved) return fresh;
  if (last.stillRetries < familyMaxStillRetries) {
    return SendRound(
      anchor: last.anchor,
      at: now,
      stillRetries: last.stillRetries + 1,
    );
  }
  return since >= familyHeartbeat ? fresh : null;
}
