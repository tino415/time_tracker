// Starting an activity in a new block straight from the Activities list and
// from a Reports bar, with the ▶ chip the timeline already offers as "track
// again". The tap writes at the present and leaves you on the tab you were on.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_tracker/data/database.dart';
import 'package:time_tracker/data/drift_repositories.dart';
import 'package:time_tracker/data/providers.dart';
import 'package:time_tracker/domain/reporting.dart';
import 'package:time_tracker/phone/phone_app.dart';
import 'package:time_tracker/phone/screens/activities_screen.dart';
import 'package:time_tracker/phone/screens/reports_screen.dart';
import 'package:time_tracker/phone/widgets/neo.dart';
import 'package:time_tracker/phone/widgets/start_chip.dart';

import 'support/flow_harness.dart';

/// Tall enough that every drilled-open report bar is built.
const _phone = Size(400, 1400);

const _activitiesTab = 3;

/// Last Sunday at [hour]:[minute], so a stepped-back week report is complete.
DateTime _at(int hour, [int minute = 0]) {
  final week = localWeekRange(DateTime.now()).start;
  return DateTime(week.year, week.month, week.day - 1, hour, minute);
}

/// Work > {Payout > {CU-1, CU-2}, Time tracker}, plus a top-level Break.
/// Time tracker is the activity running now.
Future<void> _seed(AppDatabase db) async {
  final activities = DriftActivityRepository(db);
  final changes = DriftChangeRepository(db);

  final work = await activities.createActivity(name: 'Work', color: '#4F8FEE');
  final payout = await activities.createActivity(
    name: 'Payout',
    color: '#EE7C4F',
    parentId: work.syncId,
  );
  final tracker = await activities.createActivity(
    name: 'Time tracker',
    color: '#4FEE8F',
    parentId: work.syncId,
  );
  final cu1 = await activities.createActivity(
    name: 'CU-1 Refund webhook',
    color: '#EE7C4F',
    parentId: payout.syncId,
  );
  final cu2 = await activities.createActivity(
    name: 'CU-2 Payout report',
    color: '#EE7C4F',
    parentId: payout.syncId,
  );
  final brk = await activities.createActivity(name: 'Break', color: '#9A9B95');

  await changes.switchTo(brk.syncId, at: _at(19, 30));
  await changes.switchTo(payout.syncId, at: _at(20));
  await changes.switchTo(cu1.syncId, at: _at(21));
  await changes.switchTo(cu2.syncId, at: _at(22));
  await changes.switchTo(tracker.syncId, at: _at(23));
}

Finder _startChips(Type screen) => inScreen(
  screen,
  find.byWidgetPredicate((w) => w is StartChip && w.label == 'start in new block'),
);

Finder _startChipOn(Type screen, String rowText) => find.descendant(
  of: find
      .ancestor(of: inScreen(screen, find.text(rowText)), matching: find.byType(NeoPressable))
      .first,
  matching: _startChips(screen),
);

const _allActivities = [
  'Work',
  'Payout',
  'Time tracker',
  'CU-1 Refund webhook',
  'CU-2 Payout report',
  'Break',
];

bool _highlighted(WidgetTester tester, Type screen, String rowText) =>
    tester
        .widget<NeoPressable>(
          find
              .ancestor(
                of: inScreen(screen, find.text(rowText)),
                matching: find.byType(NeoPressable),
              )
              .first,
        )
        .fill !=
    null;

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(PhoneApp)));

List<String> _runningNames(WidgetTester tester) => [
  for (final a in _container(tester).read(currentBlockProvider)!.activities) a.name,
];

Future<void> _openActivitiesUnfolded(WidgetTester tester) async {
  await openTab(tester, 'ACTIVITIES');
  for (final parent in ['Work', 'Payout']) {
    await tester.tap(
      find.descendant(
        of: find
            .ancestor(
              of: inScreen(ActivitiesScreen, find.text(parent)),
              matching: find.byType(NeoPressable),
            )
            .first,
        matching: find.textContaining('▸'),
      ),
    );
    await settle(tester);
  }
}

