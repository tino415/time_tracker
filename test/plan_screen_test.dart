// The plan on the phone screens: Next on the Now screen, the plan page over it,
// and the plan beside it where the window is wide enough.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_tracker/data/database.dart';
import 'package:time_tracker/data/drift_plan_repository.dart';
import 'package:time_tracker/data/drift_repositories.dart';
import 'package:time_tracker/domain/plan_day.dart';
import 'package:time_tracker/domain/routine_step.dart';
import 'package:time_tracker/format.dart';
import 'package:time_tracker/phone/screens/now_screen.dart';
import 'package:time_tracker/phone/screens/plan_screen.dart';
import 'package:time_tracker/phone/widgets/plan_line_sheet.dart';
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

/// Report running, nothing planned, and a saved Morning: Walk 20m, Email 25m at
/// 07:30, Review and a step whose activity is gone.
Future<void> _savedMorning(AppDatabase db) async {
  await _planned()(db);
  final plan = DriftPlanRepository(db);
  final steps = [
    for (final line in await plan.loadLines())
      RoutineStep(
        activityId: line.activityId,
        minutes: line.minutes,
        startsAt: line.minutes == 25 ? 7 * 60 + 30 : null,
      ),
    const RoutineStep(activityId: 'deleted'),
  ];
  await plan.createRoutine(name: 'Morning', steps: steps);
  await plan.dropLines([for (final line in await plan.loadLines()) line.syncId]);
}

Future<List<Routine>> _routines(AppDatabase db) =>
    (db.select(db.routines)..where((routine) => routine.deletedAt.isNull())).get();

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

