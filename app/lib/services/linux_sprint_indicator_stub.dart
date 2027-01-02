/// The web build's stand-in for the Linux tray, which it never reaches.
library;

import 'package:flutter/foundation.dart' show VoidCallback;

import 'sprint_indicator.dart';
import 'sprint_indicator_icon.dart';
import 'sprint_indicator_surface.dart';

class LinuxSprintIndicatorSurface implements SprintIndicatorSurface {
  LinuxSprintIndicatorSurface({String? busAddress});

  @override
  List<int> get iconSizesPixels => const [];

  @override
  void listen({required VoidCallback onOpen, required VoidCallback onStop}) {}

  @override
  Future<void> show(
      SprintIndicator indicator, List<SprintIndicatorIcon> icons) async {}

  @override
  Future<void> hide() async {}

  @override
  Future<void> bringAppForward() async {}
}
