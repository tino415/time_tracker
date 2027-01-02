import '../data/database.dart';
import '../format.dart';
import 'block.dart';

const noAlertText = 'no alert on this device';

/// The one notification a planned block is due, and what identifies it.
class PlanAlert {
  const PlanAlert({
    required this.changeId,
    required this.startedAt,
    required this.endsAt,
    required this.title,
    required this.body,
  });

  final String changeId;
  final DateTime startedAt;
  final DateTime endsAt;
  final String title;
  final String body;

  bool isFor(Block? block) =>
      block != null &&
      block.isOpen &&
      block.change.syncId == changeId &&
      block.change.plannedEnd == endsAt;

  @override
  bool operator ==(Object other) =>
      other is PlanAlert &&
      other.changeId == changeId &&
      other.startedAt == startedAt &&
      other.endsAt == endsAt &&
      other.title == title &&
      other.body == body;

  @override
  int get hashCode => Object.hash(changeId, startedAt, endsAt, title, body);
}

/// The alert [current] is still due, or null for a block that is closed, tracks
/// nothing, has no plan, or is already past it. [next] is what the plan of the
/// day has at the end, as [nextForAlert] writes it.
PlanAlert? planAlertFor(Block? current, DateTime now, {String? next}) {
  final end = current?.change.plannedEnd;
  if (current == null || !current.isOpen || current.activities.isEmpty) return null;
  if (end == null || isPlanOver(end, now)) return null;
  return PlanAlert(
    changeId: current.change.syncId,
    startedAt: current.start,
    endsAt: end,
    title: planAlertTitle(current.activities),
    body: planAlertBody(end, next: next),
  );
}

String planAlertTitle(List<Activity> activities) =>
    '${activities.map((a) => a.name).join(' + ')} · planned time is up';

String planAlertBody(DateTime plannedEnd, {String? next}) => [
  'Planned until ${formatTimeOfDay(plannedEnd)}.',
  if (next != null) 'Next: $next.',
  'Still tracking.',
].join(' ');

/// `Walk, 20m`.
String nextForAlert(String name, int? minutes) =>
    minutes == null ? name : '$name, ${formatPlannedSpan(Duration(minutes: minutes))}';

bool isPlanOver(DateTime plannedEnd, DateTime now) => !plannedEnd.isAfter(now);

/// The card's line about the plan of [block], which must have one.
///
/// Minutes left round up and minutes over round down, so "1m left" never reads
/// as nothing left and "1m over" is a whole minute.
String planRowText(Block block, DateTime now) {
  final end = block.change.plannedEnd!;
  final until = 'until ${formatTimestamp(end, now)}';
  if (!isPlanOver(end, now)) return '$until · ${timeUntil(end, now)} left';

  final over = now.difference(end);
  if (over < const Duration(minutes: 1)) return 'planned $until · time is up';
  return 'planned $until · ${formatSpan(over)} over';
}

/// Minutes from [now], or a time of day later than [now]; null for anything
/// else. Up to three bare digits are minutes, so a compact time needs all four.
DateTime? parsePlanInput(String input, {required DateTime now}) {
  final text = input.trim();
  if (RegExp(r'^\d{1,3}$').hasMatch(text)) {
    final minutes = int.parse(text);
    return minutes == 0 ? null : now.add(Duration(minutes: minutes));
  }
  final time = parseTimeOfDay(text, onDay: now);
  return time != null && time.isAfter(now) ? time : null;
}

/// `18m`: whole minutes from [now] to [end], rounded up.
String timeUntil(DateTime end, DateTime now) => formatSpan(_roundUpToMinute(end.difference(now)));

Duration _roundUpToMinute(Duration d) =>
    Duration(minutes: (d.inMicroseconds / Duration.microsecondsPerMinute).ceil());
