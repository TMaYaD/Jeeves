/// The next launch of the Mac app (issue #1439): everything
/// `macos_first_launch_test.dart` did is still there, offline.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mac_app.dart';

void main() {
  testMacApp('keeps the Capture, the Outcome and the day\'s plan',
      (tester) async {
    await waitFor(tester, titleBar('Inbox'));
    await waitFor(tester, find.text(capture));
    // What the menu-bar check captured with ⌘N and with File → New Capture.
    await waitFor(tester, find.text(shortcutCapture));
    await waitFor(tester, find.text(menuCapture));
    expect(find.byKey(const Key('onboarding_card')), findsNothing);
    expect(find.text('Start fresh'), findsNothing);

    await openFromDrawer(tester, 'Next');
    await waitFor(tester, find.text(outcome));

    await openFromDrawer(tester, 'Now');
    await waitFor(tester, find.text("Today's Tasks"));
    await waitFor(tester, find.text(outcome));
    expect(
      find.text('No tasks selected — plan your day to add some!'),
      findsNothing,
    );
  });
}