Future<void> _openLastWeekReportDrilled(WidgetTester tester) async {
  await openTab(tester, 'REPORTS');
  await tester.tap(inScreen(ReportsScreen, find.text('‹')));
  await settle(tester);
  await tester.tap(inScreen(ReportsScreen, find.text('Work')));
  await settle(tester);
  await tester.tap(inScreen(ReportsScreen, find.text('Payout')));
  await settle(tester);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadMonoFont();
  });

  testWidgets('an Activities row starts its activity and stays on Activities', (tester) async {
    await bootApp(tester, viewport: _phone, seed: _seed);
    await _openActivitiesUnfolded(tester);

    await tester.tap(_startChipOn(ActivitiesScreen, 'CU-1 Refund webhook'));
    await settle(tester);

    expect(_runningNames(tester), ['CU-1 Refund webhook']);
    expect(_container(tester).read(tabProvider), _activitiesTab);

    await disposeApp(tester);
  });

  testWidgets('a double tap on a start opens one block, not two', (tester) async {
    final db = await bootApp(tester, viewport: _phone, seed: _seed);
    await _openActivitiesUnfolded(tester);

    final chip = _startChipOn(ActivitiesScreen, 'CU-1 Refund webhook');
    await tester.tap(chip);
    await tester.tap(chip);
    await settle(tester);

    expect(await DriftChangeRepository(db).loadChanges(), hasLength(6));

    await disposeApp(tester);
  });

  testWidgets('the running row starts its activity again in a new block', (tester) async {
    final db = await bootApp(tester, viewport: _phone, seed: _seed);
    await _openActivitiesUnfolded(tester);

    await tester.tap(_startChipOn(ActivitiesScreen, 'Time tracker'));
    await settle(tester);

    expect(await DriftChangeRepository(db).loadChanges(), hasLength(6));
    expect(_runningNames(tester), ['Time tracker']);

    await disposeApp(tester);
  });

  testWidgets('every Activities row has a start, and only the running one is highlighted', (
    tester,
  ) async {
    await bootApp(tester, viewport: _phone, seed: _seed);
    await _openActivitiesUnfolded(tester);

    for (final name in _allActivities) {
      expect(_startChipOn(ActivitiesScreen, name), findsOneWidget, reason: name);
      expect(_highlighted(tester, ActivitiesScreen, name), name == 'Time tracker', reason: name);
    }
    expect(_startChips(ActivitiesScreen), findsNWidgets(6));

    await disposeApp(tester);
  });

  testWidgets('a Reports child bar starts its activity and keeps the drill open', (tester) async {
    await bootApp(tester, viewport: _phone, seed: _seed);
    await _openLastWeekReportDrilled(tester);

    await tester.tap(_startChipOn(ReportsScreen, 'CU-1 Refund webhook'));
    await settle(tester);

    expect(_runningNames(tester), ['CU-1 Refund webhook']);
    expect(inScreen(ReportsScreen, find.text('CU-2 Payout report')), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('only the direct bar has no start on Reports, and the running bar is highlighted', (
    tester,
  ) async {
    await bootApp(tester, viewport: _phone, seed: _seed);
    await _openLastWeekReportDrilled(tester);

    expect(_startChipOn(ReportsScreen, 'direct'), findsNothing);
    for (final name in _allActivities) {
      expect(_startChipOn(ReportsScreen, name), findsOneWidget, reason: name);
      expect(_highlighted(tester, ReportsScreen, name), name == 'Time tracker', reason: name);
    }
    expect(_startChips(ReportsScreen), findsNWidgets(6));

    await disposeApp(tester);
  });

  testWidgets('the row bodies keep their own taps', (tester) async {
    await bootApp(tester, viewport: _phone, seed: _seed);
    await openTab(tester, 'REPORTS');
    await tester.tap(inScreen(ReportsScreen, find.text('‹')));
    await settle(tester);

    await tester.tap(inScreen(ReportsScreen, find.text('Work')));
    await settle(tester);
    expect(inScreen(ReportsScreen, find.text('Payout')), findsOneWidget);

    await openTab(tester, 'ACTIVITIES');
    await tester.tap(inScreen(ActivitiesScreen, find.text('Break')));
    await settle(tester);
    expect(editorNameField, findsOneWidget);
    expect(_runningNames(tester), ['Time tracker']);

    await disposeApp(tester);
  });
}
