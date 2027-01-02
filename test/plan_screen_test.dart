// The plan on the phone screens: Next on the Now screen, the plan page over it,
// and the plan beside it where the window is wide enough.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_tracker/data/database.dart';
import 'package:time_tracker/data/drift_plan_repository.dart';
import 'package:time_tracker/data/drift_repositories.dart';
import 'package:time_tracker/domain/plan_day.dart';
import 'package:time_tracker/domain/routine_step.dart';
import 'package:time_tracker/phone/screens/now_screen.dart';
import 'package:time_tracker/phone/screens/plan_screen.dart';
import 'package:time_tracker/phone/widgets/plan_list.dart';

import 'support/flow_harness.dart';

const _phone = Size(400, 880);

String get _today => planDayOf(DateTime.now());
String get _tomorrow => planDayAfter(_today);
String get _yesterday => planDayOf(DateTime.now().subtract(const Duration(days: 1)));

/// Walk 20m, Email 25m and Review planned for [day], with Report running.
Future<void> Function(AppDatabase) _planned({String? day}) => (db) async {
  final activities = DriftActivityRepository(db);
  final plan = DriftPlanRepository(db);
  final report = await activities.createActivity(name: 'Report', color: '#4F8FEE');
  await DriftChangeRepository(
    db,
  ).switchTo(report.syncId, at: DateTime.now().subtract(const Duration(minutes: 10)));
  for (final (name, minutes) in [('Walk', 20), ('Email', 25), ('Review', null)]) {
    final activity = await activities.createActivity(name: name, color: '#EE7C4F');
    await plan.addLines(
      day: day ?? _today,
      steps: [RoutineStep(activityId: activity.syncId, minutes: minutes)],
    );
  }
};

final _nextCard = find.byKey(const ValueKey('next-card'));

Finder _inNext(Finder matching) => find.descendant(of: _nextCard, matching: matching);

Future<Map<String, PlanLine>> _linesByName(AppDatabase db) async {
  final names = {
    for (final activity in await DriftActivityRepository(db).loadActivities())
      activity.syncId: activity.name,
  };
  final lines = await DriftPlanRepository(db).loadLines();
  return {for (final line in lines) names[line.activityId]!: line};
}

Future<Finder> _rowOf(AppDatabase db, String name) async =>
    find.byKey(ValueKey('plan-${(await _linesByName(db))[name]!.syncId}'));

Future<List<String>> _shownOrder(WidgetTester tester, AppDatabase db) async {
  final tops = {
    for (final name in (await _linesByName(db)).keys)
      name: tester.getTopLeft(await _rowOf(db, name)).dy,
  };
  return tops.keys.toList()..sort((a, b) => tops[a]!.compareTo(tops[b]!));
}

Future<void> _openPlan(WidgetTester tester) async {
  await tester.tap(find.text('PLAN ›'));
  await settle(tester);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await settle(tester, frames: 2);
  await tester.tap(finder);
  await settle(tester);
}

