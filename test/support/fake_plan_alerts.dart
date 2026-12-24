import 'package:time_tracker/data/plan_alerts.dart';
import 'package:time_tracker/domain/plan.dart';

class FakePlanAlerts implements PlanAlerts {
  FakePlanAlerts({this.current = PlanAlertAccess.granted, this.answer = PlanAlertAccess.granted});

  PlanAlertAccess current;

  /// What the user picks when asked.
  PlanAlertAccess answer;

  int requests = 0;
  PlanAlert? armed;

  /// `arm 14:25`-style log of what the platform was told, in order.
  final calls = <String>[];

  @override
  Future<PlanAlertAccess> access() async => current;

  @override
  Future<PlanAlertAccess> requestAccess() async {
    requests++;
    return current = answer;
  }

  @override
  Future<void> arm(PlanAlert alert) async {
    armed = alert;
    calls.add('arm ${alert.changeId}');
  }

  @override
  Future<void> cancel() async {
    armed = null;
    calls.add('cancel');
  }
}
