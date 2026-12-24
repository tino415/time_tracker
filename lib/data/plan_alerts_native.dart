import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../domain/plan.dart';
import 'plan_alerts.dart';

PlanAlerts createPlanAlerts() => ChannelPlanAlerts();

/// The Android side is `PlanAlarmCallHandler.kt`. A host without it cannot alert,
/// which is what [PlanAlertAccess.refused] says.
class ChannelPlanAlerts implements PlanAlerts {
  static const _channel = MethodChannel('time_tracker/plan_alarm');

  @override
  Future<PlanAlertAccess> access() => _askAccess('access');

  @override
  Future<PlanAlertAccess> requestAccess() => _askAccess('requestAccess');

  @override
  Future<void> arm(PlanAlert alert) => _invoke<void>('arm', {
    'changeId': alert.changeId,
    'startedAt': alert.startedAt.millisecondsSinceEpoch,
    'endsAt': alert.endsAt.millisecondsSinceEpoch,
    'title': alert.title,
    'body': alert.body,
  });

  @override
  Future<void> cancel() => _invoke<void>('cancel');

  Future<PlanAlertAccess> _askAccess(String method) async =>
      PlanAlertAccess.values.asNameMap()[await _invoke<String>(method)] ?? PlanAlertAccess.refused;

  Future<T?> _invoke<T>(String method, [Map<String, Object?>? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      debugPrint('plan alarm $method failed: ${e.message}');
      return null;
    }
  }
}
