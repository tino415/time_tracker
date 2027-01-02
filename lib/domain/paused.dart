import '../format.dart';
import 'block.dart';
import 'plan.dart';

/// Marked, closed, and still naming something that can be started again.
bool isPaused(Block block) =>
    block.change.paused == true && !block.isOpen && block.activities.isNotEmpty;

List<Block> pausedBlocks(List<Block> newestFirst) => [
  for (final block in newestFirst)
    if (isPaused(block)) block,
];

/// What was left of the plan when [paused] closed, or null when nothing was:
/// no plan, or one that was already up.
Duration? timeLeftOf(Block paused) {
  final plannedEnd = paused.change.plannedEnd;
  final end = paused.end;
  if (plannedEnd == null || end == null || isPlanOver(plannedEnd, end)) return null;
  return plannedEnd.difference(end);
}

DateTime? plannedEndIfBroughtBackAt(DateTime at, Block paused) {
  final left = timeLeftOf(paused);
  return left == null ? null : at.add(left);
}

/// `30m left · 09:35`, where the time is when the block was paused.
String pausedRowText(Block paused, DateTime now) =>
    [?timeLeftText(paused), formatTimestamp(paused.end!, now)].join(' · ');

/// `30m left` or `time is up`, or null for a block that had no plan.
String? timeLeftText(Block paused) {
  final plannedEnd = paused.change.plannedEnd;
  if (plannedEnd == null) return null;
  return timeLeftOf(paused) == null ? 'time is up' : '${timeUntil(plannedEnd, paused.end!)} left';
}
