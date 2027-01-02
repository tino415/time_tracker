import 'package:time_tracker/data/database.dart';
import 'package:time_tracker/domain/block.dart';

const today = '2026-01-07';
const tomorrow = '2026-01-08';
const yesterday = '2026-01-06';

/// [hhmm] on the Wednesday that [today] is.
DateTime at(String hhmm, {int dayLater = 0}) {
  final [hour, minute] = hhmm.split(':').map(int.parse).toList();
  return DateTime(2026, 1, 7 + dayLater, hour, minute);
}

int minuteOf(String hhmm) {
  final [hour, minute] = hhmm.split(':').map(int.parse).toList();
  return hour * 60 + minute;
}

Activity activityNamed(String name) => Activity(
  syncId: name.toLowerCase(),
  name: name,
  color: '#4F8FEE',
  bookmarked: false,
  aliases: const [],
  version: 1,
  dirty: false,
);

/// The id of the line is [activity] unless [id] says otherwise.
PlanLine line(
  String activity, {
  String? id,
  String day = today,
  double position = 1,
  int? minutes,
  String? fixed,
  String? run,
  String? routine,
}) => PlanLine(
  syncId: id ?? activity,
  day: day,
  position: position,
  activityId: activity,
  minutes: minutes,
  startsAt: fixed == null ? null : minuteOf(fixed),
  routineRun: run,
  routineName: routine,
  version: 1,
  dirty: false,
);

/// The given lines in the given order.
List<PlanLine> inOrder(List<PlanLine> lines) => [
  for (final (i, line) in lines.indexed) line.copyWith(position: i + 1.0),
];

Block block(
  String activities, {
  required DateTime from,
  DateTime? until,
  String? line,
  DateTime? plannedEnd,
  bool? paused,
}) => Block(
  change: ActivityChange(
    syncId: '$activities-${from.toIso8601String()}',
    changedAt: from,
    plannedEnd: plannedEnd,
    paused: paused,
    planLineId: line,
    version: 1,
    dirty: false,
  ),
  start: from,
  end: until,
  activities: [for (final name in activities.split('+')) activityNamed(name)],
);