void main() {
  setUpAll(loadMonoFont);

  testWidgets('START begins the line and ends what ran', (tester) async {
    final db = await bootApp(tester, viewport: _phone, seed: _planned());
    expect(_inNext(find.text('Walk')), findsOneWidget);
    expect(_inNext(find.text('then Email')), findsOneWidget);

    await _tap(tester, _inNext(find.text('▶ START')));

    final changes = DriftChangeRepository(db);
    final current = (await changes.currentChange())!;
    expect(current.planLineId, (await _linesByName(db))['Walk']!.syncId);
    expect(current.plannedEnd!.difference(current.changedAt), const Duration(minutes: 20));
    expect(await changes.loadPausedBlocks(), isEmpty);
    expect(_inNext(find.text('Email')), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('SWAP leaves the running block waiting under Paused', (tester) async {
    final db = await bootApp(tester, viewport: _phone, seed: _planned());

    await _tap(tester, _inNext(find.text('⇅ SWAP')));

    expect(await DriftChangeRepository(db).loadPausedBlocks(), hasLength(1));
    expect(inScreen(NowScreen, find.text('PAUSED')), findsOneWidget);
    expect(_inNext(find.text('Email')), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('a paused line waits in the plan, and BACK returns to it', (tester) async {
    final db = await bootApp(tester, viewport: _phone, seed: _planned());
    await _tap(tester, _inNext(find.text('▶ START')));
    await _tap(tester, _inNext(find.text('⇅ SWAP')));
    await _openPlan(tester);
    final walk = await _rowOf(db, 'Walk');
    expect(find.descendant(of: walk, matching: find.textContaining('paused')), findsOneWidget);

    await tester.tap(find.descendant(of: walk, matching: find.text('BACK')));
    await settle(tester);

    final current = (await DriftChangeRepository(db).currentChange())!;
    expect(current.planLineId, (await _linesByName(db))['Walk']!.syncId);
    expect(find.descendant(of: walk, matching: find.textContaining('now')), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('✕ drops Next for today, and UNDO puts it back first', (tester) async {
    final db = await bootApp(tester, viewport: _phone, seed: _planned());

    await _tap(tester, _inNext(find.byTooltip('Not today')));
    expect(_inNext(find.text('Email')), findsOneWidget);
    expect(find.text('dropped · Walk'), findsOneWidget);

    await tester.tap(find.text('UNDO'));
    await settle(tester);
    expect(_inNext(find.text('Walk')), findsOneWidget);
    expect((await _linesByName(db)).keys, containsAll(['Walk', 'Email', 'Review']));

    await disposeApp(tester);
  });

  testWidgets('a line is dragged by its handle, and the first one is Next', (tester) async {
    final db = await bootApp(tester, viewport: _phone, seed: _planned());
    await _openPlan(tester);
    expect(await _shownOrder(tester, db), ['Walk', 'Email', 'Review']);

    final handle = tester.getCenter(find.bySemanticsLabel('Move Review'));
    final nextHandle = tester.getCenter(find.bySemanticsLabel('Move Walk'));
    final drag = await tester.startGesture(handle);
    await tester.pump(const Duration(milliseconds: 50));
    for (var step = 1; step <= 10; step++) {
      await drag.moveTo(Offset.lerp(handle, nextHandle - const Offset(0, 40), step / 10)!);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await drag.up();
    await settle(tester);

    expect(await _shownOrder(tester, db), ['Review', 'Walk', 'Email']);
    expect(_inNext(find.text('Review')), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('BRING takes one left line into today, DROP ALL the rest away', (tester) async {
    final db = await bootApp(
      tester,
      viewport: _phone,
      seed: _planned(day: _yesterday),
    );
    expect(_inNext(find.text('Nothing planned today')), findsOneWidget);
    expect(_inNext(find.textContaining('3 left from')), findsOneWidget);
    await _openPlan(tester);

    final walk = (await _linesByName(db))['Walk']!;
    final left = find.byKey(ValueKey('left-${walk.syncId}'));
    await tester.tap(find.descendant(of: left, matching: find.text('BRING')));
    await settle(tester);
    expect((await _linesByName(db))['Walk']!.day, _today);
    expect(_inNext(find.text('Walk')), findsOneWidget);

    await tester.tap(find.text('DROP ALL'));
    await settle(tester);
    expect((await _linesByName(db)).keys, ['Walk']);

    await disposeApp(tester);
  });

  testWidgets('the add bar takes a name with minutes, for the day it shows', (tester) async {
    final db = await bootApp(tester, viewport: _phone, seed: _planned());
    await _openPlan(tester);
    await tester.tap(find.text('TOMORROW'));
    await settle(tester);
    expect(find.text('Nothing planned for tomorrow yet.'), findsOneWidget);

    await tester.enterText(inScreen(PlanPane, find.byType(TextField)), 'report 90');
    await settle(tester, frames: 2);
    await tester.tap(find.text('ADD'));
    await settle(tester);

    final report = (await _linesByName(db))['Report']!;
    expect((report.day, report.minutes), (_tomorrow, 90));
    expect(find.text('1 planned · 1h 30m'), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('the sheet moves a line to tomorrow with its note', (tester) async {
    final db = await bootApp(tester, viewport: _phone, seed: _planned());
    await _openPlan(tester);
    await tester.tap(find.descendant(of: await _rowOf(db, 'Email'), matching: find.text('Email')));
    await settle(tester);
    await tester.enterText(find.byType(TextField).last, 'the long thread');
    await _tap(tester, find.text('TOMORROW').last);

    final email = (await _linesByName(db))['Email']!;
    expect((email.day, email.note), (_tomorrow, 'the long thread'));
    expect(await _rowOf(db, 'Email'), findsNothing);

    await disposeApp(tester);
  });

  testWidgets('at 899 px the plan is a page over Now, at 900 a column beside it', (tester) async {
    await bootApp(tester, viewport: const Size(899, 800), seed: _planned());
    expect(find.byType(PlanPane), findsNothing);
    await _openPlan(tester);
    expect(find.byType(PlanScreen), findsOneWidget);

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(PlanScreen), findsNothing);

    tester.view.physicalSize = const Size(900, 800);
    await settle(tester);
    expect(find.text('PLAN ›'), findsNothing);
    expect(_nextCard, findsOneWidget);
    expect(
      tester.getTopLeft(find.byType(PlanPane)).dx,
      greaterThan(tester.getTopRight(inScreen(NowScreen, find.text('▶ START NOW'))).dx / 2),
    );
    expect(find.descendant(of: find.byType(PlanPane), matching: _nextCard), findsOneWidget);
    expect(tester.takeException(), isNull);

    await disposeApp(tester);
  });

  testWidgets('tapping Now again leaves the plan', (tester) async {
    await bootApp(tester, viewport: _phone, seed: _planned());
    await _openPlan(tester);
    await openTab(tester, 'NOW');
    expect(find.byType(PlanScreen), findsNothing);
    await disposeApp(tester);
  });
}
