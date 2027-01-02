import '../domain/plan_day.dart';
import '../domain/wear_protocol.dart';
import 'database.dart';
import 'planned_days.dart';
import 'repositories.dart';
import 'sync_store.dart';

/// The phone's plan as the watch knows it: what the last snapshot said waits,
/// without the lines this watch has started since and those of a deleted activity.
class PhonePlan implements NextLineSource {
  PhonePlan(this._syncStore, this._activities, this._changes);

  final SyncStore _syncStore;
  final ActivityRepository _activities;
  final ChangeRepository _changes;

  @override
  Future<PlanLine?> nextLineAt(DateTime now) async => _asPlanLine(nextOfPlan(await waiting(), now));

  @override
  Future<PlanLine?> lineById(String syncId) async =>
      _asPlanLine((await _syncStore.peerPlan()).where((line) => line.id == syncId).firstOrNull);

  Future<PlanLine?> waitingLine(String id) async =>
      _asPlanLine((await waiting()).where((line) => line.id == id).firstOrNull);

  /// What is next at [at] once the line [runningLineId] is done.
  Future<WearPlanLine?> nextAfter(String? runningLineId, {required DateTime at}) async =>
      nextOfPlan([
        for (final line in await waiting())
          if (line.id != runningLineId) line,
      ], at);

  Future<List<WearPlanLine>> waiting() async {
    final sent = await _syncStore.peerPlan();
    final own = await _changes.loadChangesOfLines([for (final line in sent) line.id]);
    final activityIds = await _changes.activityIdsForChanges([
      for (final change in own) change.syncId,
    ]);
    final trackable = {for (final a in await _activities.loadActivities()) a.syncId};
    bool isStarted(WearPlanLine line) => own.any(
      (change) =>
          change.planLineId == line.id &&
          (activityIds[change.syncId]?.contains(line.activity.syncId) ?? false),
    );
    return [
      for (final line in sent)
        if (!isStarted(line) && trackable.contains(line.activity.syncId)) line,
    ];
  }
}

/// What is next of [waiting] on the day of [at].
WearPlanLine? nextOfPlan(List<WearPlanLine> waiting, DateTime at) {
  final today = planDayOf(at);
  final ofToday = [
    for (final line in waiting)
      if (line.day == today) line,
  ];
  final next = nextLine([for (final line in ofToday) _asPlanLine(line)!], at);
  return ofToday.where((line) => line.id == next?.syncId).firstOrNull;
}

/// `20m · at 12:30`, or `20m · Morning · 2 of 3` for a line with no fixed time.
/// Null for a line that has nothing to say.
String? nextTileText(WearPlanLine line, DateTime now) {
  final text = nextLineText(
    _asPlanLine(line)!,
    now: now,
    routineStep: line.startsAt == null ? line.routineLabel : null,
  );
  return text.isEmpty ? null : text;
}

PlanLine? _asPlanLine(WearPlanLine? line) => line == null
    ? null
    : PlanLine(
        syncId: line.id,
        day: line.day,
        position: 0,
        activityId: line.activity.syncId,
        note: line.note,
        minutes: line.minutes,
        startsAt: line.startsAt,
        version: 0,
        dirty: false,
      );
