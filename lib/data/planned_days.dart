import '../domain/block.dart';
import '../domain/plan_day.dart';
import '../domain/routine_step.dart';
import 'database.dart';
import 'repositories.dart';

/// Where the controller reads which line is next: the plan on the phone and the
/// web, what the phone sent on the watch.
abstract class NextLineSource {
  Future<PlanLine?> nextLineAt(DateTime now);
  Future<PlanLine?> lineById(String syncId);
}

/// A day of the plan read once from the database, for a write that depends on
/// it. The screens follow the providers instead.
class PlannedDays implements NextLineSource {
  PlannedDays(this._activities, this._changes, this._plan);

  final ActivityRepository _activities;
  final ChangeRepository _changes;
  final PlanRepository _plan;

  @override
  Future<PlanLine?> nextLineAt(DateTime now) async => (await load(planDayOf(now), now)).next;

  @override
  Future<PlanLine?> lineById(String syncId) => _plan.lineById(syncId);

  /// [steps] without those whose activity was deleted.
  Future<List<RoutineStep>> stillPossible(List<RoutineStep> steps) async {
    final ids = {for (final activity in await _activities.loadActivities()) activity.syncId};
    return [
      for (final step in steps)
        if (ids.contains(step.activityId)) step,
    ];
  }

  /// [day] as it would be without the lines [without].
  Future<PlannedDay> load(String day, DateTime now, {Set<String> without = const {}}) async {
    final activities = await _activities.loadActivities();
    final lines = [
      for (final line in await _plan.loadLines())
        if (line.day == day && !without.contains(line.syncId)) line,
    ];
    return PlannedDay.of(
      day: day,
      lines: lines,
      blocks: await _blocksSinceTheFirstOf(lines, activities),
      activityIds: {for (final activity in activities) activity.syncId},
      now: now,
    );
  }

  Future<List<Block>> _blocksSinceTheFirstOf(
    List<PlanLine> lines,
    List<Activity> activities,
  ) async {
    final own = await _changes.loadChangesOfLines([for (final line in lines) line.syncId]);
    final starts = [for (final change in own) change.changedAt]..sort();
    final changes = starts.isEmpty
        ? await _changes.loadChanges(limit: 1)
        : await _changes.loadChanges(since: starts.first);
    return deriveBlocks(
      changes: changes,
      activityIdsByChange: await _changes.activityIdsForChanges([
        for (final change in changes) change.syncId,
      ]),
      activitiesById: {for (final activity in activities) activity.syncId: activity},
    );
  }
}
