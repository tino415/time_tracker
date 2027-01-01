// The Now screen's Paused section and the Interrupted button beside start now.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_tracker/data/database.dart';
import 'package:time_tracker/data/drift_repositories.dart';
import 'package:time_tracker/domain/unsorted.dart';
import 'package:time_tracker/format.dart';
import 'package:time_tracker/phone/screens/now_screen.dart';

import 'support/flow_harness.dart';

const _phone = Size(400, 880);
const _narrow = Size(320, 880);

final _interrupted = inScreen(NowScreen, find.text('‖ INTERRUPTED'));
final _startNow = inScreen(NowScreen, find.text('▶ START NOW'));

DateTime _minutesAgo(int minutes) => DateTime.now().subtract(Duration(minutes: minutes));

/// Report with a note and 30 minutes left, paused 5 minutes ago by [count] - 1
/// more pauses, each a minute long, with an unnamed block running since.
Future<void> _seedWaiting(AppDatabase db, {required int count}) async {
  final activities = DriftActivityRepository(db);
  final changes = DriftChangeRepository(db);
  await activities.ensureUnsorted();
  final report = await activities.createActivity(name: 'Report', color: '#4F8FEE');
  final pausedAt = _minutesAgo(30);
  final first = await changes.switchTo(report.syncId, at: _minutesAgo(60));
  await changes.setComment(first.syncId, 'chapter two');
  await changes.setPlannedEnd(first.syncId, pausedAt.add(const Duration(minutes: 30)));
  for (var i = 1; i < count; i++) {
    final other = await activities.createActivity(name: 'Other $i', color: '#EE7C4F');
    await changes.switchTo(other.syncId, at: pausedAt.add(Duration(minutes: i - 1)), pauses: true);
  }
  await changes.switchTo(
    kUnsortedActivityId,
    at: pausedAt.add(Duration(minutes: count - 1)),
    pauses: true,
  );
}

Finder _row(String changeId) => find.byKey(ValueKey('paused-$changeId'));

Finder _inRow(String changeId, Finder matching) =>
    find.descendant(of: _row(changeId), matching: matching);

void main() {
  setUpAll(loadMonoFont);

  testWidgets('Interrupted is offered only while something runs', (tester) async {
    final db = await bootApp(
      tester,
      viewport: _phone,
      seed: (db) async {
        await DriftActivityRepository(db).createActivity(name: 'Report', color: '#4F8FEE');
      },
    );
    expect(_startNow, findsOneWidget);
    expect(_interrupted, findsNothing);

    await tester.tap(_startNow);
    await settle(tester);
    expect(_interrupted, findsOneWidget);
    expect(find.text('PAUSED'), findsNothing);

    await tester.tap(_interrupted);
    await tester.tap(_interrupted);
    await settle(tester);
    expect(find.text('PAUSED'), findsOneWidget);
    expect(await DriftChangeRepository(db).loadChanges(), hasLength(2));

    await disposeApp(tester);
  });

  testWidgets('a row says what waits, and BACK brings it back', (tester) async {
    final db = await bootApp(tester, viewport: _phone, seed: (db) => _seedWaiting(db, count: 1));
    final changes = DriftChangeRepository(db);
    final paused = (await changes.loadPausedBlocks()).single;
    final id = paused.change.syncId;
    final pausedAt = formatTimestamp(paused.closedBy.changedAt, DateTime.now());

    expect(_inRow(id, find.text('Report')), findsOneWidget);
    expect(_inRow(id, find.text('30m left · $pausedAt')), findsOneWidget);
    expect(_inRow(id, find.text('✎ chapter two')), findsOneWidget);

    await tester.tap(_inRow(id, find.text('BACK')));
    await settle(tester);

    expect(_row(id), findsNothing);
    final current = (await changes.currentChange())!;
    expect(current.comment, 'chapter two');
    expect(current.plannedEnd!.difference(current.changedAt), const Duration(minutes: 30));

    await disposeApp(tester);
  });

  testWidgets('✕ takes the row away and starts nothing', (tester) async {
    final db = await bootApp(tester, viewport: _phone, seed: (db) => _seedWaiting(db, count: 1));
    final changes = DriftChangeRepository(db);
    final before = (await changes.currentChange())!;
    final id = (await changes.loadPausedBlocks()).single.change.syncId;

    await tester.tap(_inRow(id, find.byTooltip('Stop waiting')));
    await settle(tester);

    expect(_row(id), findsNothing);
    expect(find.text('PAUSED'), findsNothing);
    expect((await changes.currentChange())!.syncId, before.syncId);

    await disposeApp(tester);
  });

  testWidgets('three rows show, and "show 2 more" opens the rest', (tester) async {
    final db = await bootApp(tester, viewport: _narrow, seed: (db) => _seedWaiting(db, count: 5));
    final ids = [
      for (final paused in await DriftChangeRepository(db).loadPausedBlocks()) paused.change.syncId,
    ];
    expect(ids, hasLength(5));
    expect(tester.takeException(), isNull);

    for (final id in ids.take(3)) {
      expect(_row(id), findsOneWidget);
    }
    expect(_row(ids[3]), findsNothing);
    expect(tester.getTopLeft(_row(ids[0])).dy, lessThan(tester.getTopLeft(_row(ids[1])).dy));

    final showMore = find.text('SHOW 2 MORE');
    await tester.ensureVisible(showMore);
    await settle(tester);
    await tester.tap(showMore);
    await settle(tester);
    expect(_row(ids[3]), findsOneWidget);
    expect(_row(ids[4]), findsOneWidget);

    final showFewer = find.text('SHOW FEWER');
    await tester.ensureVisible(showFewer);
    await settle(tester);
    await tester.tap(showFewer);
    await settle(tester);
    expect(_row(ids[3]), findsNothing);

    await disposeApp(tester);
  });
}
