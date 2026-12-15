/// Widget tests for the Close Day step's answer to a review that could not be
/// written.
///
/// The session was closed elsewhere, or a different session is open: the
/// Dispositions and the durations had nowhere to go, so the day is not
/// recorded and the ritual asks again. The Close Day screen offers to go back
/// to Review — the ritual must not be latched to Close Day, or the user is
/// stuck with a day that cannot be ended and choices that cannot be made.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/evening_shutdown_provider.dart';
import 'package:jeeves/screens/shutdown/shutdown_ritual_screen.dart';
import 'package:jeeves/services/notification_service.dart';

import '../../helpers/settle.dart';
import '../../test_helpers.dart';

const _userId = 'local';

Future<void> _insertTodo(GtdDatabase db, String id) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
    id: Value(id),
    title: Value('Task $id'),
    userId: const Value(_userId),
    createdAt: Value(now),
    updatedAt: Value(now),
  ));
}

(Widget, ProviderContainer) _app(GtdDatabase db,
    {List<Override> extraOverrides = const []}) {
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      ...extraOverrides,
    ],
  );
  final router = GoRouter(
    initialLocation: '/shutdown',
    routes: [
      GoRoute(
        path: '/focus',
        builder: (_, _) => const Scaffold(body: Text('execution home')),
      ),
      GoRoute(
        path: '/shutdown',
        builder: (_, _) => const ShutdownRitualScreen(),
      ),
    ],
  );
  final widget = UncontrolledProviderScope(
    container: container,
    child: MaterialApp.router(routerConfig: router),
  );
  return (widget, container);
}

Future<void> _settle(WidgetTester tester) => settleWithRealAsync(tester);

/// Takes the tree and the container down, inside the test body.
///
/// The shutdown rule re-reads the clock at the local midnight, so it arms a
/// timer; Flutter checks for pending timers before `tearDown` runs, so the
/// container has to go while the body is still running, and in the real-async
/// zone so Drift's cleanup timers can finish (docs/TESTING.md § Frontend).
Future<void> _dispose(WidgetTester tester, ProviderContainer container) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  await tester.runAsync(() async {
    container.dispose();
    await pumpEventQueue();
  });
}

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Evening Shutdown — a review that could not be written', () {
    late GtdDatabase db;

    setUp(() => db = GtdDatabase(NativeDatabase.memory()));
    tearDown(() async => db.close());

    testWidgets(
        'a session closed elsewhere sends the ritual back to Review',
        (tester) async {
      await _insertTodo(db, 't1');
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: ['t1']);

      final (widget, container) = _app(db);
      try {
        await tester.pumpWidget(widget);
        await _settle(tester);

        // The user chose a Disposition with a duration, and the ritual is on
        // its last step.
        final notifier = container.read(eveningShutdownProvider.notifier);
        notifier.rolloverTask('t1', loggedMinutes: 30);
        notifier.goToStep(kShutdownCloseDayStep);
        await _settle(tester);

        expect(find.text('Close Day'), findsOneWidget,
            reason: 'the Close Day button is shown');

        // The session closes on another device while the ritual is open.
        await db.focusSessionDao.closeSession(sessionId: sessionId);

        await tester.tap(find.text('Close Day'));
        await _settle(tester);

        expect(find.textContaining('closed elsewhere'), findsOneWidget,
            reason: 'the user is told the review was not saved');
        expect(find.text('Review again'), findsOneWidget,
            reason: 'the button offers to make the choices again');

        await tester.tap(find.text('Review again'));
        await _settle(tester);

        expect(find.text('Review Your Day'), findsOneWidget,
            reason: 'the ritual is back on the Review step');
        expect(container.read(eveningShutdownProvider).currentStep,
            kShutdownReviewStep);
        expect(container.read(eveningShutdownProvider).heldLoggedMinutesByOutcomeId,
            {'t1': 30},
            reason: 'the minutes the user typed are still held');

        // The ritual asks again, and there is still no session to write to:
        // the day ends, and the minutes that had nowhere to go are named.
        notifier.goToStep(kShutdownCloseDayStep);
        await _settle(tester);

        await tester.tap(find.text('Close Day'));
        await _settle(tester);

        expect(find.textContaining('The time for'), findsOneWidget,
            reason: 'the minutes that had nowhere to go are named');
        expect(find.textContaining('Task t1'), findsOneWidget,
            reason: 'the user knows the Outcome by its name');
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('shutdown_ritual_completed_date'), isNotNull,
            reason: 'the day ends: there is nothing left that could be '
                'written');
        expect(container.read(eveningShutdownProvider).heldLoggedMinutesByOutcomeId,
            isEmpty,
            reason: 'the minutes were dropped with the review they went with');
      } finally {
        await _dispose(tester, container);
      }
    });

    testWidgets(
        'a session that changed under the ritual sends the ritual back to '
        'Review', (tester) async {
      await _insertTodo(db, 't1');
      final first = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: ['t1']);

      final (widget, container) = _app(db);
      try {
        await tester.pumpWidget(widget);
        await _settle(tester);

        final notifier = container.read(eveningShutdownProvider.notifier);
        // The cards are read from the session the ritual is about, so the
        // close can tell that a different session is open by the time it runs.
        await notifier.loadUnfinishedSnapshot();
        notifier.rolloverTask('t1', loggedMinutes: 30);
        notifier.goToStep(kShutdownCloseDayStep);
        await _settle(tester);

        // Another session is open in place of the one the ritual reviewed.
        await db.focusSessionDao.closeSession(sessionId: first);
        await db.focusSessionDao.openSession(userId: _userId, taskIds: ['t1']);

        await tester.tap(find.text('Close Day'));
        await _settle(tester);

        expect(find.textContaining('changed while you were reviewing'),
            findsOneWidget,
            reason: 'the user is told the review was not saved');
        expect(find.text('Review again'), findsOneWidget);

        await tester.tap(find.text('Review again'));
        await _settle(tester);

        expect(find.text('Review Your Day'), findsOneWidget,
            reason: 'the ritual is back on the Review step');
        expect(await db.focusSessionDao.getActiveSession(), isNotNull,
            reason: 'the replacement session is not closed on the user\'s '
                'behalf');
      } finally {
        await _dispose(tester, container);
      }
    });
  });
}
