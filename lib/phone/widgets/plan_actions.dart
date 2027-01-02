import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../../data/plan_alert_service.dart';
import '../../data/plan_book.dart';
import '../../data/plan_controller.dart';
import '../../data/tracker_controller.dart';
import 'switch_undo.dart';

Future<void> startPlanLine(WidgetRef ref, PlanLine line) {
  _askForAlertOf(ref, line);
  return ref.read(trackerControllerProvider).startLine(line);
}

Future<void> swapWithPlanLine(WidgetRef ref, PlanLine line) {
  _askForAlertOf(ref, line);
  return ref.read(trackerControllerProvider).swapWithLine(line);
}

/// Before anything is awaited: a browser only prompts while the tap is still
/// being handled.
void _askForAlertOf(WidgetRef ref, PlanLine line) {
  if (line.minutes == null) return;
  ref.read(planAlertAccessProvider.notifier).requestIfNeverAsked();
}

void dropPlanLines(BuildContext context, WidgetRef ref, List<PlanLine> lines) {
  final plan = ref.read(planControllerProvider);
  final name = ref.read(planBookProvider)?.activitiesById[lines.first.activityId]?.name;
  unawaited(plan.drop(lines));
  offerUndo(
    context,
    lines.length == 1 ? 'dropped · $name' : 'dropped · ${lines.length} lines',
    () => plan.restore(lines),
  );
}
