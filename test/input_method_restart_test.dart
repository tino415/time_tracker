import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_tracker/phone/input_method_restart.dart';

const _window = MethodChannel('time_tracker/window');

void main() {
  late List<String> windowCalls;
  late FocusNode first;
  late FocusNode second;
  late FocusNode plain;
  late FocusNode selectable;

  setUp(() {
    windowCalls = [];
    first = FocusNode();
    second = FocusNode();
    plain = FocusNode();
    selectable = FocusNode();
  });

  tearDown(() {
    first.dispose();
    second.dispose();
    plain.dispose();
    selectable.dispose();
  });

  Future<void> pumpTwoFieldsAndAPlainNode(WidgetTester tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_window, (call) async {
      windowCalls.add(call.method);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_window, null));
    await tester.pumpWidget(
      MaterialApp(
        home: InputMethodRestart(
          child: Material(
            child: Column(
              children: [
                TextField(focusNode: first),
                TextField(focusNode: second),
                Focus(focusNode: plain, child: const SizedBox(height: 10)),
                SelectableText('a total', focusNode: selectable),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> focus(WidgetTester tester, FocusNode node) async {
    node.requestFocus();
    await tester.pump();
  }

  testWidgets('leaving a field for a plain node sends restartInput once', (tester) async {
    await pumpTwoFieldsAndAPlainNode(tester);
    await focus(tester, first);

    await focus(tester, plain);

    expect(windowCalls, ['restartInput']);
  });

  testWidgets('leaving a field for selectable text sends restartInput once', (tester) async {
    await pumpTwoFieldsAndAPlainNode(tester);
    await focus(tester, first);

    await focus(tester, selectable);

    expect(windowCalls, ['restartInput']);
  });

  testWidgets('entering a field sends nothing', (tester) async {
    await pumpTwoFieldsAndAPlainNode(tester);
    await focus(tester, plain);

    await focus(tester, first);

    expect(windowCalls, isEmpty);
  });

  testWidgets('moving from one field to the other sends nothing', (tester) async {
    await pumpTwoFieldsAndAPlainNode(tester);
    await focus(tester, first);

    await focus(tester, second);

    expect(windowCalls, isEmpty);
  });
}
