import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/plan_day.dart';
import '../domain/routine_step.dart';
import 'database.dart';
import 'planned_days.dart';
import 'providers.dart';
import 'repositories.dart';
import 'tracker_controller.dart';

/// The edits of the plan that depend on the rest of the day: where a line goes,
/// and whether what runs is already it.
class PlanController {
  PlanController(this._plan, this._days, this._tracker);

  final PlanRepository _plan;
  final PlannedDays _days;
  final TrackerController _tracker;

  Future<void> addLine(String day, RoutineStep step) => _add(day, [step]);

  /// The lines [routine] became, none when the activities of all its steps are
  /// gone.
  Future<List<PlanLine>> addRoutine(String day, Routine routine) async =>
      _add(day, await _days.stillPossible(routine.steps), routineName: routine.name);

  Future<Routine> saveAsRoutine(PlannedDay day, {required String name}) =>
      _plan.createRoutine(name: name, steps: [for (final line in day.lines) _stepOf(line)]);

  /// Plan a finished [line] once more.
  Future<void> addAgain(PlanLine line) => addLine(line.day, _stepOf(line).withoutFixedTime);

  Future<List<PlanLine>> _add(String day, List<RoutineStep> steps, {String? routineName}) async {
    if (steps.isEmpty) return const [];
    final now = DateTime.now();
    final added = await _plan.addLines(
      day: day,
      steps: steps,
      before: placeLines(
        await _days.load(day, now),
        startsAt: steps.first.startsAt,
        minutes: _minutesOf(steps.map((step) => step.minutes)),
      ),
      routineName: routineName,
    );
    if (day == planDayOf(now)) {
      await _tracker.takeNextForRunningBlock(added: {for (final line in added) line.syncId});
    }
    return added;
  }

  /// Move [lines] to [day], each run of them staying together where it fits.
  Future<void> moveToDay(List<PlanLine> lines, String day, {bool leaveRoutine = false}) async {
    final now = DateTime.now();
    final moved = {for (final line in lines) line.syncId};
    await _plan.moveLines(
      lines,
      day: day,
      before: placeLines(
        await _days.load(day, now, without: moved),
        startsAt: lines.first.startsAt,
        minutes: _minutesOf(lines.map((line) => line.minutes)),
      ),
      leaveRoutine: leaveRoutine,
    );
    if (day == planDayOf(now)) await _tracker.takeNextForRunningBlock(added: moved);
  }

  /// Take [lines] of an earlier day into today, without their fixed times.
  Future<void> bring(List<PlanLine> lines) async {
    for (final line in lines) {
      final now = DateTime.now();
      final today = planDayOf(now);
      await _plan.moveLines(
        [line],
        day: today,
        before: placeLines(
          await _days.load(today, now),
          startsAt: null,
          minutes: line.minutes ?? 0,
        ),
        dropFixedTime: true,
      );
    }
    await _tracker.takeNextForRunningBlock(added: {for (final line in lines) line.syncId});
  }

  /// Put [lines] in front of [before] on the day they are on, or at its end.
  Future<void> reorder(List<PlanLine> lines, {required PlanLine? before}) =>
      _plan.moveLines(lines, day: lines.first.day, before: before);

  Future<void> drop(Iterable<PlanLine> lines) => _plan.dropLines([for (final l in lines) l.syncId]);

  Future<void> restore(Iterable<PlanLine> lines) =>
      _plan.restoreLines([for (final l in lines) l.syncId]);

  Future<void> setMinutes(PlanLine line, int? minutes) =>
      _plan.setLineMinutes(line.syncId, minutes);

  /// Give [line] a time and the place in its day that goes with it, or take the
  /// time away and leave it where it is.
  Future<void> setFixedTime(PlanLine line, int? startsAt) async {
    await _plan.setLineFixedTime(line.syncId, startsAt);
    if (startsAt == null) return;
    await _plan.moveLines(
      [line],
      day: line.day,
      before: placeLines(
        await _days.load(line.day, DateTime.now(), without: {line.syncId}),
        startsAt: startsAt,
        minutes: line.minutes ?? 0,
      ),
    );
  }

  Future<void> setNote(PlanLine line, String? note) => _plan.setLineNote(line.syncId, note);
}

int _minutesOf(Iterable<int?> minutes) => minutes.fold(0, (sum, each) => sum + (each ?? 0));

RoutineStep _stepOf(PlanLine line) => RoutineStep(
  activityId: line.activityId,
  note: line.note,
  minutes: line.minutes,
  startsAt: line.startsAt,
);

final planControllerProvider = Provider<PlanController>((ref) {
  return PlanController(
    ref.watch(planRepositoryProvider),
    ref.watch(plannedDaysProvider),
    ref.watch(trackerControllerProvider),
  );
});
