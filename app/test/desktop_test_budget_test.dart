/// The on-device desktop tests share one time budget (issue #1639): each is
/// declared through `testOnDesktop`, or `testDesktopApp` over it, both in
/// `integration_test/desktop_app.dart`. A source scan, because those files run
/// only on a Mac or Windows machine.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('no on-device desktop test sets its own time budget', () {
    final files = Directory('integration_test')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) =>
            file.path.endsWith('.dart') &&
            file.uri.pathSegments.last != 'desktop_app.dart')
        .toList();
    expect(files.length, greaterThan(4), reason: 'the scan found too little');

    // The two ways around the shared budget: declaring a test directly, or
    // naming a `Timeout`.
    final bypass = RegExp(r'\b(test|testWidgets)\(|\bTimeout[.(]');
    final offenders = [
      for (final file in files)
        if (bypass.hasMatch(file.readAsStringSync())) file.path,
    ]..sort();

    expect(offenders, isEmpty,
        reason: 'declare the test with testOnDesktop or testDesktopApp, which '
            'give it desktopTestBudget');
  });
}
