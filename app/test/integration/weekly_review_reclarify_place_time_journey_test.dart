/// Re-clarifying an Outcome shows and edits the Place and the time of its
/// current Action (GitHub #1289).
///
/// Over a real in-memory store and the real review screen: the Weekly
/// Review's Next step offers "Re-clarify…", which opens the clarify card on
/// an Outcome that already has a current Action. The card shows that
/// Action's Place and its time through the same chips Task detail and Peek
/// use, so the user can change them there — and the Next list, the place page
/// and the time page see the change.
///
/// Harness rules this file obeys (docs/TESTING.md):
///
/// * **The store is built outside the fake zone.** A widget-test body runs
///   under `FakeAsync`, which cannot advance a real `NativeDatabase` round
///   trip, so a store built inside one never finishes its first write. The
///   staging runs through `tester.runAsync`.
/// * **The container is disposed in that same real zone**, so Drift's cleanup
///   timers can finish before Flutter checks for pending timers.
/// * **The synced preferences are built outside the fake zone too.** The
///   Weekly Review's snapshot loaders await them, and their migration cannot
///   run inside the fake zone.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/time_context_provider.dart';
import 'package:jeeves/providers/time_window_provider.dart';
import 'package:jeeves/screens/periodic_review/periodic_review_screen.dart';
import 'package:jeeves/screens/place_page/place_page_screen.dart';
import 'package:jeeves/screens/time_page/time_page_screen.dart';
import 'package:jeeves/services/location_source.dart';
import 'package:jeeves/services/notification_service.dart';

import '../helpers/fake_location_source.dart';
import '../helpers/periodic_review_test_helpers.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

const _userId = 'local';

/// Sunday 2026-11-29, noon.
final DateTime _now = DateTime(2026, 11, 29, 12);

/// The point of the Place named "Office".
const GeoPoint _office = (
  latitudeDegrees: 52.3702,
  longitudeDegrees: 4.8952,
);

/// The store and the container one scenario runs against.
class _Scenario {
  _Scenario(this.db, this.container, this.preferences);

  final GtdDatabase db;
  final ProviderContainer container;

  /// The listener that keeps the synced preferences alive.
  final ProviderSubscription<AsyncValue<SyncedPreferences>> preferences;

  /// Disposes the container and closes the store. Called in the real async
  /// zone: a Drift subscription's cleanup timers must be able to finish.
  Future<void> dispose() async {
    preferences.close();
    container.dispose();
    await db.close();
  }
}

/// Builds the store, seeds it and makes the container — outside the fake
/// zone, where a real database round trip can complete.
Future<_Scenario> _stage(
  WidgetTester tester, {
  required Future<void> Function(GtdDatabase db) seed,
}) async {
  final scenario = await tester.runAsync(() async {
    final db = GtdDatabase(NativeDatabase.memory());
    await seed(db);
    final container = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      locationSourceProvider.overrideWithValue(FakeLocationSource()),
      notificationServiceProvider
          .overrideWithValue(StubPeriodicReviewNotificationService()),
      clockProvider.overrideWith((ref) => () => _now),
    ]);
    // The Weekly Review's snapshot loaders await the synced preferences, and
    // their migration cannot run inside the fake zone. Build the provider
    // here, in the real zone, and keep a listener so it stays alive for the
    // rest of the scenario (docs/TESTING.md).
    final preferences = container.listen(syncedPreferencesProvider, (_, _) {});
    await container.read(syncedPreferencesProvider.future);
    return _Scenario(db, container, preferences);
  });
  expect(scenario, isNotNull, reason: 'the store could not be staged');
  return scenario!;
}

/// Unmounts the screen and disposes the store, the disposal in the real async
/// zone.
Future<void> _teardown(WidgetTester tester, _Scenario scenario) async {
  // Unmount first: a widget must not read a disposed container.
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await tester.runAsync(() => scenario.dispose());
}

