import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../../data/plan_controller.dart';
import '../../data/providers.dart';
import '../../domain/plan_day.dart';
import '../now_page.dart';
import 'plan_add_bar.dart';

/// One chip for every routine that has steps. Each adds its routine to the day
/// the plan shows, or to today when [toToday].
List<Widget> routineChips(WidgetRef ref, {bool toToday = false}) => [
  for (final routine in ref.watch(routinesStreamProvider).valueOrNull ?? const <Routine>[])
    if (routine.steps.isNotEmpty)
      PlanChip(
        '+ ${routine.name}',
        onTap: () {
          final now = DateTime.now();
          final day = toToday ? planDayOf(now) : shownPlanDay(ref, now);
          ref.read(planControllerProvider).addRoutine(day, routine);
        },
      ),
];
