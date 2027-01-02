import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../../data/providers.dart';
import '../../domain/plan_day.dart';
import '../../domain/routine_step.dart';
import '../../domain/unsorted.dart';
import '../../format.dart';
import '../screens/now_screen.dart' show DottedField, matchingActivities;
import 'activity_editor.dart';
import 'neo.dart';

const _offeredWhileTyping = 4;

/// [child] over an add [bar] that gives way when the window is short.
class AboveAddBar extends StatelessWidget {
  const AboveAddBar({super.key, required this.child, required this.bar});

  final Widget child;
  final PlanAddBar bar;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, pane) => Column(
      children: [
        Expanded(child: child),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: pane.maxHeight),
          child: SingleChildScrollView(reverse: true, child: bar),
        ),
      ],
    ),
  );
}

/// The field a line or a routine step is typed into: "walk 20" or
/// "lunch 12:30 40", with what it matches above it.
class PlanAddBar extends ConsumerStatefulWidget {
  const PlanAddBar({super.key, required this.onAdd, this.chips = const []});

  final Future<void> Function(RoutineStep step) onAdd;

  /// Offered while nothing is typed.
  final List<Widget> chips;

  @override
  ConsumerState<PlanAddBar> createState() => _PlanAddBarState();
}

class _PlanAddBarState extends ConsumerState<PlanAddBar> {
  final _typed = TextEditingController();
  final _field = FocusNode(debugLabel: 'add to the plan');

  @override
  void dispose() {
    _typed.dispose();
    _field.dispose();
    super.dispose();
  }

  List<Activity> get _plannable => [
    for (final activity in ref.read(activitiesStreamProvider).valueOrNull ?? const <Activity>[])
      if (!isUnsorted(activity)) activity,
  ];

  TypedLine? get _line => parsePlanLine(
    _typed.text,
    isName: (name) => _plannable.any((activity) => _isNamed(activity, name)),
  );

  List<Activity> _matches(TypedLine line) {
    final matches = matchingActivities(_plannable, line.name);
    final named = _plannable.where((activity) => _isNamed(activity, line.name));
    return {...named, ...matches}.take(_offeredWhileTyping).toList();
  }

  Future<void> _add(TypedLine line, Activity activity) async {
    _typed.clear();
    setState(() {});
    await widget.onAdd(
      RoutineStep(
        activityId: activity.syncId,
        minutes: line.minutes ?? usualMinutes(activity.syncId, ref.read(blocksProvider)),
        startsAt: line.startsAt,
      ),
    );
  }

  Future<void> _create(TypedLine line) async {
    final created = await showActivityEditor(context, ref, initialName: line.name);
    if (created != null && mounted) await _add(line, created);
  }

  Future<void> _submit() async {
    final line = _line;
    _field.requestFocus();
    if (line == null || _isCatchAll(line.name)) return;
    final match = _matches(line).firstOrNull;
    await (match == null ? _create(line) : _add(line, match));
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(activitiesStreamProvider);
    final t = neo(context);
    final chips = _typed.text.trim().isEmpty ? widget.chips : _offers(context);
    return Container(
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(top: BorderSide(color: t.line, width: 3)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 14, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (chips.isNotEmpty) ...[
            Wrap(spacing: 9, runSpacing: 9, children: chips),
            const SizedBox(height: 12),
          ],
          Row(
            children: [
              Expanded(
                child: DottedField(
                  controller: _typed,
                  focusNode: _field,
                  hint: 'lunch 12:30 40',
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _submit(),
                ),
              ),
              const SizedBox(width: 9),
              NeoButton(
                label: 'add',
                primary: true,
                compact: true,
                shadowOffset: 2,
                onTap: _submit,
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _offers(BuildContext context) {
    final line = _line;
    if (line == null || _isCatchAll(line.name)) return const [];
    return [
      for (final activity in _matches(line))
        PlanChip(
          '${activity.name} ${_minutesText(line, activity)}',
          onTap: () => _add(line, activity),
        ),
      if (!_plannable.any((activity) => _isNamed(activity, line.name)))
        PlanChip('+ new "${line.name}"', onTap: () => _create(line)),
    ];
  }

  String _minutesText(TypedLine line, Activity activity) => formatPlannedSpan(
    Duration(minutes: line.minutes ?? usualMinutes(activity.syncId, ref.read(blocksProvider))),
  );
}

bool _isNamed(Activity activity, String name) =>
    activity.name.toLowerCase() == name.trim().toLowerCase();

bool _isCatchAll(String name) => name.toLowerCase() == kUnsortedName.toLowerCase();

class PlanChip extends StatelessWidget {
  const PlanChip(this.label, {super.key, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => NeoPressable(
    onTap: onTap,
    borderWidth: 2,
    shadowOffset: 3,
    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
    child: Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: mono(context, size: 12, weight: FontWeight.w800),
    ),
  );
}