/// The ids the Next list shows, read through the Next list's own provider.
///
/// The list filters on the named windows and the Time contexts, so those are
/// loaded first: the list's first value would otherwise predate them and
/// show every Outcome. A listener is held while each first value arrives —
/// a `StreamProvider`'s future does not survive a bare `container.read`
/// (docs/TESTING.md). Call this in the real async zone, where the list's
/// watch can run.
Future<Set<String>> _nextIds(ProviderContainer container) async {
  final windows = container.listen(currentTimeWindowsProvider, (_, _) {});
  final contexts = container.listen(currentTimeContextsProvider, (_, _) {});
  try {
    await container.read(currentTimeWindowsProvider.future);
    await container.read(currentTimeContextsProvider.future);
    final subscription = container.listen(nextProvider, (_, _) {});
    try {
      await container.read(nextProvider.future);
      final value = container.read(nextProvider);
      return {for (final todo in value.value ?? const <Todo>[]) todo.id};
    } finally {
      subscription.close();
    }
  } finally {
    windows.close();
    contexts.close();
  }
}

/// Pumps until [finder] matches something, so the drift-fed windows and Time
/// contexts have a chance to arrive.
Future<void> _pumpUntilFound(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 20; attempt++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) return;
  }
  expect(finder, findsWidgets, reason: 'the widget never appeared');
}

