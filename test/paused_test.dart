// Interrupted, Back and ✕ against the real Drift repositories (in-memory), and
// what a paused block's row says.

import 'package:clock/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_tracker/data/database.dart';
import 'package:time_tracker/data/drift_repositories.dart';
import 'package:time_tracker/data/tracker_controller.dart';
import 'package:time_tracker/domain/block.dart';
import 'package:time_tracker/domain/paused.dart';
import 'package:time_tracker/domain/unsorted.dart';

/// A Monday.
DateTime _at(int hour, [int minute = 0]) => DateTime(2026, 1, 5, hour, minute);

void main() {
  late AppDatabase db;
  late DriftActivityRepository activities;
  late DriftChangeRepository changes;
  late TrackerController controller;
  late Activity report;
  late Activity email;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    activities = DriftActivityRepository(db);
    changes = DriftChangeRepository(db);
    controller = TrackerController(activities, changes);
    report = await activities.createActivity(name: 'Report', color: '#333333');
    email = await activities.createActivity(name: 'Email', color: '#444444');
    await activities.ensureUnsorted();
  });

  tearDown(() => db.close());

  Future<List<Block>> newestFirst() async {
    final rows = await changes.loadChanges();
    return deriveBlocks(
      changes: rows,
      activityIdsByChange: {
        for (final row in rows) row.syncId: await changes.activityIdsForChange(row.syncId),
      },
      activitiesById: {for (final a in await activities.loadActivities()) a.syncId: a},
    );
  }

  Future<List<Block>> waiting() async => pausedBlocks(await newestFirst());

  Future<Block> running() async => (await newestFirst()).first;

  Future<ActivityChange> trackReport({DateTime? plannedEnd}) async {
    final change = await changes.switchTo(report.syncId, at: _at(9));
    await changes.setComment(change.syncId, 'chapter two');
    if (plannedEnd != null) await changes.setPlannedEnd(change.syncId, plannedEnd);
    return change;
  }

  Future<ActivityChange> interruptAt(DateTime at) =>
      changes.switchTo(kUnsortedActivityId, at: at, pauses: true);

  test('Interrupted leaves the running block waiting and starts an unnamed one', () async {
    final work = await trackReport();

    await controller.interrupt();

    expect((await running()).activities.single.syncId, kUnsortedActivityId);
    expect((await waiting()).single.change.syncId, work.syncId);
  });

  test('a double tap on Interrupted counts once', () async {
    final work = await trackReport();

    await controller.interrupt();
    await controller.interrupt();

    expect(await newestFirst(), hasLength(2));
    expect((await waiting()).single.change.syncId, work.syncId);
  });

  test('an interruption can be interrupted a second later', () async {
    await trackReport();
    final tappedAt = DateTime(2026, 1, 5, 9, 35);

    await withClock(Clock.fixed(tappedAt), controller.interrupt);
    await withClock(Clock.fixed(tappedAt.add(const Duration(seconds: 1))), controller.interrupt);

    expect(await newestFirst(), hasLength(3));
    expect(await waiting(), hasLength(2));
  });

  test('Interrupted right after a Back pauses the block again', () async {
    await trackReport();
    final tappedAt = Clock.fixed(_at(9, 30));
    await withClock(tappedAt, controller.interrupt);
    await controller.bringBack((await waiting()).single);
    await Future<void>.delayed(const Duration(milliseconds: 2));

    await withClock(tappedAt, controller.interrupt);

    expect((await waiting()).single.activities.single.syncId, report.syncId);
  });

  test('Back starts a new block with the activity, the note and the minutes left', () async {
    final work = await trackReport(plannedEnd: _at(10, 5));
    await interruptAt(_at(9, 35));

    await controller.bringBack((await waiting()).single);

    final back = await running();
    expect(back.change.syncId, isNot(work.syncId));
    expect(back.activities.single.syncId, report.syncId);
    expect(back.comment, 'chapter two');
    expect(back.change.plannedEnd!.difference(back.start), const Duration(minutes: 30));
    expect(await waiting(), isEmpty);
    expect(await newestFirst(), hasLength(3));
  });

  test('Back on work with no plan starts it with none', () async {
    await trackReport();
    await interruptAt(_at(9, 35));
    final paused = (await waiting()).single;

    await controller.bringBack(paused);

    expect(pausedRowText(paused, _at(9, 50)), '09:35');
    expect((await running()).activities.single.syncId, report.syncId);
    expect((await running()).change.plannedEnd, isNull);
  });

  test('Back on work whose plan was already over starts it with none', () async {
    await trackReport(plannedEnd: _at(9, 30));
    await interruptAt(_at(9, 35));
    final paused = (await waiting()).single;

    await controller.bringBack(paused);

    expect(pausedRowText(paused, _at(9, 50)), 'time is up · 09:35');
    expect((await running()).activities.single.syncId, report.syncId);
    expect((await running()).change.plannedEnd, isNull);
  });

  test('Back tapped twice starts one block', () async {
    await trackReport();
    await interruptAt(_at(9, 35));
    final paused = (await waiting()).single;

    await Future.wait([controller.bringBack(paused), controller.bringBack(paused)]);
    await controller.bringBack(paused);

    expect(await newestFirst(), hasLength(3));
  });

  test('Back brings back both activities of a block', () async {
    final work = await trackReport();
    await changes.addActivityToChange(work.syncId, email.syncId);
    await interruptAt(_at(9, 35));

    await controller.bringBack((await waiting()).single);

    expect({for (final a in (await running()).activities) a.name}, {'Report', 'Email'});
  });

  test('track again on a paused block is the same as Back', () async {
    await trackReport(plannedEnd: _at(10, 5));
    await interruptAt(_at(9, 35));

    await controller.resumeBlock((await waiting()).single);

    final back = await running();
    expect(back.comment, 'chapter two');
    expect(back.change.plannedEnd!.difference(back.start), const Duration(minutes: 30));
    expect(await waiting(), isEmpty);
  });

  test('✕ takes a block off the list and leaves what runs alone', () async {
    final work = await trackReport();
    final interruption = await interruptAt(_at(9, 35));

    await controller.dropPaused(work.syncId);

    expect(await waiting(), isEmpty);
    expect((await running()).change.syncId, interruption.syncId);
    expect(await newestFirst(), hasLength(2));
  });

  test('picking the same activity from the bookmarks leaves the paused one waiting', () async {
    final work = await trackReport();
    await interruptAt(_at(9, 35));

    await controller.switchTo(report.syncId);

    expect((await waiting()).single.change.syncId, work.syncId);
  });

  group('merging', () {
    test('the running interruption lets the work run on, no longer paused', () async {
      final work = await trackReport(plannedEnd: _at(10, 5));
      final interruption = await interruptAt(_at(9, 35));

      await controller.mergeIntoPrevious(interruption.syncId);

      final current = await running();
      expect(current.change.syncId, work.syncId);
      expect(current.change.paused, isFalse);
      expect(current.change.plannedEnd, _at(10, 5));
      expect(await waiting(), isEmpty);
    });

    test('an interruption that ended leaves the work waiting, with fewer minutes', () async {
      final work = await trackReport(plannedEnd: _at(10, 5));
      final interruption = await interruptAt(_at(9, 35));
      await changes.switchTo(email.syncId, at: _at(9, 50));
      expect(timeLeftOf((await waiting()).single), const Duration(minutes: 30));

      await controller.mergeIntoPrevious(interruption.syncId);

      final paused = (await waiting()).single;
      expect(paused.change.syncId, work.syncId);
      expect(timeLeftOf(paused), const Duration(minutes: 15));
    });

    test('a paused block into the one before takes it off the list', () async {
      await changes.switchTo(email.syncId, at: _at(8));
      final work = await trackReport();
      await interruptAt(_at(9, 35));

      await controller.mergeIntoPrevious(work.syncId);

      expect(await waiting(), isEmpty);
      expect(await changes.loadPausedBlocks(), isEmpty);
    });
  });

  test('two things wait, newest first, and Back takes only the one tapped', () async {
    final work = await trackReport();
    final phoneCall = await interruptAt(_at(9, 35));
    await interruptAt(_at(9, 40));
    expect(
      [for (final block in await waiting()) block.change.syncId],
      [phoneCall.syncId, work.syncId],
    );

    await controller.bringBack((await waiting()).last);

    expect((await running()).activities.single.syncId, report.syncId);
    expect((await waiting()).single.change.syncId, phoneCall.syncId);
  });

  test('the next day the work still waits, with its weekday and its minutes', () async {
    await trackReport(plannedEnd: _at(10, 5));
    await interruptAt(_at(9, 35));
    await changes.switchTo(email.syncId, at: DateTime(2026, 1, 6, 8));

    final paused = (await waiting()).single;

    expect(pausedRowText(paused, _at(9, 50)), '30m left · 09:35');
    expect(pausedRowText(paused, DateTime(2026, 1, 6, 9)), '30m left · Mon 09:35');
  });

  test('moving the end of a paused block corrects the minutes it has left', () async {
    await trackReport(plannedEnd: _at(10, 5));
    final interruption = await interruptAt(_at(9, 35));

    await changes.setChangedAt(interruption.syncId, _at(9, 25));

    expect(timeLeftOf((await waiting()).single), const Duration(minutes: 40));
  });

  test('loadPausedBlocks finds each paused block with the one that closed it', () async {
    final work = await trackReport();
    final interruption = await interruptAt(_at(9, 35));
    await changes.switchTo(email.syncId, at: _at(9, 50));

    final paused = (await changes.loadPausedBlocks()).single;

    expect(paused.change.syncId, work.syncId);
    expect(paused.activityIds, [report.syncId]);
    expect(paused.closedBy.syncId, interruption.syncId);
    expect(paused.closedByActivityIds, [kUnsortedActivityId]);
  });
}
