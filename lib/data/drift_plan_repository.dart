import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../domain/plan_day.dart';
import '../domain/routine_step.dart';
import 'database.dart';
import 'repositories.dart';

const _uuid = Uuid();
const _minutesInADay = 24 * 60;

class DriftPlanRepository implements PlanRepository {
  DriftPlanRepository(this._db);
  final AppDatabase _db;

  @override
  Stream<List<PlanLine>> watchLines() => _liveLines().watch();

  @override
  Future<List<PlanLine>> loadLines() => _liveLines().get();

  SimpleSelectStatement<$PlanLinesTable, PlanLine> _liveLines() => _db.select(_db.planLines)
    ..where((t) => t.deletedAt.isNull())
    ..orderBy([
      (t) => OrderingTerm.asc(t.day),
      (t) => OrderingTerm.asc(t.position),
      (t) => OrderingTerm.asc(t.syncId),
    ]);

  @override
  Future<PlanLine?> lineById(String syncId) =>
      (_db.select(_db.planLines)..where((t) => t.syncId.equals(syncId))).getSingleOrNull();

  @override
  Stream<void> planWrites() =>
      _db.tableUpdates(TableUpdateQuery.onAllTables([_db.planLines, _db.routines]));

  @override
  Future<List<PlanLine>> addLines({
    required String day,
    required List<RoutineStep> steps,
    PlanLine? before,
    String? routineName,
  }) => _db.transaction(() async {
    final run = routineName == null ? null : _uuid.v4();
    final positions = await _positionsIn(day, before, count: steps.length);
    return [
      for (final (i, step) in steps.indexed)
        await _db
            .into(_db.planLines)
            .insertReturning(
              PlanLinesCompanion.insert(
                syncId: _uuid.v4(),
                day: day,
                position: positions[i],
                activityId: step.activityId,
                note: Value(_noteFrom(step.note)),
                minutes: Value(_minutesFrom(step.minutes)),
                startsAt: Value(step.startsAt),
                routineRun: Value(run),
                routineName: Value(routineName),
              ),
            ),
    ];
  });

  @override
  Future<void> moveLines(
    List<PlanLine> lines, {
    required String day,
    PlanLine? before,
    bool dropFixedTime = false,
    bool leaveRoutine = false,
  }) => _db.transaction(() async {
    final positions = await _positionsIn(
      day,
      before,
      count: lines.length,
      without: {for (final line in lines) line.syncId},
    );
    for (final (i, line) in lines.indexed) {
      await _bumpLine(
        line.syncId,
        PlanLinesCompanion(
          day: Value(day),
          position: Value(positions[i]),
          startsAt: dropFixedTime ? const Value(null) : const Value.absent(),
          routineRun: leaveRoutine ? const Value(null) : const Value.absent(),
          routineName: leaveRoutine ? const Value(null) : const Value.absent(),
        ),
      );
    }
  });

  Future<List<double>> _positionsIn(
    String day,
    PlanLine? before, {
    required int count,
    Set<String> without = const {},
  }) async {
    Future<List<PlanLine>> others() async => [
      for (final line in await loadLines())
        if (line.day == day && !without.contains(line.syncId)) line,
    ];
    final positions = positionsInFrontOf(before, await others(), count: count);
    if (positions != null) return positions;
    await _renumber(await others());
    return positionsInFrontOf(before, await others(), count: count)!;
  }

  Future<void> _renumber(List<PlanLine> lines) async {
    for (final (i, line) in lines.indexed) {
      await _bumpLine(line.syncId, PlanLinesCompanion(position: Value(i + 1.0)));
    }
  }

  @override
  Future<void> setLineMinutes(String id, int? minutes) =>
      _bumpLine(id, PlanLinesCompanion(minutes: Value(_minutesFrom(minutes))));

  @override
  Future<void> setLineFixedTime(String id, int? startsAt) =>
      _bumpLine(id, PlanLinesCompanion(startsAt: Value(startsAt)));