/// Pumps until [finder] matches nothing, so a field that has gone has had the
/// chance to.
Future<void> _pumpUntilGone(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 20; attempt++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isEmpty) return;
  }
  // The attempts ran out with the widget still there: that is a failure, not
  // a quiet end. Without this the test would carry on and pass on the
  // database checks alone, hiding a card that never closed (#1289).
  expect(finder, findsNothing,
      reason: 'the widget was still on screen after 20 attempts');
}

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('re-clarifying an Outcome edits the Place and the time of its '
      'current Action', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late String officeId;
    late String windowId;
    late String actionId;

    final scenario = await _stage(tester, seed: (db) async {
      // The Place the Action will happen at.
      officeId = (await db.placeDao.createNamedPlace(
        name: 'Office',
        latitudeDegrees: _office.latitudeDegrees,
        longitudeDegrees: _office.longitudeDegrees,
        radiusMeters: 150,
        userId: _userId,
      ))!;
      // A named window that is open every hour of every day, so the Outcome
      // is on the Next list whichever hour the review reads.
      windowId = (await db.timeWindowDao.createTimeWindow(
        name: 'Any time',
        hours: {
          for (var day = 1; day <= 7; day++)
            day: (startMinute: 0, endMinute: 24 * 60),
        },
        userId: _userId,
      ))!;
      // The Outcome on Next, with a current Action of its own.
      await db.into(db.todos).insert(TodosCompanion(
            id: const Value('brief'),
            title: const Value('Write the brief'),
            intent: const Value('next'),
            userId: const Value(_userId),
            createdAt: Value(DateTime(2026, 11, 1, 9)),
            updatedAt: Value(DateTime(2026, 11, 1, 9)),
          ));
      await seedCurrentAction(
        db,
        outcomeId: 'brief',
        text: 'Draft the outline',
        userId: _userId,
        createdAt: DateTime(2026, 11, 1, 9),
      );
      actionId = (await db.actionDao.getCurrentAction('brief'))!.id;
    });

    try {
      await tester.pumpWidget(UncontrolledProviderScope(
        container: scenario.container,
        child: const MaterialApp(home: PeriodicReviewScreen()),
      ));
      await settleWithRealAsync(tester);

      await tester.runAsync(() async {
        await scenario.container
            .read(periodicReviewProvider.notifier)
            .goToStep(PeriodicReviewNotifier.kStepNext);
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // The Next step shows the Outcome, and offers the Re-clarify…
      // sub-flow.
      await _pumpUntilFound(tester, find.text('Write the brief'));
      expect(find.text('Re-clarify…'), findsOneWidget);
      await tester.tap(find.text('Re-clarify…'));
      await settleWithRealAsync(tester);

      // The card on the Outcome shows the Place and the time of the current
      // Action — the chips Task detail and Peek use, not the Capture draft
      // chips.
      await _pumpUntilFound(tester, find.byKey(const Key('place_chip')));
      expect(find.text('PLACE'), findsOneWidget);
      expect(find.text('TIME'), findsOneWidget);
      expect(find.byKey(const Key('place_chip')), findsOneWidget);
      expect(find.byKey(const Key('time_context_chip')), findsOneWidget);

      // The Place: the same picker the chip opens everywhere else.
      await tester.tap(find.byKey(const Key('place_chip')));
      await settleWithRealAsync(tester);
      await _pumpUntilFound(
        tester,
        find.byKey(Key('place_picker_place_$officeId')),
      );
      await tester.tap(find.byKey(Key('place_picker_place_$officeId')));
      await settleWithRealAsync(tester);
      // The chip reads the Place's own name.
      await _pumpUntilFound(
        tester,
        find.descendant(
          of: find.byKey(const Key('place_chip')),
          matching: find.text('Office'),
        ),
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('place_chip')),
          matching: find.text('Office'),
        ),
        findsOneWidget,
      );

      // The time: the same sheet the chip opens everywhere else.
      await tester.tap(find.byKey(const Key('time_context_chip')));
      await settleWithRealAsync(tester);
      await _pumpUntilFound(
        tester,
        find.byKey(const Key('time_context_choice_window')),
      );
      await tester.tap(find.byKey(const Key('time_context_choice_window')));
      await settleWithRealAsync(tester);
      await _pumpUntilFound(
        tester,
        find.byKey(Key('time_context_window_$windowId')),
      );
      await tester.tap(find.byKey(Key('time_context_window_$windowId')));
      await settleWithRealAsync(tester);
      // The chip reads the window's own name.
      await _pumpUntilFound(
        tester,
        find.descendant(
          of: find.byKey(const Key('time_context_chip')),
          matching: find.text('Any time'),
        ),
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('time_context_chip')),
          matching: find.text('Any time'),
        ),
        findsOneWidget,
      );

      // Finish: route the Outcome to Next with the Action as it stands.
      await tester.tap(find.text('Next Action'));
      await settleWithRealAsync(tester);
      expect(find.text('Save'), findsOneWidget);
      await tester.tap(find.text('Save'));
      await settleWithRealAsync(tester);

      // The card is gone: the re-clarify sub-flow finished.
      await _pumpUntilGone(tester, find.byKey(const Key('place_chip')));

      // The same Action carries the new Place and the new time — the
      // re-clarify edited the Action in place, it did not mint a successor.
      final action = (await tester.runAsync(
        () => scenario.db.actionDao.getCurrentAction('brief'),
      ))!;
      expect(action.id, actionId,
          reason: 'the current Action is the same row as before');
      expect(action.placeId, officeId,
          reason: 'the Place the user chose is on the Action');
      expect(action.timeWindowId, windowId,
          reason: 'the time window the user chose is on the Action');

      // The Next list shows the Outcome: its window is open every hour, so
      // the list keeps it.
      final nextIds =
          (await tester.runAsync(() => _nextIds(scenario.container)))!;
      expect(nextIds, contains('brief'),
          reason: 'the Outcome is on the Next list');

      // The place page, opened at the Place the user chose, lists the
      // Outcome under it.
      final router = GoRouter(
        initialLocation: '/places?place=$officeId',
        routes: [
          GoRoute(path: '/places', builder: PlacePageScreen.buildRoute),
        ],
      );
      await tester.pumpWidget(UncontrolledProviderScope(
        container: scenario.container,
        child: MaterialApp.router(routerConfig: router),
      ));
      await settleWithRealAsync(tester);
      await _pumpUntilFound(
        tester,
        find.byKey(const Key('place_page_row_brief')),
      );
      expect(find.byKey(const Key('place_page_row_brief')), findsOneWidget);
      expect(find.byKey(Key('place_page_place_$officeId')), findsOneWidget);

      // The time page lists every Outcome that carries a time, so the
      // Outcome shows there under the window the user chose.
      await tester.pumpWidget(UncontrolledProviderScope(
        container: scenario.container,
        child: MaterialApp.router(
          routerConfig: GoRouter(
            initialLocation: '/time',
            routes: [
              GoRoute(path: '/time', builder: (_, _) => const TimePageScreen()),
            ],
          ),
        ),
      ));
      await settleWithRealAsync(tester);
      await _pumpUntilFound(tester, find.text('Write the brief'));
      expect(find.text('Any time'), findsWidgets,
          reason: 'the Outcome is grouped under the window it carries');
    } finally {
      await _teardown(tester, scenario);
    }
  });
}
