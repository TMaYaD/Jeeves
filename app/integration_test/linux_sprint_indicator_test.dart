/// Whether the running Sprint's tray icon is still drawn and read on a real
/// Linux session while Jeeves is minimised (issue #1487).
///
/// It does not start the app or touch the store. It stands in for the desktop's
/// tray on the session bus and minimises the window with `wmctrl`, which needs
/// a window manager, as `infra/ci/linux-notifications-check.sh` starts it, and
/// `xprop` to read the window's state.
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

    await _minimiseWindow();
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

/// Minimises Jeeves' window and returns once the window itself says so: the
/// request's exit code does not tell whether the window manager acted on it.
Future<void> _minimiseWindow() async {
  // `wmctrl -l` prints id, desktop, host and title.
  final windows = await Process.run('wmctrl', ['-l']);
  final id = RegExp(r'^(0x[0-9a-f]+)\s+\S+\s+\S+\s+Jeeves$', multiLine: true)
      .firstMatch('${windows.stdout}')
      ?.group(1);
  if (id == null) fail('no window titled Jeeves: ${windows.stdout}');
  final request =
      await Process.run('wmctrl', ['-i', '-r', id, '-b', 'add,hidden']);
  expect(request.exitCode, 0, reason: 'wmctrl: ${request.stderr}');
  await waitUntil(() async {
    final state = await Process.run('xprop', ['-id', id, 'WM_STATE']);
    return '${state.stdout}'.contains('window state: Iconic');
  }, reason: 'the window never reported that it is minimised');
}
