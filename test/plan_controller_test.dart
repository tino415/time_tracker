// What starting, swapping, naming, splitting and merging do to the plan.

import 'package:clock/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_tracker/data/database.dart';
import 'package:time_tracker/data/drift_plan_repository.dart';
import 'package:time_tracker/data/drift_repositories.dart';
import 'package:time_tracker/data/plan_controller.dart';
import 'package:time_tracker/data/planned_days.dart';
import 'package:time_tracker/data/tracker_controller.dart';
import 'package:time_tracker/domain/block.dart';
import 'package:time_tracker/domain/plan_day.dart';
import 'package:time_tracker/domain/routine_step.dart';

void main() {
  late AppDatabase db;
  late DriftActivityRepository activities;
  late DriftChangeRepository changes;
  late DriftPlanRepository plan;
  late PlannedDays days;
  late TrackerController tracker;
  late PlanController controller;
  late String report;
  late String walk;
  late String mail;

  final today = planDayOf(DateTime.now());

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    activities = DriftActivityRepository(db);
    changes = DriftChangeRepository(db);
    plan = DriftPlanRepository(db);
    days = PlannedDays(activities, changes, plan);
    tracker = TrackerController(activities, changes, plan: days);
    controller = PlanController(plan, days, tracker);

    Future<String> create(String name) async =>
        (await activities.createActivity(name: name, color: '#4F8FEE')).syncId;
    report = await create('Report');
    walk = await create('Walk');
    mail = await create('Mail');
  });

  tearDown(() => db.close());

  Future<void> aMomentLater() => Future.delayed(const Duration(milliseconds: 2));
  Future<T> afterTheDoubleTap<T>(Future<T> Function() tap) =>
      withClock(Clock.fixed(DateTime.now().add(const Duration(seconds: 1))), tap);
  Future<PlannedDay> day() => days.load(today, DateTime.now());
  Future<PlanLine?> next() async => (await day()).next;
  Future<ActivityChange> current() async => (await changes.currentChange())!;
  Future<List<String>> waiting() async => [
    for (final line in (await day()).waiting) line.activityId,
  ];
  Future<LineState?> stateOf(PlanLine line) async => (await day()).stateOf[line.syncId];
  Future<PlanLine> add(String activityId, {int? minutes, String? note}) async {
    final before = {for (final line in await plan.loadLines()) line.syncId};
    await controller.addLine(
      today,
      RoutineStep(activityId: activityId, minutes: minutes, note: note),
    );
    return (await plan.loadLines()).singleWhere((line) => !before.contains(line.syncId));
  }

  Future<Block> pausedBlock() async {
    final row = (await changes.loadPausedBlocks()).single;
    final byId = {for (final a in await activities.loadActivities()) a.syncId: a};
    return Block(
      change: row.change,
      start: row.change.changedAt,
      end: row.closedBy.changedAt,
      activities: [for (final id in row.activityIds) byId[id]!],
    );
  }

  void expectOpenedWith(ActivityChange change, PlanLine line) {
    expect(change.planLineId, line.syncId);
    expect(change.comment, line.note);
    expect(
      change.plannedEnd,
      line.minutes == null ? null : change.changedAt.add(Duration(minutes: line.minutes!)),
    );
  }

  test('START finishes what runs and brings the note and the minutes along', () async {
    await tracker.switchTo(report);
    final line = await add(walk, minutes: 20, note: 'to the lake');
    await aMomentLater();
    await tracker.startLine(line);

    expectOpenedWith(await current(), line);
    expect(await changes.activityIdsForChange((await current()).syncId), [walk]);
    expect(await changes.loadPausedBlocks(), isEmpty);
    expect(await stateOf(line), LineState.running);
  });

  test('a second START of the same line opens nothing', () async {
    final line = await add(walk);
    await Future.wait([tracker.startLine(line), tracker.startLine(line)]);
    await tracker.startLine(line);
    expect(await changes.loadChanges(), hasLength(1));
  });

  test('a double tap on START does not start the line that took its place', () async {
    final first = await add(walk);
    final second = await add(mail);
    await tracker.startLine(first);
    await aMomentLater();
    await tracker.startLine(second);
    expect(await stateOf(first), LineState.running);
    expect(await stateOf(second), LineState.waiting);

    await afterTheDoubleTap(() => tracker.startLine(second));
    expect(await stateOf(second), LineState.running);
  });

  test('START works again for a line whose block was renamed', () async {
    final line = await add(walk);
    await tracker.startLine(line);
    await tracker.assignBlock((await current()).syncId, report);
    await aMomentLater();
    await afterTheDoubleTap(() => tracker.startLine(line));
    expect(await stateOf(line), LineState.running);
    expect(await changes.loadChanges(), hasLength(2));
  });

  test('SWAP leaves the old work waiting, and BACK returns to its line', () async {
    final work = await add(report, minutes: 50);
    final break_ = await add(walk, minutes: 20);
    await tracker.startLine(work);
    await aMomentLater();
    await afterTheDoubleTap(() => tracker.swapWithLine(break_));
    expect(await stateOf(work), LineState.paused);
    expect(await stateOf(break_), LineState.running);

    await aMomentLater();
    await tracker.bringBack(await pausedBlock());
    expect((await current()).planLineId, work.syncId);
    expect(await stateOf(work), LineState.running);
    expect(await stateOf(break_), LineState.done);
  });

  test('a paused line that is taken off counts as done', () async {
    final work = await add(report);
    await tracker.startLine(work);
    await aMomentLater();
    await tracker.interrupt();
    await tracker.dropPaused((await pausedBlock()).change.syncId);
    expect(await stateOf(work), LineState.done);
  });

  test('merging a block into the one before puts its line back', () async {
    await tracker.switchTo(report);
    final line = await add(walk);
    await aMomentLater();
    await tracker.startLine(line);
    await tracker.mergeIntoPrevious((await current()).syncId);
    expect(await stateOf(line), LineState.waiting);
    expect((await next())!.syncId, line.syncId);
  });

  test('switching to the activity of Next starts Next', () async {
    final line = await add(walk, minutes: 20, note: 'to the lake');
    await tracker.switchTo(walk);
    expectOpenedWith(await current(), line);
  });

  test('resuming an old block of that activity starts Next too', () async {
    await tracker.switchTo(walk);
    final old = Block(
      change: await current(),
      start: (await current()).changedAt,
      end: DateTime.now(),
      activities: [(await activities.loadActivities()).singleWhere((a) => a.syncId == walk)],
    );
    await aMomentLater();
    await tracker.switchTo(report);
    final line = await add(walk, minutes: 20);
    await aMomentLater();
    await tracker.resumeBlock(old);
    expectOpenedWith(await current(), line);
  });

  test('switching to an activity further down leaves the plan alone', () async {
    await add(walk);
    await add(mail);
    await tracker.switchTo(mail);
    expect((await current()).planLineId, isNull);
    expect(await waiting(), [walk, mail]);
  });

  test('naming the running block takes Next, and keeps the note and the plan it has', () async {
    final line = await add(walk, minutes: 20, note: 'to the lake');
    await tracker.startUnsorted();
    final unnamed = await current();
    await tracker.assignBlock(unnamed.syncId, walk);
    expectOpenedWith(await current(), line);
    expect((await current()).version, unnamed.version + 1);

    final second = await add(mail, minutes: 30, note: 'the bank');
    await aMomentLater();
    await tracker.startUnsorted();
    final until = DateTime.now().add(const Duration(minutes: 5));
    await changes.setComment((await current()).syncId, 'the school');
    await tracker.planBlockUntil((await current()).syncId, until);
    await tracker.assignBlock((await current()).syncId, mail);
    final named = await current();
    expect(named.planLineId, second.syncId);
    expect(named.comment, 'the school');
    expect(named.plannedEnd!.millisecondsSinceEpoch, until.millisecondsSinceEpoch);
  });

  test('renaming away puts the line back, and renaming again takes the same one', () async {
    final first = await add(walk);
    final second = await add(walk);
    await tracker.startLine(first);
    await tracker.assignBlock((await current()).syncId, report);
    expect(await waiting(), [walk, walk]);

    await tracker.assignBlock((await current()).syncId, walk);
    expect(await stateOf(first), LineState.running);
    expect(await stateOf(second), LineState.waiting);
  });

  test('naming a finished block leaves the plan alone', () async {
    await add(walk);
    await tracker.startUnsorted();
    final finished = await current();
    await aMomentLater();
    await tracker.switchTo(report);
    await tracker.assignBlock(finished.syncId, walk);
    expect(await waiting(), [walk]);
  });

  test('retagging the running block to the activity of Next takes Next', () async {
    final line = await add(walk, minutes: 20);
    await tracker.switchTo(report);
    final running = Block(
      change: await current(),
      start: (await current()).changedAt,
      end: null,
      activities: [(await activities.loadActivities()).singleWhere((a) => a.syncId == report)],
    );
    await tracker.retagActivity(running, report, walk);
    expectOpenedWith(await current(), line);
  });

  group('splitting the running block', () {
    Future<Block> runningSince(PlanLine line, DateTime start) async {
      await aMomentLater();
      await tracker.startLine(line);
      await changes.setChangedAt((await current()).syncId, start);
      return Block(
        change: await current(),
        start: start,
        end: null,
        activities: [
          (await activities.loadActivities()).singleWhere((a) => a.syncId == line.activityId),
        ],
      );
    }

    final start = DateTime.now().subtract(const Duration(minutes: 30));
    final middle = start.add(const Duration(minutes: 15));

    test('keeps its line while the activity stays', () async {
      final line = await add(walk);
      await add(walk);
      final block = await runningSince(line, start);
      await tracker.splitBlock(block: block, at: middle, activityId: walk);
      expect((await current()).planLineId, line.syncId);
      expect((await day()).running.single.syncId, line.syncId);
      expect(await waiting(), [walk]);
    });

    test('keeps its planned end, and leaves the note to the first half', () async {
      final line = await add(walk, minutes: 60, note: 'to the lake');
      final block = await runningSince(line, start);
      await tracker.splitBlock(block: block, at: middle, activityId: walk);
      expect((await current()).plannedEnd, block.change.plannedEnd);
      expect((await current()).plannedEnd, isNotNull);
      expect((await current()).comment, isNull);
    });

    test('ends it with another activity, which starts Next when it is that', () async {
      final line = await add(walk);
      final after = await add(mail, minutes: 30);
      final block = await runningSince(line, start);
      await tracker.splitBlock(block: block, at: middle, activityId: mail);
      expect(await stateOf(line), LineState.done);
      expectOpenedWith(await current(), after);
    });

    test('ends it with another activity that is not planned', () async {
      final line = await add(walk);
      final block = await runningSince(line, start);
      await tracker.splitBlock(block: block, at: middle, activityId: report);
      expect(await stateOf(line), LineState.done);
      expect((await current()).planLineId, isNull);
    });
  });

  group('adding a line for what already runs', () {
    test('starts it when it would be Next, and keeps the minutes from the start', () async {
      await tracker.switchTo(walk);
      final line = await add(walk, minutes: 20, note: 'to the lake');
      expectOpenedWith(await current(), line);
    });

    test('starts it when it comes from tomorrow too', () async {
      await tracker.switchTo(walk);
      final [line] = await plan.addLines(
        day: planDayAfter(today),
        steps: [RoutineStep(activityId: walk, minutes: 20)],
      );
      await controller.moveToDay([line], today);
      expectOpenedWith(await current(), line);
    });

    test('leaves it waiting when another line is Next', () async {
      await add(mail);
      await tracker.switchTo(walk);
      await add(walk);
      expect((await current()).planLineId, isNull);
      expect(await waiting(), [mail, walk]);
    });

    test('leaves it waiting when a line of that activity already runs', () async {
      await tracker.startLine(await add(walk));
      await add(walk);
      expect(await waiting(), [walk]);
    });
  });

  test('a line whose activity was deleted is gone from the day', () async {
    await add(walk);
    await add(mail);
    await activities.deleteActivity(walk);
    expect(await waiting(), [mail]);
  });

  test('a move writes only the line that moved', () async {
    final a = await add(report);
    final b = await add(walk);
    final c = await add(mail);
    await controller.reorder([c], before: b);
    expect(await waiting(), [report, mail, walk]);
    expect((await plan.lineById(a.syncId))!.version, 1);
    expect((await plan.lineById(b.syncId))!.version, 1);
    expect((await plan.lineById(c.syncId))!.version, 2);

    await controller.reorder([a], before: null);
    expect(await waiting(), [mail, walk, report]);
  });

  test('moving into the same gap again and again renumbers the day', () async {
    final a = await add(report);
    final b = await add(walk);
    final c = await add(mail);
    var (first, second) = (b, c);
    for (var i = 0; i < 80; i++) {
      await controller.reorder([second], before: (await plan.lineById(first.syncId))!);
      (first, second) = (second, first);
      final order = [for (final line in (await day()).waiting) line.syncId];
      expect(order, [a.syncId, first.syncId, second.syncId]);
    }
  });

  test('moving in front of a line that is gone goes to the end', () async {
    final a = await add(report);
    final b = await add(walk);
    final c = await add(mail);
    await controller.drop([b]);
    await controller.reorder([a], before: b);
    expect(await waiting(), [mail, report]);
    await controller.reorder([c], before: c);
    expect(await waiting(), [report, mail]);
  });

  test('a run that is moved to tomorrow twice stays in its order', () async {
    final tomorrow = planDayAfter(today);
    await controller.addLine(tomorrow, RoutineStep(activityId: report));
    final run = await plan.addLines(
      day: today,
      routineName: 'Morning',
      steps: [
        RoutineStep(activityId: walk, startsAt: 9 * 60),
        RoutineStep(activityId: mail, startsAt: 10 * 60),
      ],
    );
    await controller.moveToDay(run, tomorrow);
    await controller.moveToDay(run, tomorrow);
    final moved = [
      for (final line in (await days.load(tomorrow, DateTime.now())).lines)
        if (line.routineRun != null) line.activityId,
    ];
    expect(moved, [walk, mail]);
  });

  test('a line that gets a fixed time goes where that time is', () async {
    final tomorrow = planDayAfter(today);
    for (final (activity, minutes) in [(walk, 30), (report, 60), (mail, 30)]) {
      await controller.addLine(tomorrow, RoutineStep(activityId: activity, minutes: minutes));
    }
    Future<List<PlanLine>> ofTomorrow() async => (await days.load(tomorrow, DateTime.now())).lines;
    await controller.setFixedTime((await ofTomorrow()).first, 12 * 60 + 30);

    final lines = await ofTomorrow();
    expect([for (final line in lines) line.activityId], [report, mail, walk]);
    expect(lines.last.startsAt, 12 * 60 + 30);
  });

  test('a routine saved from a day keeps the notes of its lines', () async {
    await add(walk, minutes: 20, note: 'to the lake');
    final saved = await controller.saveAsRoutine(await day(), name: 'Mine');
    expect(saved.steps, [RoutineStep(activityId: walk, minutes: 20, note: 'to the lake')]);
  });

  test('two changes of a routine at once are both kept', () async {
    final routine = await plan.createRoutine(
      name: 'Mine',
      steps: [RoutineStep(activityId: walk)],
    );
    await Future.wait([
      for (final activity in [report, mail])
        plan.changeRoutineSteps(
          routine.syncId,
          (steps) => [...steps, RoutineStep(activityId: activity)],
        ),
    ]);
    final [saved] = await db.select(db.routines).get();
    expect([for (final step in saved.steps) step.activityId], [walk, report, mail]);
  });

  test('a dropped line comes back where it was', () async {
    await add(report);
    final line = await add(walk);
    await add(mail);
    await controller.drop([line]);
    expect(await waiting(), [report, mail]);
    await controller.restore([line]);
    expect(await waiting(), [report, walk, mail]);
  });

  test('BRING takes a line into today without its fixed time', () async {
    final [left] = await plan.addLines(
      day: '2020-01-01',
      steps: [RoutineStep(activityId: walk, minutes: 20, startsAt: 600)],
    );
    await add(mail);
    await controller.bring([left]);
    final brought = (await plan.lineById(left.syncId))!;
    expect(brought.day, today);
    expect(brought.startsAt, isNull);
    expect(await waiting(), [mail, walk]);
  });

  test('a note is cut at 200 characters', () async {
    final line = await add(walk, note: 'a' * 250);
    expect(line.note, 'a' * 200);
    await controller.setNote(line, '  ');
    expect((await plan.lineById(line.syncId))!.note, isNull);
  });
}
