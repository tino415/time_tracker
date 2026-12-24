import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/plan_alert_service.dart';
import '../../data/plan_alerts.dart';
import '../../data/tracker_controller.dart';
import '../../domain/block.dart';
import '../../domain/plan.dart';
import '../../format.dart';
import '../screens/now_screen.dart' show DottedField;
import 'neo.dart';

const _presetsOnCard = [25, 50];
const _presetsInSheet = [15, 25, 45, 60, 90];

/// Plan how long the running [block] should take — "until 14:45", then a nudge.
Future<void> editBlockPlan(BuildContext context, WidgetRef ref, Block block) async {
  await showNeoSheet<void>(context, (_) => _PlanSheet(block: block));
}

/// Asks for the alert permission first: a browser only prompts while the tap is
/// still being handled, so nothing may be awaited before it.
Future<void> _planUntil(WidgetRef ref, Block block, DateTime until) {
  ref.read(planAlertAccessProvider.notifier).requestIfNeverAsked();
  return ref.read(trackerControllerProvider).planBlockUntil(block.change.syncId, until);
}

DateTime _minutesFromNow(int minutes) => clock.now().add(Duration(minutes: minutes));

/// The Now card's line about the running block's plan: a way to set one, or what
/// is left of it.
class PlanRow extends ConsumerWidget {
  const PlanRow({
    super.key,
    required this.block,
    required this.now,
    required this.fill,
    required this.onFill,
  });

  final Block block;
  final DateTime now;
  final Color fill;
  final Color onFill;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Watched with no plan too, so the answer is known by the tap that sets one.
    final access = ref.watch(planAlertAccessProvider);
    final plannedEnd = block.change.plannedEnd;
    if (plannedEnd == null) return _presets(context, ref);

    final noAccess = access != null && access != PlanAlertAccess.granted;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _status(context, ref, isOver: isPlanOver(plannedEnd, now)),
        if (noAccess) ...[const SizedBox(height: 4), _noAlert(context, ref)],
      ],
    );
  }

  Widget _presets(BuildContext context, WidgetRef ref) => Wrap(
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 8,
    runSpacing: 8,
    children: [
      Text(
        'PLAN',
        style: mono(context, size: 10, weight: FontWeight.w800, spacing: .8, color: onFill),
      ),
      for (final minutes in _presetsOnCard)
        _chip(context, '${minutes}m', () => _planUntil(ref, block, _minutesFromNow(minutes))),
      _chip(context, '⋯', () => editBlockPlan(context, ref, block)),
    ],
  );

  Widget _chip(BuildContext context, String label, VoidCallback onTap) => NeoPressable(
    onTap: onTap,
    fill: onFill,
    borderWidth: 2,
    shadowOffset: 3,
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    child: Text(
      label,
      style: mono(context, size: 12, weight: FontWeight.w800, color: fill),
    ),
  );

  Widget _status(BuildContext context, WidgetRef ref, {required bool isOver}) {
    final t = neo(context);
    final line = _LinkedLine(
      text: planRowText(block, now),
      link: 'change',
      color: isOver ? t.bg : onFill,
      onTap: () => editBlockPlan(context, ref, block),
    );
    if (!isOver) return line;
    return Container(
      color: t.line,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: line,
    );
  }

  Widget _noAlert(BuildContext context, WidgetRef ref) => _LinkedLine(
    text: noAlertText,
    link: 'allow',
    color: onFill,
    onTap: () => ref.read(planAlertAccessProvider.notifier).request(),
  );
}

/// A line of text and the underlined word that acts on it; all of it is the tap
/// target.
class _LinkedLine extends StatelessWidget {
  const _LinkedLine({
    required this.text,
    required this.link,
    required this.color,
    required this.onTap,
  });

  final String text;
  final String link;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    behavior: HitTestBehavior.opaque,
    child: Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      children: [
        Text(
          text,
          style: mono(context, size: 12, weight: FontWeight.w700, color: color),
        ),
        Text(
          link,
          style: mono(
            context,
            size: 10,
            weight: FontWeight.w800,
            spacing: .8,
            color: color,
          ).copyWith(decoration: TextDecoration.underline, decorationColor: color),
        ),
      ],
    ),
  );
}

