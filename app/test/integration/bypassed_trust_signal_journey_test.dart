/// Journey (#1663): System Trust says an Outcome has become Bypassed, and is
/// trusted again once the Weekly Review has decided it.
///
/// Real database, real synced preferences and the real app routes. Only the OS
/// notification plugin and the clock are substituted.
@TestOn('!browser')
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/screens/periodic_review/periodic_review_screen.dart';
import 'package:jeeves/screens/settings/system_trust_section.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/services/nudge_notification_scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/clarify_card.dart' show pinAllOnOneScreen;
import '../test_helpers.dart';

const _userId = 'local';

final _today = DateTime(2026, 11, 20, 9);

/// Drains real database work a frame at a time: the Banner pulses forever, so
/// `pumpAndSettle` never settles.
Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 1));
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer c;
  var containerDisposed = false;

  void disposeContainer() {
    if (containerDisposed) return;
    containerDisposed = true;
    c.dispose();
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    c = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => _today),
      notificationServiceProvider
          .overrideWithValue(RecordingNotificationService()),
      nudgeNotificationDebounceProvider.overrideWithValue(Duration.zero),
    ]);
    containerDisposed = false;
    addTearDown(disposeContainer);
    await c.read(syncedPreferencesProvider.future);
  });

  tearDown(() async => db.close());

  Future<void> pumpApp(WidgetTester tester, String location) async {
    tester.view.physicalSize = const Size(1200, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    appRouter.go(location);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(routerConfig: appRouter),
    ));
    await _flush(tester);
    await _flush(tester);
  }

  Future<void> tearDownApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      disposeContainer();
      await pumpEventQueue();
    });
  }

  /// Runs a write against the real database, outside the test's fake clock.
  Future<void> write(WidgetTester tester, Future<void> Function() body) =>
      tester.runAsync(body);

  /// A Daily Planning on the [day]th of November that skips the Outcome.
  ///
  /// Each write is flushed on its own: the mounted screen re-runs its queries
  /// in the test's zone, and a second write inside the same `runAsync` would
  /// wait on them for ever.
  Future<void> skip(WidgetTester tester, {required int day}) async {
    final at = DateTime(2026, 11, day, 10);
    final sessionId = await tester.runAsync(
        () => db.focusSessionDao.openSession(
              userId: _userId,
              taskIds: [],
              skippedTaskIds: {'passed'},
              now: at,
            ));
    await _flush(tester);
    await write(
        tester,
        () => db.focusSessionDao.closeSession(
            sessionId: sessionId!, now: at.add(const Duration(hours: 1))));
    await _flush(tester);
  }

  // ListTile merges its trailing glyph's label into the row's semantics, so
  // match the glyph's own Semantics node rather than the merged label.
  Finder glyph(String label, Key within) => find.descendant(
        of: find.byKey(within),
        matching: find.byWidgetPredicate((widget) =>
            widget is Semantics && widget.properties.label == label),
      );

  /// The header and Bypassed row read [bypassed]; the other rows are all good.
  void expectTrust(String bypassed) {
    for (final key in [
      SystemTrustSection.headerGlyphKey,
      SystemTrustSection.bypassedRowKey,
    ]) {
      // The header's key is on the glyph itself, so match from it inclusively.
      expect(
          find.descendant(
            of: find.byKey(key),
            matching: find.byWidgetPredicate((widget) =>
                widget is Semantics && widget.properties.label == bypassed),
            matchRoot: true,
          ),
          findsOneWidget);
    }
    expect(glyph('All good', SystemTrustSection.inboxRowKey), findsOneWidget);
    expect(glyph('All good', SystemTrustSection.weeklyReviewRowKey),
        findsOneWidget);
  }

  testWidgets(
      'an Outcome becoming Bypassed is shown by System Trust, decided from '
      'there, and trusted again', (tester) async {
    try {
      // Reviewed yesterday: only the Bypassed signal can change the header.
      await write(
          tester,
          () => c.read(syncedPreferencesProvider.notifier).set(
              'periodic_review_last_completed_at',
              DateTime(2026, 11, 19, 9).toUtc().toIso8601String()));
      await write(tester, () async {
        final createdAt = DateTime(2026, 11, 1, 9);
        await db.todoDao.insertOutcome(
          id: 'passed',
          title: 'Outcome passed',
          userId: _userId,
          now: createdAt,
        );
        await seedCurrentAction(db,
            outcomeId: 'passed',
            text: 'work on passed',
            userId: _userId,
            createdAt: createdAt);
      });
      await skip(tester, day: 17);
      await skip(tester, day: 18);

      await pumpApp(tester, '/settings');
      expectTrust('All good');

      await skip(tester, day: 19);
      expectTrust('Needs attention');

      await tester.tap(find.byKey(SystemTrustSection.bypassedRowKey));
      await _flush(tester);
      expect(find.byType(PeriodicReviewScreen), findsOneWidget);

      final review = c.read(periodicReviewProvider.notifier);
      for (final move in [
        review.startSession,
        () => review.goToStep(PeriodicReviewNotifier.kStepInbox),
        review.advanceStep,
      ]) {
        await write(tester, move);
        await _flush(tester);
      }
      await tester.tap(find.byKey(const Key('bypassed_trash')));
      await _flush(tester);
      await _flush(tester);

      // The Weekly Review does not return to Settings by itself.
      appRouter.go('/settings');
      await _flush(tester);
      await _flush(tester);
      expectTrust('All good');
      expect(
          (await tester.runAsync(() => db.todoDao.getTodo('passed')))!.intent,
          'trash');
    } finally {
      await tearDownApp(tester);
    }
  });
}
