import '../domain/plan.dart';

export 'plan_alerts_native.dart' if (dart.library.js_interop) 'plan_alerts_web.dart';

enum PlanAlertAccess {
  granted,

  /// Not granted, and never asked for on this device.
  unasked,

  refused,
}

/// This device's way of alerting once when a planned block runs out. At most one
/// alert is armed: arming another replaces it.
abstract class PlanAlerts {
  Future<PlanAlertAccess> access();

  /// Ask for whatever [access] is missing. Call it before the first await of a
  /// tap: a browser only prompts while the tap is being handled.
  Future<PlanAlertAccess> requestAccess();

  Future<void> arm(PlanAlert alert);

  Future<void> cancel();
}
