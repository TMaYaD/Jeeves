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
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  setUp(() {
    // Only where a test has already started a binding: creating one here
    // would change how plain `test`s behave.
    if (BindingBase.debugBindingType() == null) return;
    final view =
        TestWidgetsFlutterBinding.instance.platformDispatcher.implicitView!;
    view.devicePixelRatio = 1;
    view.physicalSize = const Size(800, 600);
  });
  await testMain();
}
