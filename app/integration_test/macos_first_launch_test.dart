/// The first launch of the Mac app, without an account (issue #1439).
/// `macos_relaunch_test.dart` then checks that what this one leaves behind is
/// still there after the app has quit.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/notification_service.dart';

import 'mac_app.dart';

/// The drawer rows that are places in the app.
const _places = [
  'Inbox',
  'Now',
  'Next',
  'Time',
  'Places',
  'Waiting For',
  'Someday/Maybe',
  'Habits',
  'Statistics',
  'Done',
  'Trash',
];

/// Waits until macOS holds a Ritual reminder the app scheduled.
Future<void> _waitForRitualReminder(WidgetTester tester) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (
      (await NotificationService.instance.pendingRitualNotifications())
          .isEmpty) {
    if (DateTime.now().isAfter(deadline)) {
      fail('macOS holds no Ritual reminder');
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testMacApp('captures, clarifies, plans the day and opens every destination',
      (tester) async {
    await tapWhenReady(tester, find.text('Start fresh'));
    expect(find.byKey(const Key('onboarding_card')), findsNothing);

    await addCapture(tester, capture);
    await addCapture(tester, clarifiedCapture);
    await clarifyToNext(tester, clarifiedCapture, outcome);

    await openFromDrawer(tester, 'Next');
    await waitFor(tester, find.text(outcome));

    await planTheDay(tester, outcome);
    await _waitForRitualReminder(tester);

    for (final place in _places) {
      await openFromDrawer(tester, place);
      await letRun(tester);
      expect(tester.takeException(), isNull, reason: place);
    }

    await openFromDrawer(tester, 'Search');
    await goBack(tester);
    await openFromDrawer(tester, 'Settings');
    await letRun(tester, const Duration(seconds: 1));
    expect(tester.takeException(), isNull, reason: 'Settings');
    // The Mac has named itself after the computer (issue #1440).
    await waitFor(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is ListTile &&
            widget.key == const Key('device_name_tile') &&
            (widget.subtitle! as Text).data != 'Not named yet',
      ),
    );
    await goBack(tester);
  });
}
