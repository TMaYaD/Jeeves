/// The first launch of the Windows app, offline and without an account (issue
/// #1472). CI blocks the app's network access before it runs this.
/// `windows_relaunch_test.dart` then checks that what this one leaves behind is
/// still there after the app has closed.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'desktop_app.dart';

void main() {
  testDesktopApp(
      'works offline: captures, clarifies, plans the day and opens every '
      'destination', beforeStart: expectOffline, (tester) async {
    await tapWhenReady(tester, find.text('Start fresh'));
    expect(find.byKey(const Key('onboarding_card')), findsNothing);

    await addCapture(tester, capture);
    await addCapture(tester, clarifiedCapture);
    await clarifyToNext(tester, clarifiedCapture, outcome);

    await openFromDrawer(tester, 'Next');
    await waitFor(tester, find.text(outcome));

    await planTheDay(tester, outcome, atTimeCheck: () async {
      await letRun(tester, const Duration(seconds: 1));
      expect(find.byKey(const Key('time_check_calendar_offer')), findsNothing);
      expect(
        find.text(
          'No calendar connected. Tell me below how much time you have.',
        ),
        findsOneWidget,
      );
    });

    await openEveryDrawerPlace(tester);
    await openFromDrawer(tester, 'Search');
    await goBack(tester);

    await openFromDrawer(tester, 'Settings');
    await expectNoAndroidOnlyControls(tester);
  });
}