  @override
  Future<void> setLineNote(String id, String? note) =>
      _bumpLine(id, PlanLinesCompanion(note: Value(_noteFrom(note))));

  @override
  Future<void> dropLines(Iterable<String> ids) => _setDeletedAt(ids, DateTime.now());

  @override
  Future<void> restoreLines(Iterable<String> ids) => _setDeletedAt(ids, null);

  Future<void> _setDeletedAt(Iterable<String> lineIds, DateTime? at) => _db.transaction(() async {
    for (final id in lineIds) {
      await _bumpLine(id, PlanLinesCompanion(deletedAt: Value(at)));
    }
  });

  Future<void> _bumpLine(String id, PlanLinesCompanion patch) async {
    final row = await lineById(id);
    if (row == null) return;
    await (_db.update(_db.planLines)..where((t) => t.syncId.equals(id))).write(
      patch.copyWith(version: Value(row.version + 1), dirty: const Value(true)),
    );
  }

  @override
  Stream<List<Routine>> watchRoutines() =>
      (_db.select(_db.routines)
            ..where((t) => t.deletedAt.isNull())
            ..orderBy([(t) => OrderingTerm.asc(t.name), (t) => OrderingTerm.asc(t.syncId)]))
          .watch();

  @override
  Future<Routine> createRoutine({required String name, List<RoutineStep> steps = const []}) => _db
      .into(_db.routines)
      .insertReturning(
        RoutinesCompanion.insert(
          syncId: _uuid.v4(),
          name: _routineNameFrom(name),
          steps: _stepsFrom(steps),
        ),
      );

  @override
  Future<void> renameRoutine(String id, String name) =>
      _bumpRoutine(id, RoutinesCompanion(name: Value(_routineNameFrom(name))));

  @override
  Future<void> changeRoutineSteps(
    String id,
    List<RoutineStep> Function(List<RoutineStep> steps) change,
  ) => _db.transaction(() async {
    final row = await (_db.select(
      _db.routines,
    )..where((t) => t.syncId.equals(id))).getSingleOrNull();
    if (row == null) return;
    await _bumpRoutine(id, RoutinesCompanion(steps: Value(_stepsFrom(change(row.steps)))));
  });

  @override
  Future<void> dropRoutine(String id) =>
      _bumpRoutine(id, RoutinesCompanion(deletedAt: Value(DateTime.now())));

  @override
  Future<void> restoreRoutine(String id) =>
      _bumpRoutine(id, const RoutinesCompanion(deletedAt: Value(null)));

  Future<void> _bumpRoutine(String id, RoutinesCompanion patch) => _db.transaction(() async {
    final row = await (_db.select(
      _db.routines,
    )..where((t) => t.syncId.equals(id))).getSingleOrNull();
    if (row == null) return;
    await (_db.update(_db.routines)..where((t) => t.syncId.equals(id))).write(
      patch.copyWith(version: Value(row.version + 1), dirty: const Value(true)),
    );
  });
}

String? _noteFrom(String? typed) {
  final note = typed?.trim() ?? '';
  if (note.isEmpty) return null;
  return _cutTo(maxPlanNoteLength, note);
}

String _routineNameFrom(String typed) {
  final name = typed.trim();
  return name.isEmpty ? 'Routine' : _cutTo(maxRoutineNameLength, name);
}

String _cutTo(int length, String text) => String.fromCharCodes(text.runes.take(length));

int? _minutesFrom(int? minutes) =>
    minutes == null || minutes <= 0 ? null : minutes.clamp(1, _minutesInADay);

List<RoutineStep> _stepsFrom(List<RoutineStep> steps) => [
  for (final step in steps.take(maxRoutineSteps))
    RoutineStep(
      activityId: step.activityId,
      note: _noteFrom(step.note),
      minutes: _minutesFrom(step.minutes),
      startsAt: step.startsAt,
    ),
];
