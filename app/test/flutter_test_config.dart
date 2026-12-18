import 'dart:async';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// Widget tests draw at one physical pixel per logical pixel.
///
/// The default test view is 800x600 logical at 3x, and `flutter_tester`
/// rasterises every pumped frame in software, on the test thread. The logical
/// size is unchanged, so layout is the same. A test that sets its own size or
/// density still wins: this `setUp` runs before the test's own.
///
/// The binding is also started here, before any test runs, so that a widget
/// test carries the suite's own per-test budget. `testWidgets` passes
/// Flutter's ten-minute default, and an explicit test-level timeout beats
/// the one in `dart_test.yaml`, so the binding is handed that budget instead:
/// `Timeout.factor(1)` leaves the number to the suite, which keeps
/// `dart_test.yaml` the one place it is written down.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  if (binding is AutomatedTestWidgetsFlutterBinding) {
    binding.defaultTestTimeout = const Timeout.factor(1);
  }
  setUp(() {
    // A binding now exists for every test, plain ones included: creating one
    // here is on purpose, so that a widget test carries the suite's own
    // per-test budget. The guard stays for the case where it does not.
    if (BindingBase.debugBindingType() == null) return;
    final view =
        TestWidgetsFlutterBinding.instance.platformDispatcher.implicitView!;
    view.devicePixelRatio = 1;
    view.physicalSize = const Size(800, 600);
  });
  await testMain();
}
