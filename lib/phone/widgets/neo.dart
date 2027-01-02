import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';

import '../../theme/tokens.dart';

/// Read the neobrutalist tokens off the theme.
NeoTokens neo(BuildContext context) => Theme.of(context).extension<NeoTokens>()!;

TextStyle mono(
  BuildContext context, {
  double size = 14,
  FontWeight weight = FontWeight.w400,
  Color? color,
  double? spacing,
  double? height,
}) {
  final t = neo(context);
  return TextStyle(
    fontFamily: kMonoFont,
    fontSize: size,
    fontWeight: weight,
    color: color ?? t.ink,
    letterSpacing: spacing,
    height: height,
  );
}

/// Open a sheet in this app's own frame.
///
/// Every sheet was repeating the same three arguments. The fill and the corners
/// are Material's, and both are turned off because the sheet draws its own
/// bordered box; scroll-controlled is unconditional because several sheets are
/// taller than the 9/16 an unscrolled one is capped at, and the short ones size
/// to their content either way, so it costs them nothing.
///
/// Width is deliberately left alone: Material already bounds a modal sheet and
/// centres it, so a wide window gets a sheet rather than a strip without this
/// having an opinion. Somewhere to put one, if it ever needs one.
Future<T?> showNeoSheet<T>(BuildContext context, WidgetBuilder builder) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: builder,
  );
}

/// Inverse label chip — the otin.dev section-header device: a solid [line] box
/// with bold uppercase [surface] text. Green variant fills [brand].
class NeoChip extends StatelessWidget {
  const NeoChip(this.text, {super.key, this.brand = false});

  final String text;
  final bool brand;

  @override
  Widget build(BuildContext context) {
    final t = neo(context);
    return Container(
      color: brand ? t.brand : t.line,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Text(
        text.toUpperCase(),
        style: mono(
          context,
          size: 11,
          weight: FontWeight.w800,
          spacing: 1.2,
          color: brand ? t.brandInk : t.surface,
        ),
      ),
    );
  }
}

/// A section header row: an inverse chip on the left, optional trailing widget.
class NeoSectionHeader extends StatelessWidget {
  const NeoSectionHeader(this.label, {super.key, this.trailing, this.brand = false});

  final String label;
  final Widget? trailing;
  final bool brand;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        NeoChip(label, brand: brand),
        const Spacer(),
        ?trailing,
      ],
    );
  }
}

/// The [NeoPressable.fill] of a row whose activity is running now.
Color runningRowFill(BuildContext context) {
  final t = neo(context);
  return Color.alphaBlend(t.brand.withValues(alpha: .12), t.surface);
}

/// Hard-shadow pressable. On press it translates by the shadow offset and
/// collapses the shadow to zero (physical-button feel), ~120ms.
///
/// Every control in the app is one of these, so it is also where the app gets
/// keyboard reach: it takes focus, answers Enter and Space, and shows a mouse
/// cursor. A tap deliberately does *not* take focus — the activity editor
/// restores the caret after a tap by asking whether the name field still had it.
class NeoPressable extends StatefulWidget {
  const NeoPressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.fill,
    this.shadowOffset = 6,
    this.padding = const EdgeInsets.all(12),
    this.borderWidth = 3,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// Card fill; null uses [NeoTokens.surface].
  final Color? fill;
  final double shadowOffset;
  final EdgeInsets padding;
  final double borderWidth;

  @override
  State<NeoPressable> createState() => _NeoPressableState();
}

class _NeoPressableState extends State<NeoPressable> {
  bool _pressed = false;
  bool _focused = false;

  void _set(bool v) {
    if (widget.onTap == null && widget.onLongPress == null) return;
    if (_pressed != v) setState(() => _pressed = v);
  }

