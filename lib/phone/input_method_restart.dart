import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Asks Android to restart its input method when focus leaves a text field, so
/// a hardware keyboard stops typing into a connection the app has let go of.
class InputMethodRestart extends StatefulWidget {
  const InputMethodRestart({super.key, required this.child});

  final Widget child;

  @override
  State<InputMethodRestart> createState() => _InputMethodRestartState();
}

class _InputMethodRestartState extends State<InputMethodRestart> {
  static const _channel = MethodChannel('time_tracker/window');
  static const _restartInput = 'restartInput';

  bool _wasInField = false;

  bool get _onAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    if (!_onAndroid) return;
    _wasInField = _primaryFocusIsField();
    FocusManager.instance.addListener(_onFocusChange);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onFocusChange);
    super.dispose();
  }

  void _onFocusChange() {
    final inField = _primaryFocusIsField();
    if (_wasInField && !inField) _askRestart();
    _wasInField = inField;
  }

  bool _primaryFocusIsField() {
    final field = FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>();
    return field != null && !field.widget.readOnly;
  }

  Future<void> _askRestart() async {
    try {
      await _channel.invokeMethod<void>(_restartInput);
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
