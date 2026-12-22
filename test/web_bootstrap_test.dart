import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final bootstrap = File('web/flutter_bootstrap.js').readAsStringSync();

  test('re-fires resize on a pixel-ratio change', () {
    expect(bootstrap, contains("dispatchEvent(new Event('resize'))"));
    expect(
      bootstrap,
      contains(r'matchMedia(`(resolution: ${window.devicePixelRatio}dppx)`)'),
    );
    expect(bootstrap.split('\n'), contains('watchPixelRatio();'));
    expect(
      bootstrap,
      contains("addEventListener('focus', remeasureIfPixelRatioChanged)"),
    );
  });

  test('keeps the template tokens the build substitutes', () {
    expect(bootstrap, contains('{{flutter_js}}'));
    expect(bootstrap, contains('{{flutter_build_config}}'));
    expect(
      bootstrap,
      contains(
        'serviceWorkerVersion: {{flutter_service_worker_version}}',
      ),
    );
  });
}