  /// Enter and Space arrive as an intent rather than a key event, so the button
  /// answers them the same way whichever of the two the platform sends.
  Map<Type, Action<Intent>> get _activate => {
    ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onTap?.call()),
    ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
      onInvoke: (_) => widget.onTap?.call(),
    ),
  };

  @override
  Widget build(BuildContext context) {
    final t = neo(context);
    final o = widget.shadowOffset;
    final enabled = widget.onTap != null || widget.onLongPress != null;

    return FocusableActionDetector(
      enabled: enabled,
      mouseCursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      actions: _activate,
      // Only when the focus came from a keyboard: a ring drawn after a tap is
      // noise on a touch screen, which is what the highlight mode is for.
      onShowFocusHighlight: (v) => setState(() => _focused = v),
      child: GestureDetector(
        onTapDown: enabled ? (_) => _set(true) : null,
        onTapUp: enabled ? (_) => _set(false) : null,
        onTapCancel: enabled ? () => _set(false) : null,
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 110),
          curve: Curves.easeOut,
          transform: Matrix4.translationValues(_pressed ? o : 0, _pressed ? o : 0, 0),
          decoration: BoxDecoration(
            color: widget.fill ?? t.surface,
            border: Border.all(color: t.line, width: widget.borderWidth),
            boxShadow: _pressed
                ? const []
                : _focused
                ? t.focusShadow(o)
                : t.hardShadow(o),
          ),
          padding: widget.padding,
          child: widget.child,
        ),
      ),
    );
  }
}

/// A labelled button. Primary = [brand] fill; otherwise [surface].
class NeoButton extends StatelessWidget {
  const NeoButton({
    super.key,
    required this.label,
    this.onTap,
    this.primary = false,
    this.icon,
    this.shadowOffset = 5,
    this.compact = false,
  });

  final String label;
  final VoidCallback? onTap;
  final bool primary;
  final String? icon;
  final double shadowOffset;

  /// Shrink-wrap the label instead of letting it flex. Required when the button
  /// is a *non-flex child of a Row* — there the incoming width is unbounded, and
  /// a flexing label would assert. Full-width uses (a stretched Column, an
  /// Expanded slot) want the default.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final t = neo(context);
    final fg = primary ? t.brandInk : t.ink;
    return NeoPressable(
      onTap: onTap,
      fill: primary ? t.brand : t.surface,
      shadowOffset: shadowOffset,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
        children: [
          if (icon != null) ...[
            Text(
              icon!,
              style: mono(context, weight: FontWeight.w800, color: fg),
            ),
            const SizedBox(width: 8),
          ],
          if (compact)
            Text(
              label.toUpperCase(),
              textAlign: TextAlign.center,
              style: mono(context, weight: FontWeight.w800, spacing: .6, color: fg),
            )
          else
            Flexible(
              child: Text(
                label.toUpperCase(),
                textAlign: TextAlign.center,
                style: mono(context, weight: FontWeight.w800, spacing: .6, color: fg),
              ),
            ),
        ],
      ),
    );
  }
}

/// Rebuilds [builder] with the current time — for live elapsed clocks. Ticks
/// only while mounted, and on the whole [period] of the clock: what is due at
/// 12:30 shows at 12:30 whenever the widget was built.
///
/// [period] is a second by default, which is what a `H:MM:SS` clock needs. A
/// value printed to the minute should pass `Duration(minutes: 1)` instead: an
/// idle phone left on a tab should not rebuild sixty times for each change the
/// reader can see.
class SecondTicker extends StatefulWidget {
  const SecondTicker({super.key, required this.builder, this.period = const Duration(seconds: 1)});

  final Duration period;

  final Widget Function(BuildContext context, DateTime now) builder;

  @override
  State<SecondTicker> createState() => _SecondTickerState();
}

