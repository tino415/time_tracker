import 'package:drift/drift.dart';

import '../domain/routine_step.dart';
import '../domain/sync_protocol.dart';
import 'database.dart';

const lineRecordKind = 'line';
const routineRecordKind = 'routine';

RecordDto recordOfLine(PlanLine line) => RecordDto(
  syncId: line.syncId,
  kind: lineRecordKind,
  body: {
    'day': line.day,
    'position': line.position,
    'activityId': line.activityId,
    'note': ?line.note,
    'minutes': ?line.minutes,
    'startsAt': ?line.startsAt,
    'routineRun': ?line.routineRun,
    'routineName': ?line.routineName,
  },
  version: line.version,
  deletedAt: line.deletedAt,
);

RecordDto recordOfRoutine(Routine routine) => RecordDto(
  syncId: routine.syncId,
  kind: routineRecordKind,
  body: {
    'name': routine.name,
    'steps': [for (final step in routine.steps) step.toJson()],
  },
  version: routine.version,
  deletedAt: routine.deletedAt,
);

/// Null for a record this app cannot show as a line.
PlanLinesCompanion? lineFromRecord(RecordDto record) {
  final body = record.body;
  final day = body['day'];
  final position = body['position'];
  final activityId = body['activityId'];
  if (day is! String || !_planDay.hasMatch(day)) return null;
  if (position is! num || !position.isFinite || activityId is! String) return null;
  return PlanLinesCompanion.insert(
    syncId: record.syncId,
    day: day,
    position: position.toDouble(),
    activityId: activityId,
    note: Value(_textIn(body['note'])),
    minutes: Value(_minuteIn(body['minutes'], from: 1, to: 24 * 60)),
    startsAt: Value(_minuteIn(body['startsAt'], from: 0, to: 24 * 60 - 1)),
    routineRun: Value(_textIn(body['routineRun'])),
    routineName: Value(_textIn(body['routineName'])),
    version: Value(record.version),
    deletedAt: Value(record.deletedAt),
    dirty: const Value(false),
  );
}

/// Null for a record this app cannot show as a routine.
RoutinesCompanion? routineFromRecord(RecordDto record) {
  final name = record.body['name'];
  if (name is! String) return null;
  return RoutinesCompanion.insert(
    syncId: record.syncId,
    name: name,
    steps: routineStepsFromJson(record.body['steps']),
    version: Value(record.version),
    deletedAt: Value(record.deletedAt),
    dirty: const Value(false),
  );
}

final _planDay = RegExp(r'^\d{4}-\d{2}-\d{2}$');

String? _textIn(Object? value) => value is String && value.isNotEmpty ? value : null;

int? _minuteIn(Object? value, {required int from, required int to}) =>
    value is int && value >= from && value <= to ? value : null;
