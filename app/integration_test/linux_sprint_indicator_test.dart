/// Whether the running Sprint's tray icon is still drawn and read on a real
/// Linux session while Jeeves is minimised (issue #1487).
///
/// It does not start the app or touch the store. It stands in for the desktop's
/// tray on the session bus and minimises the window with `wmctrl`, which needs
/// a window manager, as `infra/ci/linux-notifications-check.sh` starts it.
library;

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/sprint_timer_provider.dart';
import 'package:jeeves/services/linux_sprint_indicator.dart';
import 'package:jeeves/services/sprint_indicator.dart';
import 'package:jeeves/services/sprint_indicator_icon.dart';

import '../test/helpers/test_status_notifier_host.dart';
import 'desktop_app.dart';

void main() {
  testOnDesktop('the tray reads a new icon while the window is minimised',
      (tester) async {
    await tester.pumpWidget(const SizedBox.expand());
    final tray = await TestStatusNotifierHost.connect();
    addTearDown(tray.close);
    final surface = LinuxSprintIndicatorSurface();
    addTearDown(surface.hide);
    var stopped = false;
    surface.listen(onOpen: () {}, onStop: () => stopped = true);

    Future<void> show(int minutes) async {
      final indicator = sprintIndicatorFor(SprintTimerState(
        phase: SprintPhase.focus,
        remaining: Duration(minutes: minutes),
      ))!;
      await surface.show(indicator, [
        for (final size in surface.iconSizesPixels)
          await drawSprintIndicatorIcon(indicator, size),
      ]);
    }

    await show(12);
    await waitUntil(tray.hasItem, reason: 'no item registered');
    final before = await tray.pixmaps();

    final minimised = await Process.run(
        'wmctrl', ['-r', 'Jeeves', '-b', 'add,hidden']);
    expect(minimised.exitCode, 0, reason: 'wmctrl: ${minimised.stderr}');
    await Future<void>.delayed(const Duration(seconds: 1));
    await show(11);

    final after = await tray.pixmaps();
    expect([for (final pixmap in after) pixmap.width], [24, 48]);
    expect(after.first.bytes, hasLength(24 * 24 * 4));
    expect(after.first.bytes.any((byte) => byte != 0), isTrue);
    expect(after.first.bytes, isNot(before.first.bytes));
    expect(await tray.title(), 'Sprint: 11 min left');

    await tray.choose('Stop');
    await waitUntil(() async => stopped, reason: 'Stop never reached the app');
    await surface.hide();
    await waitUntil(() async => !await tray.hasItem(),
        reason: 'the item is still there');
  });
}
