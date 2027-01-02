// The plan over the watch and the phone, each with a database of its own and the
// messages carried between them by hand.

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_tracker/data/database.dart';
import 'package:time_tracker/data/drift_plan_repository.dart';
import 'package:time_tracker/data/drift_repositories.dart';
import 'package:time_tracker/data/phone_plan.dart';
import 'package:time_tracker/data/repositories.dart';
import 'package:time_tracker/data/sync_store.dart';
import 'package:time_tracker/data/wear_outbox.dart';
import 'package:time_tracker/data/wear_sync.dart';
import 'package:time_tracker/domain/block.dart';
import 'package:time_tracker/domain/paused.dart';
import 'package:time_tracker/domain/plan_day.dart';
import 'package:time_tracker/domain/routine_step.dart';
import 'package:time_tracker/domain/unsorted.dart';
import 'package:time_tracker/domain/wear_protocol.dart';

import 'support/fake_wear_bridge.dart';

class _Device {
  _Device({required this.isWatch}) {
    start();
  }

  final bool isWatch;
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  final bridge = FakeWearBridge();
  late final activities = DriftActivityRepository(db);
  late final changes = DriftChangeRepository(db);
  late final plan = DriftPlanRepository(db);
  late final store = SyncStore(db, pushesPlans: !isWatch);
  late WearSyncService service;

  void start() {
    service = WearSyncService(
      bridge: bridge,
      activities: activities,
      changes: changes,
      plan: plan,
      syncStore: store,
      outbox: WearOutboxStore(db),
      isWatch: isWatch,
    );
  }

  List<WearMessage> takeSent() {
    final sent = [...bridge.sent];
    bridge.sent.clear();
    return sent;
  }

  Future<ActivityChange> runningBlock() async => (await changes.currentChange())!;

  Future<List<String>> tracked() async =>
      changes.activityIdsForChange((await runningBlock()).syncId);

  Future<List<Block>> pausedBlocks() async {
    final all = await changes.loadChanges();
    return [
      for (final block in deriveBlocks(
        changes: all,
        activityIdsByChange: await changes.activityIdsForChanges([for (final c in all) c.syncId]),
        activitiesById: {for (final a in await activities.loadActivities()) a.syncId: a},
      ))
        if (isPaused(block)) block,
    ];
  }

