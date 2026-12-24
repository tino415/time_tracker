// When this device arms its alert, and when it takes it back.

import 'package:clock/clock.dart';
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_tracker/data/database.dart';
import 'package:time_tracker/data/drift_repositories.dart';
import 'package:time_tracker/data/plan_alert_service.dart';
import 'package:time_tracker/data/providers.dart';
import 'package:time_tracker/domain/block.dart';

import 'support/fake_plan_alerts.dart';

final _openedAt = DateTime(2026, 1, 5, 14);

Block _running(String changeId, {Duration? planned, String name = 'Payout todos'}) => Block(
  change: ActivityChange(
    syncId: changeId,
    changedAt: _openedAt,
    plannedEnd: planned == null ? null : _openedAt.add(planned),
    version: 1,
    dirty: false,
  ),
  start: _openedAt,
  end: null,
  activities: [
    Activity(
      syncId: 'a',
      name: name,
      color: '#4F8FEE',
      bookmarked: false,
      aliases: const [],
      version: 1,
      dirty: false,
    ),
  ],
);

void main() {
  late FakePlanAlerts alerts;
  late PlanAlertService service;

  setUp(() {
    alerts = FakePlanAlerts();
    service = PlanAlertService(alerts);
  });

  void inFakeTime(void Function(FakeAsync async) body) => fakeAsync(body, initialTime: _openedAt);

  test('arms on a plan', () {
    inFakeTime((async) {
      service.follow(_running('c1', planned: const Duration(minutes: 25)));

      expect(alerts.calls, ['arm c1']);
      expect(alerts.armed!.endsAt, DateTime(2026, 1, 5, 14, 25));
    });
  });

  test('cancels on a switch', () {
    inFakeTime((async) {
      service.follow(_running('c1', planned: const Duration(minutes: 25)));
      async.elapse(const Duration(minutes: 5));
      service.follow(_running('c2'));

      expect(alerts.calls, ['arm c1', 'cancel']);
    });
  });

  test('arms again on a changed end', () {
    inFakeTime((async) {
      service.follow(_running('c1', planned: const Duration(minutes: 25)));
      async.elapse(const Duration(minutes: 5));
      service.follow(_running('c1', planned: const Duration(minutes: 50)));

      expect(alerts.calls, ['arm c1', 'arm c1']);
      expect(alerts.armed!.endsAt, DateTime(2026, 1, 5, 14, 50));
    });
  });

  test('arms again when the block is renamed, for the title', () {
    inFakeTime((async) {
      service.follow(_running('c1', planned: const Duration(minutes: 25)));
      service.follow(_running('c1', planned: const Duration(minutes: 25), name: 'Review'));

      expect(alerts.armed!.title, 'Review · planned time is up');
    });
  });

  test('arms nothing for a past end', () {
    inFakeTime((async) {
      async.elapse(const Duration(minutes: 30));
      service.follow(_running('c1', planned: const Duration(minutes: 25)));

      expect(alerts.armed, isNull);
      expect(alerts.calls, ['cancel']);
    });
  });

  test('takes back what a previous run of the app left armed', () {
    inFakeTime((async) {
      service.follow(_running('c2'));
      service.follow(_running('c2'));

      expect(alerts.calls, ['cancel']);
    });
  });

  test('leaves the alert alone once its own end has come', () {
    // A device without exact alarms may show it minutes late.
    inFakeTime((async) {
      service.follow(_running('c1', planned: const Duration(minutes: 25)));
      async.elapse(const Duration(minutes: 26));
      service.follow(_running('c1', planned: const Duration(minutes: 25)));

      expect(alerts.calls, ['arm c1']);

      service.follow(_running('c2'));
      expect(alerts.calls, ['arm c1', 'cancel']);
    });
  });

  test('takes the alert back when the plan moves into the past', () {
    inFakeTime((async) {
      service.follow(_running('c1', planned: const Duration(minutes: 25)));
      async.elapse(const Duration(minutes: 10));
      service.follow(_running('c1', planned: const Duration(minutes: 5)));

      expect(alerts.calls, ['arm c1', 'cancel']);
    });
  });

  test('arms again on resume, but never after the end', () {
    inFakeTime((async) {
      service.follow(_running('c1', planned: const Duration(minutes: 25)));
      service.onResumed();
      expect(alerts.calls, ['arm c1', 'arm c1']);

      async.elapse(const Duration(minutes: 25));
      service.onResumed();
      expect(alerts.calls, ['arm c1', 'arm c1']);
      expect(clock.now(), DateTime(2026, 1, 5, 14, 25));
    });
  });

  testWidgets('follows the running block of the database, once it is loaded', (tester) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final changes = DriftChangeRepository(db);
    final activity = await DriftActivityRepository(
      db,
    ).createActivity(name: 'Payout todos', color: '#4F8FEE');
    final planned = await changes.switchTo(activity.syncId);
    await changes.setPlannedEnd(planned.syncId, DateTime.now().add(const Duration(minutes: 25)));

    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        planAlertsProvider.overrideWithValue(alerts),
      ],
    );
    container.listen(planAlertServiceProvider, (_, _) {}, fireImmediately: true);
    await tester.pump(const Duration(milliseconds: 50));
    expect(alerts.calls, ['arm ${planned.syncId}']);
    expect(alerts.armed!.title, 'Payout todos · planned time is up');

    await changes.switchTo(activity.syncId);
    await tester.pump(const Duration(milliseconds: 50));
    expect(alerts.calls, ['arm ${planned.syncId}', 'cancel']);

    container.dispose();
    await tester.pump(const Duration(milliseconds: 50));
  });
}
