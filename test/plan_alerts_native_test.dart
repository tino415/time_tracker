// The Dart half of the `time_tracker/plan_alarm` channel; PlanAlarmCallHandlerTest
// is the other half.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_tracker/data/plan_alerts.dart';
import 'package:time_tracker/domain/plan.dart';

const _channel = MethodChannel('time_tracker/plan_alarm');

final _alert = PlanAlert(
  changeId: 'c1',
  startedAt: DateTime.fromMillisecondsSinceEpoch(1770000000000),
  endsAt: DateTime.fromMillisecondsSinceEpoch(1770001500000),
  title: 'Payout todos · planned time is up',
  body: 'Planned until 14:25. Still tracking.',
);

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final alerts = ChannelPlanAlerts();

  void answer(Object? Function(MethodCall call) handler) {
    messenger.setMockMethodCallHandler(_channel, (call) async => handler(call));
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  }

  test('arm sends the whole alert, times in epoch millis', () async {
    final calls = <MethodCall>[];
    answer((call) {
      calls.add(call);
      return null;
    });

    await alerts.arm(_alert);

    expect(calls.single.method, 'arm');
    expect(calls.single.arguments, {
      'changeId': 'c1',
      'startedAt': 1770000000000,
      'endsAt': 1770001500000,
      'title': 'Payout todos · planned time is up',
      'body': 'Planned until 14:25. Still tracking.',
    });
  });

  test('reads each answer about access', () async {
    for (final access in PlanAlertAccess.values) {
      answer((_) => access.name);
      expect(await alerts.access(), access);
      expect(await alerts.requestAccess(), access);
    }
  });

  test('a host with no alarm is one that cannot alert', () async {
    expect(await alerts.access(), PlanAlertAccess.refused);
    await alerts.arm(_alert);
    await alerts.cancel();
  });

  test('a failing platform is one that cannot alert', () async {
    answer((_) => throw PlatformException(code: 'boom'));
    expect(await alerts.access(), PlanAlertAccess.refused);
    await alerts.arm(_alert);
  });
}
