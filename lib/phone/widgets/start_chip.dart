import 'package:flutter/material.dart';

import 'neo.dart';

/// The inverted ▶ a row offers to start what it shows, now.
///
/// Its own gesture detector inside the row's, so a tap here starts instead of
/// doing whatever the rest of the row does. `Semantics(button:)` gives it a
/// label a browser test, and a screen reader, can find, since the glyph carries
/// no text of its own.
class StartChip extends StatefulWidget {
  const StartChip({super.key, required this.label, required this.onTap});

  final String label;
  final Future<void> Function() onTap;

  static const width = 28.0;

  /// The chip's footprint with nothing in it, for a row that offers no start,
  /// so whatever sits beside the chip lines up across rows.
  static Widget slot() => const SizedBox(width: width);

  @override
  State<StartChip> createState() => _StartChipState();
}

Color runningRowFill(BuildContext context) {
  final t = neo(context);
  return Color.alphaBlend(t.brand.withValues(alpha: .12), t.surface);
}

/// A second tap before the first start is written would open a second block
/// for the same activity, so taps are ignored until it is.
class _StartChipState extends State<StartChip> {
  var _starting = false;

  Future<void> _start() async {
    if (_starting) return;
    _starting = true;
    try {
      await widget.onTap();
    } finally {
      _starting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = neo(context);
    return Semantics(
      button: true,
      label: widget.label,
      // Its own node, not an annotation folded into the row's. Without this the
      // label is absorbed by the surrounding pressable and there is nothing a
      // screen reader, or a browser test, can point at.
      container: true,
      child: GestureDetector(
        onTap: _start,
        behavior: HitTestBehavior.opaque,
        child: Container(
          width: StartChip.width,
          alignment: Alignment.center,
          color: t.line,
          padding: const EdgeInsets.symmetric(vertical: 4),
          // The glyph is decoration once the node above is labelled. Left in, it
          // joins that label and the node reads "<label> ▶".
          child: ExcludeSemantics(
            child: Text(
              '▶',
              style: mono(context, size: 12, weight: FontWeight.w800, color: t.surface),
            ),
          ),
        ),
      ),
    );
  }
}
