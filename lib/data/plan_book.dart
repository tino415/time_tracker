import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/block.dart';
import '../domain/plan.dart';
import '../domain/plan_day.dart';
import 'database.dart';
import 'providers.dart';

/// Every day of the plan with the blocks that were started from it.
class PlanBook {
  const PlanBook({required this.lines, required this.blocks, required this.activitiesById});

  final List<PlanLine> lines;

  /// Newest first: the running one and those that carry a line.
  final List<Block> blocks;
  final Map<String, Activity> activitiesById;

  Activity activityOf(PlanLine line) => activitiesById[line.activityId]!;

  PlannedDay todayAt(DateTime now) => dayAt(planDayOf(now), now);

  PlannedDay dayAt(String day, DateTime now) => PlannedDay.of(
    day: day,
    lines: lines,
    blocks: blocks,
    activityIds: activitiesById.keys.toSet(),
    now: now,
  );

  /// What comes after [current] once its planned time is up, for its alert.
  String? nextForAlertOf(Block? current) {
    final plannedEnd = current?.change.plannedEnd;
    final next = plannedEnd == null ? null : todayAt(plannedEnd).next;
    return next == null ? null : nextForAlert(activityOf(next).name, next.minutes);
  }

  LeftLines? leftAt(DateTime now) => leftFromLastDay(
    today: planDayOf(now),
    lines: lines,
    blocks: blocks,
    activityIds: activitiesById.keys.toSet(),
    now: now,
  );

  List<Block> blocksOf(PlanLine line) => [
    for (final block in blocks)
      if (isBlockOf(line, block)) block,
  ];
}

/// Null until all of it is loaded: with only the lines there, every one of them
/// would look as if it still waited.
final planBookProvider = Provider<PlanBook?>((ref) {
  final lines = ref.watch(planLinesStreamProvider).valueOrNull;
  if (lines == null || !ref.watch(timelineLoadedProvider)) return null;
  return PlanBook(
    lines: lines,
    blocks: [
      for (final block in ref.watch(blocksProvider))
        if (block.isOpen || block.change.planLineId != null) block,
    ],
    activitiesById: ref.watch(activitiesByIdProvider),
  );
});
