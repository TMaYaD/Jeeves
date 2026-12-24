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

Future<void> _addCapture(WidgetTester tester, String text) async {
  final field = find.widgetWithText(TextField, "What's on your mind?");
  await waitFor(tester, field);
  await tester.enterText(field, text);
  await tapWhenReady(tester, find.text('Add'));
  await waitFor(tester, find.text(text));
}

/// Clarifies the Capture into an Outcome the user will do, filed on Next.
Future<void> _clarifyToNext(WidgetTester tester) async {
  await tapWhenReady(tester, find.text(clarifiedCapture));
  await tapKey(tester, 'guided_s1_something');
  await waitFor(tester, find.byKey(const Key('guided_outcome_field')));
  await tester.enterText(
      find.byKey(const Key('guided_outcome_field')), outcome);
  await tapKey(tester, 'guided_continue');
  await tapKey(tester, 'guided_who_me');
  await tapKey(tester, 'guided_when_now');
  await tapKey(tester, 'guided_continue'); // Estimates, all optional.
  await tapKey(tester, 'guided_file_it');
  // The "filed" message closes by itself and leaves the user on the Inbox.
  await waitFor(tester, titleBar('Inbox'));
}

/// The way into Daily Planning from Now. Which one shows depends on the Nudge
/// the time of day puts there.
Future<void> _openDailyPlanning(WidgetTester tester) async {
  await openFromDrawer(tester, 'Now');
  await letRun(tester, const Duration(seconds: 2));
  final ways = [
    find.byKey(const Key('focus_plan_the_day')),
    find.text('Plan the Day'),
    find.byKey(const Key('nudge_empty_state_button')),
  ];
  final way = ways.firstWhere(
    (way) => way.evaluate().isNotEmpty,
    orElse: () => ways[1],
  );
  await tapWhenReady(tester, way);
}

/// Sets every remaining item of a list step aside, then moves on.
Future<void> _passListStep(WidgetTester tester, String title) async {
  await waitFor(tester, find.text(title));
  final skip = find.byKey(const Key('planning_skip'));
  // Until the step has loaded, its button is there but does nothing.
  await waitFor(
    tester,
    find.byWidgetPredicate(
      (widget) =>
          widget.key == const Key('planning_skip') ||
          (widget is FilledButton &&
              widget.key == const Key('planning_next_step') &&
              widget.onPressed != null),
    ),
  );
  while (skip.evaluate().isNotEmpty) {
    await tapWhenReady(tester, skip);
  }
  await tapKey(tester, 'planning_next_step');
}

Future<void> _planTheDay(WidgetTester tester) async {
  await _openDailyPlanning(tester);
  await tapKey(tester, 'planning_next_step'); // The introduction.
  await _passListStep(tester, 'Clarify Inbox');
  await _passListStep(tester, 'Review Tasks');
  await waitFor(tester, find.text('Energy Check'));
  await tapKey(tester, 'planning_next_step');
  await waitFor(tester, find.text('Time Check'));
  await tapKey(tester, 'planning_next_step');
  await waitFor(tester, find.text(outcome));
  await tapWhenReady(tester, find.byTooltip('Select for today'));
  await waitFor(tester, find.byTooltip('Remove from today'));
  await tapKey(tester, 'planning_next_step');
  await tapWhenReady(tester, find.text('Start Day'));
  await waitFor(tester, titleBar('Now'));
  await waitFor(tester, find.text(outcome));
}

void main() {
  testMacApp('captures, clarifies, plans the day and opens every destination',
      (tester) async {
    await tapWhenReady(tester, find.text('Start fresh'));
    expect(find.byKey(const Key('onboarding_card')), findsNothing);

    await _addCapture(tester, capture);
    await _addCapture(tester, clarifiedCapture);
    await _clarifyToNext(tester);

    await openFromDrawer(tester, 'Next');
    await waitFor(tester, find.text(outcome));

    await _planTheDay(tester);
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