class _SecondTickerState extends State<SecondTicker> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _start();
  }

  /// The period is read at build of the timer, so a widget that changes it needs
  /// the timer replaced — otherwise it keeps the rate it was first given, with
  /// nothing to say so.
  @override
  void didUpdateWidget(SecondTicker old) {
    super.didUpdateWidget(old);
    if (old.period != widget.period) _start();
  }

  void _start() {
    _timer?.cancel();
    _timer = Timer(_untilNextTick(), () {
      if (!mounted) return;
      setState(() {});
      _start();
    });
  }

  Duration _untilNextTick() {
    final period = widget.period.inMicroseconds;
    return Duration(microseconds: period - clock.now().microsecondsSinceEpoch % period);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  // The time is read here rather than held in a field, so every rebuild paints
  // the current one whatever caused it. A cached value is only ever as fresh as
  // the last tick, which at a minute's period means up to a minute stale — and
  // timers do not fire at all while the app is suspended, so the first frame
  // after a resume would paint whenever the app went away.
  @override
  Widget build(BuildContext context) => widget.builder(context, clock.now());
}

/// A small square colour swatch with the neobrutalist 2px border.
class NeoSwatch extends StatelessWidget {
  const NeoSwatch(this.color, {super.key, this.size = 18});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = neo(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        border: Border.all(color: t.line, width: 2),
      ),
    );
  }
}

/// A flat tap target inside a box that has controls of its own, with the same
/// keyboard reach as [NeoPressable].
class NeoTapArea extends StatefulWidget {
  const NeoTapArea({super.key, required this.onTap, required this.child});

  final VoidCallback onTap;
  final Widget child;

  @override
  State<NeoTapArea> createState() => _NeoTapAreaState();
}

class _NeoTapAreaState extends State<NeoTapArea> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final t = neo(context);
    return FocusableActionDetector(
      mouseCursor: SystemMouseCursors.click,
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onTap()),
        ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(onInvoke: (_) => widget.onTap()),
      },
      onShowFocusHighlight: (shown) => setState(() => _focused = shown),
      child: Semantics(
        button: true,
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: _focused ? Border.all(color: t.brand, width: NeoTokens.focusRingWidth) : null,
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// A word that acts, underlined.
class NeoLink extends StatelessWidget {
  const NeoLink(this.text, {super.key, required this.onTap});

  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => NeoTapArea(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 12),
      child: Text(
        text,
        style: mono(
          context,
          size: 12,
          weight: FontWeight.w800,
          spacing: .6,
        ).copyWith(decoration: TextDecoration.underline, decorationColor: neo(context).ink),
      ),
    ),
  );
}

/// A box whose border is dashed: something that waits, or is not settled yet.
class NeoDashedBox extends StatelessWidget {
  const NeoDashedBox({super.key, required this.child, this.fill, this.padding = EdgeInsets.zero});

  final Widget child;
  final Color? fill;
  final EdgeInsets padding;

  static const _width = 2.0;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _DashedBoxPainter(line: neo(context).line, fill: fill, width: _width),
    child: Padding(padding: padding + const EdgeInsets.all(_width + 1), child: child),
  );
}

class _DashedBoxPainter extends CustomPainter {
  const _DashedBoxPainter({required this.line, required this.fill, required this.width});

  final Color line;
  final Color? fill;
  final double width;

  static const _dash = 6.0;
  static const _gap = 4.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (fill != null) canvas.drawRect(Offset.zero & size, Paint()..color = fill!);
    final paint = Paint()
      ..color = line
      ..strokeWidth = width;
    final inset = width / 2;
    for (var x = 0.0; x < size.width; x += _dash + _gap) {
      final end = math.min(x + _dash, size.width);
      canvas
        ..drawLine(Offset(x, inset), Offset(end, inset), paint)
        ..drawLine(Offset(x, size.height - inset), Offset(end, size.height - inset), paint);
    }
    for (var y = 0.0; y < size.height; y += _dash + _gap) {
      final end = math.min(y + _dash, size.height);
      canvas
        ..drawLine(Offset(inset, y), Offset(inset, end), paint)
        ..drawLine(Offset(size.width - inset, y), Offset(size.width - inset, end), paint);
    }
  }

  @override
  bool shouldRepaint(_DashedBoxPainter old) =>
      old.line != line || old.fill != fill || old.width != width;
}
