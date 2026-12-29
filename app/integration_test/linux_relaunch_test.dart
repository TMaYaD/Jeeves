/// The next launch of the Linux app, still offline (issue #1465): everything
/// `linux_first_launch_test.dart` did is still there.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'desktop_app.dart';

void main() {
  testDesktopApp('keeps the Capture, the Outcome and the day\'s plan',
      beforeStart: expectOffline, (tester) async {
    await waitFor(tester, titleBar('Inbox'));
    await waitFor(tester, find.text(capture));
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
