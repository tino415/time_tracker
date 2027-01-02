import 'package:flutter/material.dart';

import '../../format.dart';
import 'neo.dart';

enum PlanLineLook { waiting, running, paused, done }

/// One row of the plan or of a routine: a time, a colour, a name and what it
/// takes, with room for one control at its end.
class PlanLineBox extends StatelessWidget {
  const PlanLineBox({
    super.key,
    required this.time,
    required this.color,
    required this.title,
    this.detail = '',
    this.trailing = '',
    this.look = PlanLineLook.waiting,
    this.onTap,
    this.control,
  });

  final String time;
  final Color color;
  final String title;
  final String detail;
  final String trailing;
  final PlanLineLook look;
  final VoidCallback? onTap;
  final Widget? control;

  @override
  Widget build(BuildContext context) {
    final row = _row(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: switch (look) {
        PlanLineLook.waiting => _framed(context, row),
        PlanLineLook.done => Opacity(opacity: .62, child: _framed(context, row)),
        PlanLineLook.running => DecoratedBox(
          decoration: neo(context).card(shadowOffset: 4),
          child: Padding(padding: const EdgeInsets.all(3), child: row),
        ),
        PlanLineLook.paused => NeoDashedBox(fill: neo(context).surface, child: row),
      },
    );
  }

  Widget _framed(BuildContext context, Widget row) {
    final t = neo(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.surface,
        border: Border.all(color: t.line, width: 2),
      ),
      child: Padding(padding: const EdgeInsets.all(2), child: row),
    );
  }

  Widget _row(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 48),
    child: IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: _tappable(context)),
          control ?? const SizedBox(width: 10),
        ],
      ),
    ),
  );

  Widget _tappable(BuildContext context) {
    final content = Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(width: 9),
        SizedBox(
          width: 42,
          child: Align(
            alignment: Alignment.centerLeft,
            child: _text(context, time, size: 12, weight: FontWeight.w800),
          ),
        ),
        Container(width: 6, margin: const EdgeInsets.symmetric(vertical: 7), color: color),
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _text(context, title, size: 13, weight: FontWeight.w800),
              if (detail.isNotEmpty) _text(context, detail, size: 12),
            ],
          ),
        ),
        const SizedBox(width: 4),
        Center(child: _text(context, trailing, size: 12, weight: FontWeight.w800)),
      ],
    );
    if (onTap == null) return content;
    return NeoTapArea(onTap: onTap!, child: content);
  }

  Widget _text(
    BuildContext context,
    String text, {
    required double size,
    FontWeight weight = FontWeight.w700,
  }) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: mono(context, size: size, weight: weight),
  );
}

class PlanGreenButton extends StatelessWidget {
  const PlanGreenButton({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = neo(context);
    return NeoPressable(
      onTap: onTap,
      fill: t.brand,
      shadowOffset: 0,
      borderWidth: 2,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Text(
          label,
          style: mono(context, size: 12, weight: FontWeight.w800, color: t.brandInk),
        ),
      ),
    );
  }
}

int totalMinutesOf(Iterable<int?> minutes) => minutes.fold(0, (sum, each) => sum + (each ?? 0));

/// `25m`, or nothing for a line or a list that takes no minutes.
String minutesText(int minutes) =>
    minutes == 0 ? '' : formatPlannedSpan(Duration(minutes: minutes));
