/// The first launch of the Windows app, offline and without an account (issue
/// #1472). CI blocks the app's network access before it runs this.
/// `windows_relaunch_test.dart` then checks that what this one leaves behind is
/// still there after the app has closed.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/screens/settings/settings_screen.dart';

import 'desktop_app.dart';

/// Fails unless the app really cannot reach the network.
Future<void> _expectOffline() => expectLater(
      Socket.connect('1.1.1.1', 443, timeout: const Duration(seconds: 5))
          .then((socket) => socket.destroy()),
      throwsA(isA<SocketException>()),
      reason: 'the app can reach the network, so this run proves nothing about '
          'using it offline',
    );

/// Scrolls Settings from top to bottom: none of [absent] ever appears, and
/// every one of [present] does, which shows the whole list was looked at.
Future<void> _scrollThroughSettings(
  WidgetTester tester, {
  required List<String> absent,
  required List<String> present,
}) async {
  final list = find
      .descendant(
        of: find.byType(SettingsScreen),
        matching: find.byType(Scrollable),
      )
      .first;
  await waitFor(tester, list);
  final position = tester.state<ScrollableState>(list).position;
  position.jumpTo(0);
  final seen = <String>{};
  while (true) {
    await letRun(tester);
    for (final key in absent) {
      expect(find.byKey(Key(key)), findsNothing, reason: key);
    }
    seen.addAll(
        present.where((key) => find.byKey(Key(key)).evaluate().isNotEmpty));
    if (position.pixels >= position.maxScrollExtent) break;
    final next = position.pixels + position.viewportDimension / 2;
    position.jumpTo(next.clamp(0, position.maxScrollExtent));
  }
  expect(seen, present.toSet());
  expect(tester.takeException(), isNull);
}

/// From Settings, opens Places and starts a new Place: the point can only be
/// typed. Leaves without saving, back on Settings.
Future<void> _startAPlace(WidgetTester tester) async {
  await scrollSettingsTo(
      tester, find.byKey(const Key('manage_places_tile')));
  await tapKey(tester, 'manage_places_tile');
  await waitFor(tester, titleBar('Places'));
  await tapKey(tester, 'place_management_add');
  final coordinates = find.byKey(const Key('place_point_coordinates'));
  await waitFor(tester, coordinates);
  await letRun(tester, const Duration(seconds: 1));
  for (final key in [
    'place_point_use_here',
    'place_point_address',
    'place_arrival_switch',
  ]) {
    expect(find.byKey(Key(key)), findsNothing, reason: key);
  }
  Navigator.of(tester.element(coordinates)).pop();
  await letRun(tester);
  await goBack(tester);
}

void main() {
  testDesktopApp(
      'works offline: captures, clarifies, plans the day and opens every '
      'destination', beforeStart: _expectOffline, (tester) async {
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
    });

    await openEveryDrawerPlace(tester);
    await openFromDrawer(tester, 'Search');
    await goBack(tester);

    await openFromDrawer(tester, 'Settings');
    await _scrollThroughSettings(
      tester,
      absent: [
        'vault_folder_tile',
        'folder_sync_tile',
        'calendar_timeline_toggle',
      ],
      present: [
        'device_name_tile',
        'sign_in_to_sync_tile',
        'manage_places_tile',
      ],
    );

    await _startAPlace(tester);

    await scrollSettingsTo(
        tester, find.byKey(const Key('sign_in_to_sync_tile')));
    await tapKey(tester, 'sign_in_to_sync_tile');
    await waitFor(tester, find.text("Don't have an account? Create one"));
    expect(find.byKey(const Key('connect_wallet_button')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