  Future<void> close() async {
    service.dispose();
    bridge.dispose();
    await db.close();
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late _Device phone;
  late _Device watch;
  late Activity email;
  late Activity walk;
  late Activity call;
  late PlanLine walkLine;
  late PlanLine callLine;

  final today = planDayOf(DateTime.now());
  final tomorrow = planDayAfter(today);

  Future<PlanLine> plan(Activity activity, {String? day, String? note, int? minutes}) async =>
      (await phone.plan.addLines(
        day: day ?? today,
        steps: [RoutineStep(activityId: activity.syncId, note: note, minutes: minutes)],
      )).single;

  Future<void> deliverToPhone() async {
    for (final message in watch.takeSent()) {
      await phone.bridge.receive(WearMessage.decode(message.type, message.toPayload())!);
    }
  }

  Future<void> deliverToWatch() async {
    for (final message in phone.takeSent()) {
      await watch.bridge.receive(WearMessage.decode(message.type, message.toPayload())!);
    }
  }

  Future<BookmarkSnapshot> snapshotFromPhone() async {
    phone.takeSent();
    await phone.bridge.receive(const SnapshotRequest());
    return phone.takeSent().whereType<BookmarkSnapshot>().last;
  }

  Future<void> updateWatch() async => watch.bridge.receive(await snapshotFromPhone());

  Future<WearPlanLine?> nextOnWatch([DateTime? at]) async => nextOfPlan(
    await PhonePlan(watch.store, watch.activities, watch.changes).waiting(),
    at ?? DateTime.now(),
  );

  String bodyWithCallNext(SwitchRequest relayed) =>
      'Planned until ${_timeOfDay(relayed.plannedEnd!)}. Next: Call, 25m. Still tracking.';

  setUp(() async {
    phone = _Device(isWatch: false);
    watch = _Device(isWatch: true);
    email = await phone.activities.createActivity(
      name: 'Email',
      color: '#3A7BC9',
      bookmarked: true,
    );
    walk = await phone.activities.createActivity(name: 'Walk', color: '#57A55A');
    call = await phone.activities.createActivity(name: 'Call', color: '#C9733A');
    await phone.changes.switchTo(
      email.syncId,
      at: DateTime.now().subtract(const Duration(minutes: 30)),
    );
    walkLine = await plan(walk, note: 'round the lake', minutes: 20);
    callLine = await plan(call, minutes: 25);
    // So that the alarm names Call too when the end of the walk is after 04:00.
    await plan(call, day: tomorrow, minutes: 25);

    await phone.service.start();
    await watch.service.start();
    await updateWatch();
    watch.takeSent();
  });

  tearDown(() async {
    await watch.close();
    await phone.close();
  });

  test('START on the watch: the phone has the line, the note and the alarm', () async {
    expect((await nextOnWatch())!.id, walkLine.syncId);

    await watch.service.requestStartLine(walkLine.syncId, pauses: false);
    expect((await nextOnWatch())!.id, callLine.syncId);
    final relayed = watch.bridge.sent.whereType<SwitchRequest>().single;
    await deliverToPhone();

    final block = await phone.runningBlock();
    expect(block.syncId, relayed.changeSyncId);
    expect(await phone.tracked(), [walk.syncId]);
    expect(block.planLineId, walkLine.syncId);
    expect(block.comment, 'round the lake');
    expect(relayed.plannedEnd, relayed.at.add(const Duration(minutes: 20)));
    expect(block.plannedEnd!.millisecondsSinceEpoch, relayed.plannedEnd!.millisecondsSinceEpoch);
    expect(relayed.alarmTitle, 'Walk · planned time is up');
    expect(relayed.alarmBody, bodyWithCallNext(relayed));
    expect(await phone.pausedBlocks(), isEmpty);

    await deliverToWatch();
    expect((await nextOnWatch())!.id, callLine.syncId);
  });

  test('START on the watch with the phone app closed reaches the phone when it opens', () async {
    phone.service.dispose();
    await watch.service.requestStartLine(walkLine.syncId, pauses: false);
    phone.bridge.pending = watch.takeSent();

    phone.start();
    await phone.service.start();
    await pumpEventQueue();

    final block = await phone.runningBlock();
    expect(block.planLineId, walkLine.syncId);
    expect(block.comment, 'round the lake');
    expect(block.plannedEnd, isNotNull);
    await updateWatch();
    expect((await nextOnWatch())!.id, callLine.syncId);
  });

  test('a snapshot from before the tap does not bring the started line back', () async {
    final before = await snapshotFromPhone();
    await watch.service.requestStartLine(walkLine.syncId, pauses: false);
    await watch.bridge.receive(before);

    expect((await nextOnWatch())!.id, callLine.syncId);
    expect((await watch.runningBlock()).planLineId, walkLine.syncId);
  });

  test('a second START of the same line opens no second block', () async {
    await watch.service.requestStartLine(walkLine.syncId, pauses: false);
    await watch.service.requestStartLine(walkLine.syncId, pauses: false);

    expect(watch.bridge.sent.whereType<SwitchRequest>(), hasLength(1));
  });

  test('SWAP is one switch that leaves what ran waiting, with no Unnamed block', () async {
    final emailBlock = await phone.runningBlock();
    await watch.service.requestStartLine(walkLine.syncId, pauses: true);
    expect(watch.bridge.sent.whereType<SwitchRequest>(), hasLength(1));
    await deliverToPhone();

    expect((await phone.pausedBlocks()).single.change.syncId, emailBlock.syncId);
    expect((await phone.runningBlock()).planLineId, walkLine.syncId);
    expect(await phone.changes.loadChanges(), hasLength(2));
  });

  test('Back on the watch keeps the line, and its alarm names what is next', () async {
    await watch.service.requestStartLine(walkLine.syncId, pauses: false);
    await watch.service.requestInterrupt();
    await deliverToPhone();
    await deliverToWatch();

    await watch.service.requestBringBack((await watch.pausedBlocks()).single);
    final relayed = watch.bridge.sent.whereType<SwitchRequest>().single;
    expect((await watch.runningBlock()).planLineId, walkLine.syncId);
    expect(relayed.alarmBody, bodyWithCallNext(relayed));
    await deliverToPhone();

    final block = await phone.runningBlock();
    expect(block.planLineId, walkLine.syncId);
    expect(block.comment, 'round the lake');
    expect((await nextOnWatch())!.id, callLine.syncId);
  });

  test('a block the phone started and paused keeps its line through a Back on the watch', () async {
    final started = await phone.changes.switchTo(
      walk.syncId,
      at: DateTime.now().subtract(const Duration(minutes: 2)),
      opensWith: BlockOpening.ofLine(walkLine, at: DateTime.now()),
    );
    await phone.activities.ensureUnsorted();
    await phone.changes.switchTo(
      kUnsortedActivityId,
      at: DateTime.now().subtract(const Duration(minutes: 1)),
      pauses: true,
    );
    await updateWatch();
    watch.takeSent();

    final paused = (await watch.pausedBlocks()).single;
    expect(paused.change.syncId, started.syncId);
    await watch.service.requestBringBack(paused);

    final offered = (await watch.store.pendingChanges()).last;
    expect(offered.syncId, (await watch.runningBlock()).syncId);
    expect(offered.planLineId, walkLine.syncId);
  });

  test('a plan made in the evening shows on the watch the next morning', () async {
    final breakfast = await plan(email, day: tomorrow, note: 'inbox zero', minutes: 15);
    await phone.plan.moveLines(
      [breakfast],
      day: tomorrow,
      before: (await phone.plan.loadLines()).firstWhere((line) => line.day == tomorrow),
    );
    await pumpEventQueue();
    await deliverToWatch();

    final morning = instantOnPlanDay(tomorrow, 8 * 60);
    final next = (await nextOnWatch(morning))!;
    expect(next.id, breakfast.syncId);
    expect(next.activity.name, 'Email');
    expect(next.note, 'inbox zero');
    expect(next.minutes, 15);
  });

  test('a phone app that sends no plan leaves the watch without a Next', () async {
    final payload = (await snapshotFromPhone()).toPayload()..remove('next');
    await watch.bridge.receive(BookmarkSnapshot.fromPayload(payload));

    expect(await nextOnWatch(), isNull);
  });

  test('picking what is next on the watch starts its line', () async {
    await watch.service.requestSwitch(walk.syncId);

    final relayed = watch.bridge.sent.whereType<SwitchRequest>().single;
    expect(relayed.planLineId, walkLine.syncId);
    expect(relayed.comment, 'round the lake');
    expect(relayed.plannedEnd, relayed.at.add(const Duration(minutes: 20)));
    expect(relayed.alarmBody, bodyWithCallNext(relayed));
  });

  test('picking anything else on the watch leaves the plan alone', () async {
    await watch.service.requestSwitch(call.syncId);

    final relayed = watch.bridge.sent.whereType<SwitchRequest>().single;
    expect(relayed.planLineId, isNull);
    expect(relayed.plannedEnd, isNull);
    expect(relayed.alarmBody, isNull);
    expect((await nextOnWatch())!.id, walkLine.syncId);
  });

  test('going back to an earlier block keeps its note when the line has none', () async {
    await phone.plan.setLineNote(walkLine.syncId, null);
    await updateWatch();
    final running = await watch.runningBlock();
    await watch.changes.setComment(running.syncId, 'with the dog');
    final walkWithNote = Block(
      change: await watch.runningBlock(),
      activities: [
        for (final a in await watch.activities.loadActivities())
          if (a.syncId == walk.syncId) a,
      ],
      start: running.changedAt,
      end: DateTime.now(),
    );

    await watch.service.requestResume(walkWithNote);

    final relayed = watch.bridge.sent.whereType<SwitchRequest>().single;
    expect(relayed.planLineId, walkLine.syncId);
    expect(relayed.comment, 'with the dog');
  });

  group('naming the running block on the watch', () {
    late ActivityChange unnamed;

    setUp(() async {
      await watch.service.startUnsorted();
      await deliverToPhone();
      await deliverToWatch();
      unnamed = await watch.runningBlock();
    });

    test('as what is next takes its line, with the minutes from the start of the block', () async {
      await watch.service.requestAssign(changeSyncId: unnamed.syncId, activityId: walk.syncId);
      expect((await nextOnWatch())!.id, callLine.syncId);
      await deliverToPhone();

      final block = await phone.runningBlock();
      expect(block.syncId, unnamed.syncId);
      expect(await phone.tracked(), [walk.syncId]);
      expect(block.planLineId, walkLine.syncId);
      expect(block.comment, 'round the lake');
      expect(block.plannedEnd, unnamed.changedAt.add(const Duration(minutes: 20)));
    });

    test('keeps the note and the plan the block has', () async {
      final ownEnd = unnamed.changedAt.add(const Duration(minutes: 50));
      await phone.changes.setComment(unnamed.syncId, 'asked at the door');
      await phone.changes.setPlannedEnd(unnamed.syncId, ownEnd);
      await updateWatch();

      await watch.service.requestAssign(changeSyncId: unnamed.syncId, activityId: walk.syncId);
      await deliverToPhone();

      for (final device in [watch, phone]) {
        final block = await device.runningBlock();
        expect(block.planLineId, walkLine.syncId);
        expect(block.comment, 'asked at the door');
        expect(block.plannedEnd, ownEnd);
      }
    });

    test('sends the alarm of its planned end', () async {
      await watch.service.requestAssign(changeSyncId: unnamed.syncId, activityId: walk.syncId);

      final alarm = watch.bridge.sent.whereType<AssignRequest>().single.alarm!;
      expect(alarm.startedAt, unnamed.changedAt);
      expect(alarm.plannedEnd, unnamed.changedAt.add(const Duration(minutes: 20)));
      expect(alarm.title, 'Walk · planned time is up');
      expect(alarm.body, contains('Next: Call'));
    });

    test('as what is next again, after another name, still sends its line', () async {
      for (final activity in [walk, email, walk]) {
        await watch.service.requestAssign(
          changeSyncId: unnamed.syncId,
          activityId: activity.syncId,
        );
      }

      final last = watch.bridge.sent.whereType<AssignRequest>().last;
      expect(last.planLineId, walkLine.syncId);
      expect(last.alarm!.plannedEnd, unnamed.changedAt.add(const Duration(minutes: 20)));
      await phone.bridge.receive(last);
      expect((await phone.runningBlock()).planLineId, walkLine.syncId);
    });

    test('as anything else sends no line', () async {
      await watch.service.requestAssign(changeSyncId: unnamed.syncId, activityId: email.syncId);

      final sent = watch.bridge.sent.whereType<AssignRequest>().single;
      expect(sent.planLineId, isNull);
      expect(sent.alarm, isNull);
      expect((await nextOnWatch())!.id, walkLine.syncId);
    });

    test('keeps its plan to offer when it is named while a sync is out', () async {
      final pushed = (await watch.changes.changeById(unnamed.syncId))!.version;
      await watch.service.requestAssign(changeSyncId: unnamed.syncId, activityId: walk.syncId);
      await watch.store.markSynced(
        activityVersions: const {},
        changeVersions: {unnamed.syncId: pushed},
      );

      final offered = (await watch.store.pendingChanges()).singleWhere(
        (change) => change.syncId == unnamed.syncId,
      );
      expect(offered.namesPlan, isTrue);
    });

    test('offers the server its plan until the phone has it', () async {
      final before = await snapshotFromPhone();
      await watch.service.requestAssign(changeSyncId: unnamed.syncId, activityId: walk.syncId);
      await watch.bridge.receive(before);

      final offered = (await watch.store.pendingChanges()).singleWhere(
        (change) => change.syncId == unnamed.syncId,
      );
      expect(offered.namesPlan, isTrue);
      expect(offered.plannedEnd, unnamed.changedAt.add(const Duration(minutes: 20)));
      expect(offered.planLineId, walkLine.syncId);
    });
  });

  test('a change of the plan reaches the watch at once', () async {
    await phone.plan.dropLines([walkLine.syncId]);
    await pumpEventQueue();
    await deliverToWatch();

    expect((await nextOnWatch())!.id, callLine.syncId);
  });

  test('the snapshot has ten waiting lines of each day, and the routine step they are', () async {
    await phone.plan.addLines(
      day: today,
      routineName: 'Morning',
      steps: [for (var i = 0; i < 12; i++) RoutineStep(activityId: email.syncId)],
    );
    for (var i = 0; i < 12; i++) {
      await plan(email, day: tomorrow);
    }

    final next = (await snapshotFromPhone()).next!;
    expect(next.where((line) => line.day == today), hasLength(10));
    expect(next.where((line) => line.day == tomorrow), hasLength(10));
    expect(next[2].routineLabel, 'Morning · 1 of 12');
  });

  test('a fixed line further down than ten is sent all the same', () async {
    for (var i = 0; i < 12; i++) {
      await plan(email);
    }
    final [fixed] = await phone.plan.addLines(
      day: today,
      steps: [RoutineStep(activityId: call.syncId, startsAt: 12 * 60 + 30)],
    );

    final ofToday = (await snapshotFromPhone()).next!.where((line) => line.day == today);
    expect(ofToday, hasLength(10));
    expect(ofToday.first.id, walkLine.syncId);
    expect(ofToday.last.id, fixed.syncId);
  });

  test('a line whose activity was deleted elsewhere is not offered as Next', () async {
    await watch.activities.deleteActivity(walk.syncId);
    expect((await nextOnWatch())!.id, callLine.syncId);
  });

  test('a day left behind is not sent', () async {
    final yesterday = planDayOf(DateTime.now().subtract(const Duration(days: 1)));
    await plan(email, day: yesterday);

    final next = (await snapshotFromPhone()).next!;
    expect({for (final line in next) line.day}, {today, tomorrow});
  });
}

String _timeOfDay(DateTime at) =>
    '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
