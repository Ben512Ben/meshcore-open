import '../models/channel_message.dart';
import 'location_message.dart';

class FamilyMember {
  /// The sender name MeshCore puts on channel messages. Not authenticated.
  final String name;
  final bool isSelf;

  /// Latest known position, kept even when it is older than the trail window.
  final LocationFix latest;

  /// Oldest first.
  final List<LocationFix> trail;
  final int? hops;

  const FamilyMember({
    required this.name,
    required this.isSelf,
    required this.latest,
    required this.trail,
    this.hops,
  });
}

/// Rebuilds every member's trail from channel history. [messages] may repeat
/// and be in any order; the first copy of a (sender, timestamp) wins, so pass
/// the freshest source first.
List<FamilyMember> buildFamilyMembers(
  Iterable<ChannelMessage> messages, {
  required DateTime now,
  DateTime? clearedBefore,
  Duration? window,
  int maxPoints = 200,
}) {
  final seen = <String>{};
  final fixes = <String, List<({LocationFix fix, ChannelMessage message})>>{};
  for (final message in messages) {
    final fix = parseLocationMessage(message.text);
    if (fix == null) continue;
    final key =
        '${message.senderName}\u0000${fix.time.millisecondsSinceEpoch}';
    if (!seen.add(key)) continue;
    if (message.status == ChannelMessageStatus.failed) continue;
    if (clearedBefore != null && !message.receivedAt.isAfter(clearedBefore)) {
      continue;
    }
    // A sender clock far ahead would pin its marker as "latest" forever.
    if (fix.time.difference(message.receivedAt) > const Duration(minutes: 10)) {
      continue;
    }
    (fixes[message.senderName] ??= []).add((fix: fix, message: message));
  }

  final cutoff = window == null ? null : now.subtract(window);
  final members = <FamilyMember>[];
  for (final entry in fixes.entries) {
    final sorted = entry.value
      ..sort((a, b) => a.fix.time.compareTo(b.fix.time));
    var trail = [
      for (final item in sorted)
        if (cutoff == null || !item.fix.time.isBefore(cutoff)) item.fix,
    ];
    if (trail.length > maxPoints) {
      trail = trail.sublist(trail.length - maxPoints);
    }
    members.add(
      FamilyMember(
        name: entry.key,
        isSelf: sorted.any((item) => item.message.isOutgoing),
        latest: sorted.last.fix,
        trail: trail,
        hops: sorted.last.message.pathLength,
      ),
    );
  }
  return members..sort((a, b) => a.name.compareTo(b.name));
}
