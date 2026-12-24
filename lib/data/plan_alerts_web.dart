import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

import '../domain/plan.dart';
import 'plan_alerts.dart';

PlanAlerts createPlanAlerts() => BrowserPlanAlerts();

/// Alerts while this window or tab is open. A browser throttles the timers of a
/// hidden page, so the time is checked again when the page is shown.
class BrowserPlanAlerts implements PlanAlerts {
  BrowserPlanAlerts() {
    web.document.addEventListener('visibilitychange', ((web.Event _) => _showWhenDue()).toJS);
  }

  PlanAlert? _armed;
  Timer? _timer;
  web.Notification? _shown;

  @override
  Future<PlanAlertAccess> access() async =>
      _accessFrom(_supported ? web.Notification.permission : 'denied');

  @override
  Future<PlanAlertAccess> requestAccess() async {
    if (!_supported) return PlanAlertAccess.refused;
    final answer = await web.Notification.requestPermission().toDart;
    return _accessFrom(answer.toDart);
  }

  @override
  Future<void> arm(PlanAlert alert) async {
    _dismissShown();
    _armed = alert;
    _showWhenDue();
  }

  @override
  Future<void> cancel() async {
    _armed = null;
    _timer?.cancel();
    _dismissShown();
  }

  void _dismissShown() {
    _shown?.close();
    _shown = null;
  }

  void _showWhenDue() {
    _timer?.cancel();
    final alert = _armed;
    if (alert == null) return;
    final left = alert.endsAt.difference(clock.now());
    if (left > Duration.zero) {
      _timer = Timer(left, _showWhenDue);
      return;
    }
    _armed = null;
    _show(alert);
  }

  void _show(PlanAlert alert) {
    if (!_supported || web.Notification.permission != 'granted') return;
    try {
      // The tag makes two open tabs replace each other's notification.
      final notification = web.Notification(
        alert.title,
        web.NotificationOptions(body: alert.body, tag: alert.changeId),
      );
      _shown = notification;
      notification.onclick = ((web.Event _) {
        web.window.focus();
        notification.close();
      }).toJS;
    } catch (e) {
      debugPrint('showing the plan notification failed: $e');
    }
  }

  /// Android browsers have the class but throw when it is constructed.
  bool get _supported =>
      web.window.has('Notification') && defaultTargetPlatform != TargetPlatform.android;

  PlanAlertAccess _accessFrom(String permission) => switch (permission) {
    'granted' => PlanAlertAccess.granted,
    'default' => PlanAlertAccess.unasked,
    _ => PlanAlertAccess.refused,
  };
}
