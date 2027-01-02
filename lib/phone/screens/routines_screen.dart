import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../../data/plan_book.dart';
import '../../data/plan_controller.dart';
import '../../data/providers.dart';
import '../../data/repositories.dart';
import '../../domain/plan_day.dart';
import '../../domain/routine_step.dart';
import '../../format.dart';
import '../now_page.dart';
import '../widgets/neo.dart';
import '../widgets/plan_add_bar.dart';
import '../widgets/plan_line_box.dart';
import '../widgets/switch_undo.dart';
import 'now_screen.dart' show DottedField;
import 'plan_screen.dart';

const _pagePadding = EdgeInsets.fromLTRB(16, 14, 16, 16);

/// The saved routines, or the one that is open, in the place of the plan.
class RoutinesScreen extends ConsumerWidget {
  const RoutinesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final routines = ref.watch(routinesStreamProvider).valueOrNull ?? const <Routine>[];
    final openId = ref.watch(openRoutineProvider);
    final open = routines.where((routine) => routine.syncId == openId).firstOrNull;
    return open == null
        ? _RoutineList(routines: routines)
        : _RoutineEditor(key: ValueKey(open.syncId), routine: open);
  }
}

class _RoutineList extends ConsumerWidget {
  const _RoutineList({required this.routines});

  final List<Routine> routines;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final book = ref.watch(planBookProvider);
    return Column(
      children: [
        PageHeader(title: 'ROUTINES', onBack: () => leaveNowPage(ref)),
        Expanded(
          child: ListView(
            key: const PageStorageKey('routines'),
            padding: _pagePadding,
            children: [
              for (final routine in routines) _row(context, ref, routine),
              const SizedBox(height: 8),
              if (book != null)
                SecondTicker(
                  period: const Duration(minutes: 1),
                  builder: (context, now) => _saveToday(ref, book.todayAt(now)),
                ),
              NeoButton(
                label: 'new routine',
                shadowOffset: 3,
                onTap: () =>
                    _open(ref, ref.read(planRepositoryProvider).createRoutine(name: 'New routine')),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _saveToday(WidgetRef ref, PlannedDay today) {
    if (today.lines.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: NeoButton(
        label: 'save today as a routine',
        shadowOffset: 3,
        onTap: () => _save(ref, today),
      ),
    );
  }

  Widget _row(BuildContext context, WidgetRef ref, Routine routine) {
    final t = neo(context);
    final total = minutesText(totalMinutesOf(routine.steps.map((step) => step.minutes)));
    final count = routine.steps.length;
    return Container(
      key: ValueKey('routine-${routine.syncId}'),
      margin: const EdgeInsets.only(bottom: 9),
      decoration: BoxDecoration(
        color: t.surface,
        border: Border.all(color: t.line, width: 2),
      ),
      child: Row(
        children: [
          Expanded(
            child: NeoTapArea(
              onTap: () => ref.read(openRoutineProvider.notifier).state = routine.syncId,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      routine.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: mono(context, size: 14, weight: FontWeight.w800),
                    ),
                    Text(
                      [
                        '$count ${count == 1 ? 'step' : 'steps'}',
                        if (total.isNotEmpty) total,
                      ].join(' · '),
                      style: mono(context, size: 12, weight: FontWeight.w700),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (count > 0)
            Padding(
              padding: const EdgeInsets.all(6),
              child: PlanGreenButton(
                label: ref.watch(planShowsTomorrowProvider) ? '+ TOMORROW' : '+ TODAY',
                onTap: () => _add(context, ref, routine),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _add(BuildContext context, WidgetRef ref, Routine routine) async {
    final plan = ref.read(planControllerProvider);
    final dayName = ref.read(planShowsTomorrowProvider) ? 'tomorrow' : 'today';
    final lines = await plan.addRoutine(shownPlanDay(ref, DateTime.now()), routine);
    if (lines.isEmpty || !context.mounted) return;
    offerUndo(context, '${routine.name} · added to $dayName', () => plan.drop(lines));
  }

  void _save(WidgetRef ref, PlannedDay day) {
    final name = 'My ${formatWeekday(dateOfPlanDay(day.day))}';
    _open(ref, ref.read(planControllerProvider).saveAsRoutine(day, name: name));
  }

  Future<void> _open(WidgetRef ref, Future<Routine> created) async {
    final open = ref.read(openRoutineProvider.notifier);
    open.state = (await created).syncId;
  }
}

class _RoutineEditor extends ConsumerStatefulWidget {
  const _RoutineEditor({super.key, required this.routine});

  final Routine routine;

  @override
  ConsumerState<_RoutineEditor> createState() => _RoutineEditorState();
}

class _RoutineEditorState extends ConsumerState<_RoutineEditor> {
  late final _name = TextEditingController(text: widget.routine.name);

  Routine get _routine => widget.routine;
  PlanRepository get _plan => ref.read(planRepositoryProvider);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _delete() {
    final plan = _plan;
    unawaited(plan.dropRoutine(_routine.syncId));
    ref.read(openRoutineProvider.notifier).state = null;
    offerUndo(context, 'deleted · ${_routine.name}', () => plan.restoreRoutine(_routine.syncId));
  }

  Future<void> _addStep(RoutineStep step) =>
      _plan.changeRoutineSteps(_routine.syncId, (steps) => [...steps, step]);

  Future<void> _dropStep(RoutineStep step) =>
      _plan.changeRoutineSteps(_routine.syncId, (steps) => [...steps]..remove(step));

  @override
  Widget build(BuildContext context) {
    final activities = ref.watch(activitiesByIdProvider);
    final steps = [
      for (final step in _routine.steps)
        if (activities[step.activityId] case final activity?) (step, activity),
    ];
    return Column(
      children: [
        PageHeader.custom(
          onBack: () => leaveNowPage(ref),
          title: Semantics(
            label: 'Name of the routine',
            child: DottedField(
              key: const ValueKey('routine-name'),
              controller: _name,
              hint: 'Routine',
              onChanged: (name) => _plan.renameRoutine(_routine.syncId, name),
            ),
          ),
          trailing: Padding(
            padding: const EdgeInsets.only(left: 12),
            child: NeoLink('DELETE', onTap: _delete),
          ),
        ),
        Expanded(
          child: AboveAddBar(
            bar: PlanAddBar(onAdd: _addStep),
            child: ListView(
              padding: _pagePadding,
              children: [
                for (final (index, (step, activity)) in steps.indexed)
                  _stepRow(context, index + 1, step, activity),
                Text(
                  'A day it was already added to stays as it is.',
                  style: mono(
                    context,
                    size: 12,
                    weight: FontWeight.w700,
                    color: neo(context).muted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _stepRow(BuildContext context, int number, RoutineStep step, Activity activity) =>
      PlanLineBox(
        time: step.startsAt == null ? '$number' : formatMinuteOfDay(step.startsAt!),
        color: parseHexColor(activity.color),
        title: activity.name,
        detail: step.note == null ? '' : '✎ ${step.note}',
        trailing: minutesText(step.minutes ?? 0),
        control: IconButton(
          tooltip: 'Drop the step',
          onPressed: () => _dropStep(step),
          icon: Text('✕', style: mono(context, size: 15, weight: FontWeight.w800)),
        ),
      );
}
