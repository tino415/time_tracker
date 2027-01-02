import 'dart:math';

import '../data/database.dart';
import '../format.dart';
import 'block.dart';
import 'paused.dart';

const _dayChangesAtHour = 4;
const _tomorrowStartsAtHour = 8;
const _minutesForNeverTracked = 25;
const _blocksAskedForUsualMinutes = 5;

enum LineState { waiting, running, paused, done }

/// The `YYYY-MM-DD` a line for [at] is stored under. The day changes at 04:00,
/// so an evening that runs past midnight is still one day.
String planDayOf(DateTime at) =>
    _dayText(DateTime(at.year, at.month, at.hour < _dayChangesAtHour ? at.day - 1 : at.day));

String planDayAfter(String day) {
  final date = dateOfPlanDay(day);
  return _dayText(DateTime(date.year, date.month, date.day + 1));
}

DateTime dateOfPlanDay(String day) => DateTime.parse(day);

String _dayText(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

/// When [minuteOfDay] comes on [day]: before 04:00 it is the next date.
DateTime instantOnPlanDay(String day, int minuteOfDay) {
  final date = dateOfPlanDay(day);
  final isAfterMidnight = minuteOfDay < _dayChangesAtHour * 60;
  return DateTime(
    date.year,
    date.month,
    isAfterMidnight ? date.day + 1 : date.day,
    minuteOfDay ~/ 60,
    minuteOfDay % 60,
  );
}

int minuteOfDayOf(DateTime time) => time.hour * 60 + time.minute;

DateTime? fixedTimeOf(PlanLine line) =>
    line.startsAt == null ? null : instantOnPlanDay(line.day, line.startsAt!);

int comparePlanLines(PlanLine a, PlanLine b) {
  final byPosition = a.position.compareTo(b.position);
  return byPosition != 0 ? byPosition : a.syncId.compareTo(b.syncId);
}

bool isBlockOf(PlanLine line, Block block) =>
    block.change.planLineId == line.syncId && block.tracks(line.activityId);

LineState lineState(PlanLine line, Iterable<Block> blocks) {
  final own = blocks.where((block) => isBlockOf(line, block));
  if (own.isEmpty) return LineState.waiting;
  if (own.any((block) => block.isOpen)) return LineState.running;
  return own.any(isPaused) ? LineState.paused : LineState.done;
}

/// The first of [waiting], or the one whose fixed time has come by [at].
PlanLine? nextLine(List<PlanLine> waiting, DateTime at) {
  PlanLine? due;
  for (final line in waiting) {
    final fixed = fixedTimeOf(line);
    if (fixed == null || fixed.isAfter(at)) continue;
    if (due == null || fixed.isBefore(fixedTimeOf(due)!)) due = line;
  }
  return due ?? waiting.firstOrNull;
}

/// When a line would start if everything before it took its minutes.
class LineTime {
  const LineTime({required this.start, this.free = Duration.zero, this.late = Duration.zero});

  final DateTime start;

  /// How long nothing is planned before a fixed time.
  final Duration free;

  /// How far past its fixed time it would start.
  final Duration late;

  bool get isLate => late.inMinutes > 0;
}

class DayTimes {
  const DayTimes({required this.byLine, required this.end, required this.planned});

  final Map<String, LineTime> byLine;
  final DateTime end;

  /// The minutes of the lines alone, without the gaps between them.
  final Duration planned;
}

/// Lays [inOrder] out one after another from [from] on.
DayTimes dayTimes(List<PlanLine> inOrder, {required DateTime from}) {
  final byLine = <String, LineTime>{};
  var at = from;
  var planned = Duration.zero;
  for (final line in inOrder) {
    final fixed = fixedTimeOf(line);
    final free = fixed != null && fixed.isAfter(at) ? fixed.difference(at) : Duration.zero;
    final late = fixed != null && at.isAfter(fixed) ? at.difference(fixed) : Duration.zero;
    at = at.add(free);
    byLine[line.syncId] = LineTime(start: at, free: free, late: late);
    final minutes = Duration(minutes: line.minutes ?? 0);
    at = at.add(minutes);
    planned += minutes;
  }
  return DayTimes(byLine: byLine, end: at, planned: planned);
}

/// One day of the plan as it stands at [now].
class PlannedDay {
  PlannedDay._({
    required this.day,
    required this.now,
    required this.lines,
    required this.stateOf,
    required this.next,
    required this.times,
  });

  /// [lines] may hold other days and lines whose activity is gone; neither is
  /// part of the day. [activityIds] are the activities that still exist.
  factory PlannedDay.of({
    required String day,
    required Iterable<PlanLine> lines,
    required Iterable<Block> blocks,
    required Set<String> activityIds,
    required DateTime now,
  }) {
    final own = [
      for (final line in lines)
        if (line.day == day && activityIds.contains(line.activityId)) line,
    ]..sort(comparePlanLines);
    final blocksByLine = <String, List<Block>>{};
    for (final block in blocks) {
      final id = block.change.planLineId;
      if (id != null) (blocksByLine[id] ??= []).add(block);
    }
    final states = {
      for (final line in own) line.syncId: lineState(line, blocksByLine[line.syncId] ?? const []),
    };
    final waiting = [
      for (final line in own)
        if (states[line.syncId] == LineState.waiting) line,
    ];
    final isToday = day == planDayOf(now);
    final next = isToday ? nextLine(waiting, now) : waiting.firstOrNull;
    final pausedBlocksOfToday = [
      for (final line in own)
        if (states[line.syncId] == LineState.paused)
          blocksByLine[line.syncId]!.firstWhere((b) => isBlockOf(line, b) && isPaused(b)),
    ];
    return PlannedDay._(
      day: day,
      now: now,
      lines: own,
      stateOf: states,
      next: next,
      times: dayTimes(
        [?next, ...waiting.where((line) => line != next)],
        from: isToday
            ? _freeFrom(now, _openBlockOf(blocks), pausedBlocksOfToday)
            : _startOfAnotherDay(day, waiting),
      ),
    );
  }

  final String day;
  final DateTime now;
  final List<PlanLine> lines;
  final Map<String, LineState> stateOf;
  final PlanLine? next;
  final DayTimes times;

  List<PlanLine> get waiting => _inState(LineState.waiting);
  List<PlanLine> get running => _inState(LineState.running);
  List<PlanLine> get paused => _inState(LineState.paused);
  List<PlanLine> get done => _inState(LineState.done);

  List<PlanLine> _inState(LineState state) => [
    for (final line in lines)
      if (stateOf[line.syncId] == state) line,
  ];

  PlanLine? get afterNext => waiting.where((line) => line != next).firstOrNull;
}

Block? _openBlockOf(Iterable<Block> blocks) => blocks.where((block) => block.isOpen).firstOrNull;

DateTime _freeFrom(DateTime now, Block? running, List<Block> paused) {
  final plannedEnd = running?.change.plannedEnd;
  final runsUntil = plannedEnd != null && plannedEnd.isAfter(now) ? plannedEnd : now;
  return paused.fold(runsUntil, (at, block) => at.add(timeLeftOf(block) ?? Duration.zero));
}

DateTime _startOfAnotherDay(String day, List<PlanLine> waiting) {
  final morning = instantOnPlanDay(day, _tomorrowStartsAtHour * 60);
  return [
    for (final line in waiting) ?fixedTimeOf(line),
  ].fold(morning, (earliest, fixed) => fixed.isBefore(earliest) ? fixed : earliest);
}

/// The waiting line that new ones taking [minutes] go in front of, or null for
/// the end of the list: by the fixed time when there is one, else into the
/// first free gap that is long enough.
PlanLine? placeLines(PlannedDay day, {required int? startsAt, required int minutes}) {
  final times = day.times.byLine;
  if (startsAt == null) {
    final needed = Duration(minutes: minutes);
    return day.waiting
        .where((line) => times[line.syncId]!.free > Duration.zero)
        .where((line) => times[line.syncId]!.free >= needed)
        .firstOrNull;
  }
  final fixed = instantOnPlanDay(day.day, startsAt);
  return day.waiting.where((line) {
    final ownFixed = fixedTimeOf(line);
    return ownFixed != null ? ownFixed.isAfter(fixed) : !times[line.syncId]!.start.isBefore(fixed);
  }).firstOrNull;
}

/// Positions for [count] lines in front of [before], or at the end when that is
/// null or not in [ordered].
/// Null when the numbers between the neighbours are used up, and the day has to
/// be numbered again.
List<double>? positionsInFrontOf(PlanLine? before, List<PlanLine> ordered, {required int count}) {
  if (ordered.isEmpty) return [for (var i = 0; i < count; i++) i + 1.0];
  final index = ordered.indexWhere((line) => line.syncId == before?.syncId);
  if (index == -1) {
    return [for (var i = 0; i < count; i++) ordered.last.position + 1 + i];
  }
  final upper = ordered[index].position;
  if (index == 0) return [for (var i = count; i > 0; i--) upper - i];

  final lower = ordered[index - 1].position;
  final step = (upper - lower) / (count + 1);
  final positions = [for (var i = 1; i <= count; i++) lower + step * i];
  final inOrder = [lower, ...positions, upper];
  for (var i = 1; i < inOrder.length; i++) {
    if (inOrder[i] <= inOrder[i - 1]) return null;
  }
  return positions;
}

typedef LeftLines = ({String day, List<PlanLine> lines});

/// What still waits on the last day before [today] that had a plan, or null.
LeftLines? leftFromLastDay({
  required String today,
  required Iterable<PlanLine> lines,
  required Iterable<Block> blocks,
  required Set<String> activityIds,
  required DateTime now,
}) {
  final earlier = [
    for (final line in lines)
      if (line.day.compareTo(today) < 0 && activityIds.contains(line.activityId)) line.day,
  ];
  if (earlier.isEmpty) return null;
  final lastDay = earlier.reduce((a, b) => a.compareTo(b) > 0 ? a : b);
  final waiting = PlannedDay.of(
    day: lastDay,
    lines: lines,
    blocks: blocks,
    activityIds: activityIds,
    now: now,
  ).waiting;
  return waiting.isEmpty ? null : (day: lastDay, lines: waiting);
}

/// The minutes [activityId] usually takes, from its last five finished blocks.
/// The pieces of one line count as one, and work that runs or waits under Paused
/// has no length to count yet.
int usualMinutes(String activityId, Iterable<Block> newestFirst) {
  final lengths = <String, Duration>{};
  final unfinished = <String>{};
  for (final block in newestFirst) {
    if (block.activities.length != 1 || !block.tracks(activityId)) continue;
    final piece = block.change.planLineId ?? block.change.syncId;
    if (block.isOpen || isPaused(block)) unfinished.add(piece);
    if (unfinished.contains(piece)) continue;
    if (!lengths.containsKey(piece) && lengths.length == _blocksAskedForUsualMinutes) continue;
    lengths[piece] = (lengths[piece] ?? Duration.zero) + block.end!.difference(block.start);
  }
  if (lengths.isEmpty) return _minutesForNeverTracked;
  final minutes = _median([for (final length in lengths.values) length.inSeconds / 60]);
  return max(5, (minutes / 5).round() * 5);
}

double _median(List<double> values) {
  final sorted = [...values]..sort();
  final middle = sorted.length ~/ 2;
  return sorted.length.isOdd ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2;
}

/// What was typed into the field of the plan.
typedef TypedLine = ({String name, int? minutes, int? startsAt});

/// `walk 20`, `lunch 12:30 40` or `12:30 lunch`. What [isName] knows is taken
/// whole, so an activity called `Sprint 42` stays one. Null when no name is left.
TypedLine? parsePlanLine(String input, {required bool Function(String name) isName}) {
  final words = input.trim().split(RegExp(r'\s+'));
  int? minutes;
  int? startsAt;
  while (!isName(words.join(' '))) {
    final lastMinutes = minutes == null ? _minutesIn(words.last) : null;
    final lastTime = startsAt == null ? _timeIn(words.last) : null;
    final firstTime = startsAt == null ? _timeIn(words.first) : null;
    if (lastMinutes == null && lastTime == null && firstTime == null) break;
    if (words.length == 1) return null;
    if (lastMinutes != null) {
      minutes = lastMinutes;
      words.removeLast();
    } else if (lastTime != null) {
      startsAt = lastTime;
      words.removeLast();
    } else {
      startsAt = firstTime;
      words.removeAt(0);
    }
  }
  final name = words.join(' ');
  return name.isEmpty ? null : (name: name, minutes: minutes, startsAt: startsAt);
}

int? _minutesIn(String word) {
  final digits = RegExp(r'^(\d{1,3})m?$').firstMatch(word)?.group(1);
  final minutes = digits == null ? 0 : int.parse(digits);
  return minutes == 0 ? null : minutes;
}

int? _timeIn(String word) {
  if (!RegExp(r'^\d{1,2}[:.]\d{2}$').hasMatch(word)) return null;
  final time = parseTimeOfDay(word, onDay: DateTime(2000));
  return time == null ? null : minuteOfDayOf(time);
}

/// `Morning · 2 of 3`, or null for a line no routine added.
String? routineStepText(PlanLine line, Iterable<PlanLine> linesOfDay) {
  if (line.routineRun == null) return null;
  final run = [
    for (final other in linesOfDay)
      if (other.routineRun == line.routineRun) other,
  ];
  final step = run.indexWhere((other) => other.syncId == line.syncId) + 1;
  return '${line.routineName ?? 'Routine'} · $step of ${run.length}';
}

/// [lines] in their order, with what is left of one run of a routine as a single
/// group where its first line is.
List<List<PlanLine>> foldRoutineRuns(Iterable<PlanLine> lines) {
  final groups = <List<PlanLine>>[];
  final byRun = <String, List<PlanLine>>{};
  for (final line in lines) {
    final run = line.routineRun;
    final own = run == null ? null : byRun[run];
    if (own != null) {
      own.add(line);
      continue;
    }
    final group = [line];
    groups.add(group);
    if (run != null) byRun[run] = group;
  }
  return groups;
}

/// `at 12:30` before its time, `12:30, now` on it and `12:30, 10m late` after.
String? fixedTimeText(PlanLine line, DateTime now) {
  final fixed = fixedTimeOf(line);
  if (fixed == null) return null;
  final time = formatTimeOfDay(fixed);
  if (fixed.isAfter(now)) return 'at $time';
  final late = now.difference(fixed);
  return late.inMinutes == 0 ? '$time, now' : '$time, ${formatPlannedSpan(late)} late';
}

/// `20m · at 12:30 · Morning · 2 of 3`, whatever of it the line has.
String nextLineText(PlanLine line, {required DateTime now, required String? routineStep}) => [
  if (line.minutes != null) formatPlannedSpan(Duration(minutes: line.minutes!)),
  ?fixedTimeText(line, now),
  ?routineStep,
].join(' · ');

/// `7 left · 4h · done 20:45`.
String daySummaryText(PlannedDay day) => [
  '${day.waiting.length} left',
  formatPlannedSpan(day.times.planned),
  'done ${formatTimeOfDay(day.times.end)}',
].join(' · ');

/// `7 left · done 20:45`.
String shortDaySummaryText(PlannedDay day) =>
    '${day.waiting.length} left · done ${formatTimeOfDay(day.times.end)}';

/// `20m late` or `free 1h 20m`.
String? gapText(LineTime time) => switch (time) {
  LineTime(isLate: true) => '${formatPlannedSpan(time.late)} late',
  LineTime(free: Duration(inMinutes: > 0)) => 'free ${formatPlannedSpan(time.free)}',
  _ => null,
};