/// Drag the line of [moved] by its handle to above the line of [target].
Future<void> _dragAbove(WidgetTester tester, String moved, String target) async {
  final from = tester.getCenter(find.bySemanticsLabel('Move $moved'));
  final to = tester.getCenter(find.bySemanticsLabel('Move $target')) - const Offset(0, 40);
  final drag = await tester.startGesture(from);
  await tester.pump(const Duration(milliseconds: 50));
  for (var step = 1; step <= 10; step++) {
    await drag.moveTo(Offset.lerp(from, to, step / 10)!);
    await tester.pump(const Duration(milliseconds: 50));
  }
  await drag.up();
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

    await _dragAbove(tester, 'Review', 'Walk');

    expect(await _shownOrder(tester, db), ['Review', 'Walk', 'Email']);
    expect(_inNext(find.text('Review')), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('a line dragged above a Next that is due goes before the rest', (tester) async {
    final now = DateTime.now();
    final db = await bootApp(
      tester,
      viewport: _phone,
      seed: (db) async {
        await _planned()(db);
        final plan = DriftPlanRepository(db);
        await plan.setLineFixedTime(
          (await plan.loadLines()).last.syncId,
          now.hour * 60 + now.minute,
        );
      },
    );
    await _openPlan(tester);
    expect(await _shownOrder(tester, db), ['Review', 'Walk', 'Email']);

    await _dragAbove(tester, 'Email', 'Review');
    expect(await _shownOrder(tester, db), ['Review', 'Email', 'Walk']);

    await disposeApp(tester);
  });

  testWidgets('BRING takes one left line into today, DROP ALL the rest away', (tester) async {
    final db = await bootApp(
      tester,
      viewport: _phone,
      seed: _planned(day: _yesterday),
    );
    expect(_inNext(find.text('Nothing planned today')), findsOneWidget);
    expect(
      _inNext(find.text('3 left from ${formatWeekday(dateOfPlanDay(_yesterday))}')),
      findsOneWidget,
    );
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

  testWidgets('a fixed time in the hour March skips is kept by the sheet', (tester) async {
    final db = await bootApp(tester, viewport: _phone, seed: _planned());
    await _openPlan(tester);
    final plan = DriftPlanRepository(db);
    final walk = (await _linesByName(db))['Walk']!;
    final line = (await plan.addLines(
      day: '2027-03-28',
      steps: [RoutineStep(activityId: walk.activityId, startsAt: 2 * 60 + 30)],
    )).single;

    final list = tester.element(find.byType(PlanPane).first) as ConsumerStatefulElement;
    final closed = showPlanLineSheet(list, list, line);
    await settle(tester);
    expect(find.text('02:30'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    await closed;
    expect((await plan.lineById(line.syncId))!.startsAt, 2 * 60 + 30);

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

  testWidgets('a routine is added with one tap, as Next and one folded line', (tester) async {
    final db = await bootApp(tester, viewport: _phone, seed: _savedMorning);
    expect(_inNext(find.text('Nothing planned today')), findsOneWidget);

    await _tap(tester, _inNext(find.text('+ Morning')));
    final next = await DriftPlanRepository(db).loadLines();
    expect({for (final line in next) line.routineName}, {'Morning'});
    expect(next, hasLength(3));
    expect(_inNext(find.textContaining(RegExp(r'Morning · \d of 3'))), findsOneWidget);
    expect(_inNext(find.text('+ Morning')), findsNothing);

    await _openPlan(tester);
    expect(find.textContaining('2 steps · '), findsOneWidget);
    expect(find.text('Review'), findsNothing);

    await _tap(tester, find.text('▸ Morning'));
    expect(find.text('▾ Morning'), findsOneWidget);
    expect(find.text('Review'), findsOneWidget);

    await _tap(tester, find.text('ALL TO TOMORROW'));
    final days = [for (final line in await DriftPlanRepository(db).loadLines()) line.day];
    expect(days, [_tomorrow, _tomorrow, _tomorrow]);

    await tester.tap(find.text('TOMORROW'));
    await settle(tester);
    await _tap(tester, find.text('▾ Morning'));
    await _tap(tester, find.text('▸ Morning'));
    await _tap(tester, find.text('DROP ALL'));
    expect(await DriftPlanRepository(db).loadLines(), isEmpty);
    expect(find.text('dropped · 3 lines'), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('a routines page left open overnight saves the day it has become', (tester) async {
    await bootApp(
      tester,
      viewport: _phone,
      seed: _planned(day: _tomorrow),
    );
    await _openPlan(tester);
    await _tap(tester, find.text('ROUTINES ›'));
    expect(find.text('SAVE TODAY AS A ROUTINE'), findsNothing);

    await tester.pump(const Duration(days: 1));
    await settle(tester);
    expect(find.text('SAVE TODAY AS A ROUTINE'), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('today is saved as a routine, edited and added to the day shown', (tester) async {
    final db = await bootApp(tester, viewport: _phone, seed: _planned());
    final plan = DriftPlanRepository(db);
    await _openPlan(tester);
    await _tap(tester, find.text('ROUTINES ›'));
    await _tap(tester, find.text('SAVE TODAY AS A ROUTINE'));

    final name = find.descendant(
      of: find.byKey(const ValueKey('routine-name')),
      matching: find.byType(TextField),
    );
    expect(tester.widget<TextField>(name).controller!.text, startsWith('My '));
    await tester.enterText(name, 'Desk');
    await _tap(tester, find.byTooltip('Drop the step').first);
    await tester.enterText(find.byType(TextField).last, 'report 90');
    await settle(tester, frames: 2);
    await _tap(tester, find.text('ADD'));

    final desk = (await _routines(db)).single;
    expect(desk.name, 'Desk');
    expect([for (final step in desk.steps) step.minutes], [25, null, 90]);

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('3 steps · 1h 55m'), findsOneWidget);
    await _tap(tester, find.text('+ TODAY'));
    expect(find.text('Desk · added to today'), findsOneWidget);
    expect(await plan.loadLines(), hasLength(6));

    await _tap(tester, find.text('Desk'));
    await _tap(tester, find.text('DELETE'));
    expect(await _routines(db), isEmpty);
    expect(await plan.loadLines(), hasLength(6));

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(PlanPane), findsOneWidget);
    await disposeApp(tester);
  });

  testWidgets('beside the card the routines take the column of the plan', (tester) async {
    await bootApp(tester, viewport: const Size(1100, 800), seed: _savedMorning);
    await _tap(tester, find.text('ROUTINES ›'));
    expect(find.byType(PlanPane), findsNothing);
    expect(find.text('▶ START NOW'), findsOneWidget);
    expect(find.text('Morning'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(PlanPane), findsOneWidget);
    await disposeApp(tester);
  });
}
