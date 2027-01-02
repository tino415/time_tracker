import 'package:clock/clock.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../../data/plan_book.dart';
import '../../data/plan_controller.dart';
import '../../domain/plan_day.dart';
import '../../format.dart';
import '../screens/now_screen.dart' show DottedField;
import 'neo.dart';
import 'plan_actions.dart';

const _presetMinutes = [15, 25, 45, 60, 90];

/// Everything one waiting [line] can change, and the three ways out of the list.
Future<void> showPlanLineSheet(BuildContext context, WidgetRef ref, PlanLine line) async {
  final isDropped = await showNeoSheet<bool>(context, (_) => _LineSheet(line: line));
  if (isDropped == true && context.mounted) dropPlanLines(context, ref, [line]);
}

class _LineSheet extends ConsumerStatefulWidget {
  const _LineSheet({required this.line});

  final PlanLine line;

  @override
  ConsumerState<_LineSheet> createState() => _LineSheetState();
}

class _LineSheetState extends ConsumerState<_LineSheet> {
  late PlanLine _line = widget.line;
  late final _time = TextEditingController(text: _timeText(widget.line));
  late final _note = TextEditingController(text: widget.line.note ?? '');

  static String _timeText(PlanLine line) {
    final fixed = fixedTimeOf(line);
    return fixed == null ? '' : formatTimeOfDay(fixed);
  }

  @override
  void dispose() {
    _time.dispose();
    _note.dispose();
    super.dispose();
  }

  PlanController get _plan => ref.read(planControllerProvider);

  bool get _isTimeReadable => _time.text.trim().isEmpty || _typedTime != null;

  DateTime? get _typedTime => parseTimeOfDay(_time.text, onDay: DateTime(2000));

  Future<void> _setMinutes(int? minutes) async {
    setState(() => _line = _line.copyWith(minutes: Value(minutes)));
    await _plan.setMinutes(_line, minutes);
  }

  Future<void> _saveTyped() async {
    final plan = _plan;
    final before = _line;
    final note = _note.text.trim();
    final time = _typedTime;
    _line = before.copyWith(
      note: Value(note.isEmpty ? null : note),
      startsAt: _isTimeReadable
          ? Value(time == null ? null : minuteOfDayOf(time))
          : const Value.absent(),
    );
    if (_line.note != before.note) await plan.setNote(_line, _line.note);
    if (_line.startsAt != before.startsAt) await plan.setFixedTime(_line, _line.startsAt);
  }

  Future<void> _start() async {
    final saved = _saveTyped();
    final started = startPlanLine(ref, _line);
    Navigator.pop(context);
    await Future.wait([saved, started]);
  }

  Future<void> _moveTo(String day) async {
    final plan = _plan;
    final saved = _saveTyped();
    final line = _line;
    Navigator.pop(context);
    await saved;
    await plan.moveToDay([line], day, leaveRoutine: true);
  }

  @override
  Widget build(BuildContext context) {
    final t = neo(context);
    final today = planDayOf(clock.now());
    final isToday = _line.day == today;
    return PopScope(
      onPopInvokedWithResult: (didPop, isDropped) {
        if (didPop && isDropped != true) _saveTyped();
      },
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: Container(
          margin: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: t.bg,
            border: Border.all(color: t.line, width: 3),
          ),
          padding: const EdgeInsets.all(14),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ..._title(context),
                _label(context, 'MINUTES'),
                _minutes(context),
                _label(context, _isTimeReadable ? 'FIXED TIME' : 'FIXED TIME · not a time'),
                DottedField(
                  controller: _time,
                  hint: 'none, e.g. 12:30',
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _saveTyped(),
                ),
                _label(context, 'NOTE'),
                DottedField(
                  controller: _note,
                  hint: 'goes on the block when it starts',
                  onSubmitted: (_) => _saveTyped(),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: NeoButton(
                        label: 'drop',
                        shadowOffset: 3,
                        onTap: () => Navigator.pop(context, true),
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: NeoButton(
                        label: isToday ? 'tomorrow' : 'today',
                        shadowOffset: 3,
                        onTap: () => _moveTo(isToday ? planDayAfter(today) : today),
                      ),
                    ),
                    if (isToday) ...[
                      const SizedBox(width: 9),
                      Expanded(
                        child: NeoButton(
                          label: '▶ start',
                          primary: true,
                          shadowOffset: 3,
                          onTap: _start,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _title(BuildContext context) {
    final book = ref.watch(planBookProvider);
    final name = book?.activitiesById[_line.activityId]?.name ?? '';
    final step = book == null
        ? null
        : routineStepText(_line, book.dayAt(_line.day, clock.now()).lines);
    return [
      Row(
        children: [
          Expanded(
            child: Text(
              name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: mono(context, size: 18, weight: FontWeight.w800),
            ),
          ),
          IconButton(
            tooltip: 'Close',
            onPressed: () => Navigator.pop(context),
            icon: Text('✕', style: mono(context, size: 15, weight: FontWeight.w800)),
          ),
        ],
      ),
      if (step != null) Text(step, style: mono(context, size: 12, weight: FontWeight.w700)),
    ];
  }

  Widget _label(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(top: 12, bottom: 6),
    child: Text(text, style: mono(context, size: 11, weight: FontWeight.w800, spacing: .8)),
  );

  Widget _minutes(BuildContext context) {
    final minutes = _line.minutes;
    return Wrap(
      spacing: 7,
      runSpacing: 7,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final preset in _presetMinutes) _preset(context, '$preset', preset),
        _preset(context, 'none', null),
        if (minutes != null && !_presetMinutes.contains(minutes))
          Text('now ${minutes}m', style: mono(context, size: 12, weight: FontWeight.w700)),
      ],
    );
  }

  Widget _preset(BuildContext context, String label, int? minutes) {
    final t = neo(context);
    final isSet = _line.minutes == minutes;
    return NeoPressable(
      onTap: () => _setMinutes(minutes),
      fill: isSet ? t.line : t.surface,
      shadowOffset: 0,
      borderWidth: 2,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Text(
        label,
        style: mono(context, size: 13, weight: FontWeight.w800, color: isSet ? t.surface : t.ink),
      ),
    );
  }
}
