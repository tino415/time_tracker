import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/block.dart';
import '../domain/plan.dart';
import 'plan_alerts.dart';
import 'plan_book.dart';
import 'providers.dart';

/// Keeps this device's one alert equal to what the running block is due.
class PlanAlertService {
  PlanAlertService(this._alerts);

  final PlanAlerts _alerts;

  PlanAlert? _armed;

  /// False until the first block is followed: the platform may still hold an
  /// alert this app armed before it was last closed.
  bool _knowsWhatIsArmed = false;

  void follow(Block? current, {String? next}) {
    final due = planAlertFor(current, clock.now(), next: next);
    if (_knowsWhatIsArmed && due == _armed) return;
    // The end has come but the platform may be late with the alert, and
    // cancelling now would drop it.
    if (due == null && (_armed?.isFor(current) ?? false)) return;

    _knowsWhatIsArmed = true;
    _armed = due;
    unawaited(due == null ? _alerts.cancel() : _alerts.arm(due));
  }

  /// Arm again what is still due: access granted in the system settings only
  /// applies to an alarm set after it.
  void onResumed() {
    final armed = _armed;
    if (armed != null && armed.endsAt.isAfter(clock.now())) unawaited(_alerts.arm(armed));
  }
}

final planAlertsProvider = Provider<PlanAlerts>((ref) => createPlanAlerts());

final planAlertServiceProvider = Provider<PlanAlertService>((ref) {
  final service = PlanAlertService(ref.watch(planAlertsProvider));
  void follow() {
    final book = ref.read(planBookProvider);
    if (book == null) return;
    final current = ref.read(currentBlockProvider);
    service.follow(current, next: book.nextForAlertOf(current));
  }

  ref.listen(planBookProvider, (_, _) => follow());
  ref.listen(currentBlockProvider, (_, _) => follow(), fireImmediately: true);
  return service;
});

/// Whether this device may alert, or null until it has answered.
final planAlertAccessProvider = NotifierProvider<PlanAlertAccessNotifier, PlanAlertAccess?>(
  PlanAlertAccessNotifier.new,
);

class PlanAlertAccessNotifier extends Notifier<PlanAlertAccess?> {
  @override
  PlanAlertAccess? build() {
    unawaited(refresh());
    return null;
  }

  Future<void> refresh() => _take(ref.read(planAlertsProvider).access());

  /// Call it before the first await of a tap, as [PlanAlerts.requestAccess] says.
  Future<void> request() => _take(ref.read(planAlertsProvider).requestAccess());

  void requestIfNeverAsked() {
    if (state == PlanAlertAccess.unasked) unawaited(request());
  }

  Future<void> _take(Future<PlanAlertAccess> answer) async => state = await answer;
}
