import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Keeps only the part of the top inset that lies over the app, not above it.
class TitleBarInset extends StatefulWidget {
  const TitleBarInset({super.key, required this.child});

  final Widget child;

  @override
  State<TitleBarInset> createState() => _TitleBarInsetState();
}

class _TitleBarInsetState extends State<TitleBarInset> {
  static const _channel = MethodChannel('time_tracker/window');
  static const _viewTopInWindow = 'viewTopInWindow';
  static _TitleBarInsetState? _listening;

  double _viewTop = 0;

  @override
  void initState() {
    super.initState();
    _listening = this;
    _channel.setMethodCallHandler(_onCall);
    _askViewTop();
  }

  @override
  void dispose() {
    if (_listening == this) {
      _listening = null;
      _channel.setMethodCallHandler(null);
    }
    super.dispose();
  }

  Future<void> _askViewTop() async {
    try {
      final top = await _channel.invokeMethod<double>(_viewTopInWindow);
      if (top != null) _setViewTop(top);
    } on MissingPluginException {
      return;
    }
  }

  Future<void> _onCall(MethodCall call) async {
    if (call.method == _viewTopInWindow) _setViewTop((call.arguments as num).toDouble());
  }

  void _setViewTop(double top) {
    if (mounted && top != _viewTop) setState(() => _viewTop = top);
  }

  @override
  Widget build(BuildContext context) {
    final data = MediaQuery.of(context);
    return MediaQuery(
      data: data.copyWith(
        padding: data.padding.copyWith(top: _overTheApp(data.padding.top)),
        viewPadding: data.viewPadding.copyWith(top: _overTheApp(data.viewPadding.top)),
      ),
      child: widget.child,
    );
  }

  double _overTheApp(double inset) => math.max(0, inset - _viewTop);
}
