import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/helpers/family_publish_policy.dart';
import 'package:meshcore_open/helpers/family_trails.dart';
import 'package:meshcore_open/helpers/location_message.dart';
import 'package:meshcore_open/models/channel_message.dart';

final _now = DateTime.fromMillisecondsSinceEpoch(1798430400 * 1000);

ChannelMessage _message(String sender, int secondsAgo) {
  final time = _now.subtract(Duration(seconds: secondsAgo));
  return ChannelMessage(
    senderName: sender,
    text: encodeLocationMessage(-28123456, 153456789, time),
    timestamp: time,
    isOutgoing: false,
  );
}

const _home = (latitude: -28123456, longitude: 153456789);
const _away = (latitude: -28125000, longitude: 153456789);

SendRound? _next(SendRound? last, PositionE6 position) => nextSend(
  last: last,
  position: position,
  accuracyMeters: 10,
  now: _now,
  interval: const Duration(minutes: 5),
);

SendRound _round(int minutesAgo, {bool heard = false, int retries = 0}) =>
    SendRound(
      anchor: _home,
      at: _now.subtract(Duration(minutes: minutesAgo)),
      heard: heard,
      stillRetries: retries,
    );

void main() {
  test('location text round-trips', () {
    final text = encodeLocationMessage(-28123456, 153456789, _now);
    expect(text, 'ft:-28.123456,153.456789,1798430400');
    final fix = parseLocationMessage(text)!;
    expect(fix.latitude, -28.123456);
    expect(fix.longitude, 153.456789);
    expect(fix.time, _now);
  });

  test('ordinary and invalid text is not a location', () {
    for (final text in [
      'hello',
      '-28.123456,153.456789,1798430400',
      'ft:0.000000,0.000000,1798430400',
      'ft:-91.000000,153.000000,1798430400',
      'ft:-28.123456,153.456789',
    ]) {
      expect(parseLocationMessage(text), isNull, reason: text);
    }
  });

  test('trails are per sender, deduplicated and ordered', () {
    final members = buildFamilyMembers([
      _message('Bob', 60),
      _message('Alice', 0),
      _message('Alice', 600),
      _message('Alice', 0),
      _message('Alice', 300),
    ], now: _now);
    expect(members.map((m) => m.name), ['Alice', 'Bob']);
    expect(members.first.trail.length, 3);
    expect(members.first.latest.time, _now);
    expect(members.first.trail.first.time.isBefore(_now), isTrue);
  });

  test('trail window keeps the latest position', () {
    final member = buildFamilyMembers(
      [_message('Bob', 7200)],
      now: _now,
      window: const Duration(hours: 1),
    ).single;
    expect(member.trail, isEmpty);
    expect(member.latest, isNotNull);
  });

  test('heard: waits for the interval, then needs movement or heartbeat', () {
    expect(_next(null, _home), isNotNull);
    expect(_next(_round(4, heard: true), _away), isNull);
    expect(_next(_round(5, heard: true), _away), isNotNull);
    expect(_next(_round(5, heard: true), _home), isNull);
    expect(_next(_round(30, heard: true), _home), isNotNull);
  });

  test('unheard: retries each minute, at most five times while still', () {
    expect(_next(_round(0), _away), isNull);
    expect(_next(_round(1), _home)!.stillRetries, 1);
    expect(_next(_round(1, retries: 4), _home)!.stillRetries, 5);
    expect(_next(_round(1, retries: 5), _home), isNull);
    expect(_next(_round(1, retries: 5), _away)!.stillRetries, 0);
    expect(_next(_round(30, retries: 5), _home), isNotNull);
  });
}