class _PlanSheet extends ConsumerStatefulWidget {
  const _PlanSheet({required this.block});
  final Block block;

  @override
  ConsumerState<_PlanSheet> createState() => _PlanSheetState();
}

class _PlanSheetState extends ConsumerState<_PlanSheet> {
  final _typed = TextEditingController();

  int? _presetMinutes;
  late DateTime _picked;

  @override
  void initState() {
    super.initState();
    final planned = widget.block.change.plannedEnd;
    if (planned != null && !isPlanOver(planned, clock.now())) {
      _picked = planned;
    } else {
      _pick(_presetsOnCard.first);
    }
  }

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  void _pick(int minutes) {
    _presetMinutes = minutes;
    _picked = _minutesFromNow(minutes);
    _typed.clear();
  }

  bool get _isTyped => _typed.text.trim().isNotEmpty;

  /// Null while what is typed names no time later today, and once the picked end
  /// has come with the sheet still open.
  DateTime? _untilAt(DateTime now) {
    if (_isTyped) return parsePlanInput(_typed.text, now: now);
    return isPlanOver(_picked, now) ? null : _picked;
  }

  void _save() {
    final until = _untilAt(clock.now());
    if (until == null) return;
    _planUntil(ref, widget.block, until);
    Navigator.pop(context);
  }

  void _dropPlan() {
    if (widget.block.change.plannedEnd != null) {
      ref.read(trackerControllerProvider).planBlockUntil(widget.block.change.syncId, null);
    }
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final t = neo(context);
    return Padding(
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
              _title(context),
              const SizedBox(height: 14),
              SecondTicker(builder: (context, now) => _preview(context, _untilAt(now), now)),
              const SizedBox(height: 12),
              _presets(context),
              const SizedBox(height: 6),
              Text(
                'minutes from now',
                textAlign: TextAlign.center,
                style: mono(context, size: 10, weight: FontWeight.w700, color: t.muted, spacing: 1),
              ),
              const SizedBox(height: 12),
              DottedField(
                controller: _typed,
                hint: 'or type minutes or a time, e.g. 40 or 15:30',
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _save(),
              ),
              const SizedBox(height: 14),
              _buttons(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _title(BuildContext context) => Row(
    children: [
      NeoChip('Plan until'),
      const SizedBox(width: 12),
      Expanded(
        child: Text(
          widget.block.activities.map((a) => a.name).join('  +  '),
          textAlign: TextAlign.right,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: mono(context, size: 11, weight: FontWeight.w700, color: neo(context).muted),
        ),
      ),
    ],
  );

  Widget _preview(BuildContext context, DateTime? until, DateTime now) => Row(
    crossAxisAlignment: CrossAxisAlignment.baseline,
    textBaseline: TextBaseline.alphabetic,
    children: [
      Text(
        until == null ? '--:--' : formatTimeOfDay(until),
        style: mono(context, size: 38, weight: FontWeight.w800, height: 1),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: Text(
          until == null ? 'minutes, or a time later today' : '→ ${timeUntil(until, now)} from now',
          style: mono(context, size: 13, weight: FontWeight.w700, color: neo(context).muted),
        ),
      ),
    ],
  );

  Widget _presets(BuildContext context) {
    final t = neo(context);
    final selected = _isTyped ? null : _presetMinutes;
    return Row(
      children: [
        for (final minutes in _presetsInSheet)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: NeoPressable(
                shadowOffset: 3,
                padding: const EdgeInsets.symmetric(vertical: 12),
                fill: minutes == selected ? t.brand : null,
                onTap: () => setState(() => _pick(minutes)),
                child: Center(
                  child: Text(
                    '$minutes',
                    style: mono(
                      context,
                      size: 13,
                      weight: FontWeight.w800,
                      color: minutes == selected ? t.brandInk : null,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buttons(BuildContext context) => Row(
    children: [
      Expanded(
        child: NeoButton(label: 'no plan', shadowOffset: 3, onTap: _dropPlan),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: NeoButton(label: 'cancel', shadowOffset: 3, onTap: () => Navigator.pop(context)),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: NeoButton(label: 'save', primary: true, shadowOffset: 3, onTap: _save),
      ),
    ],
  );
}
