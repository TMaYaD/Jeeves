/// Widget tests for the Close Day step's answer to a review that could not be
/// written.
///
/// The session the ritual is for was closed elsewhere: nothing can be written
/// to it and no retry can write it, so the Close Day screen offers the way
/// out instead of another close. A different session is open under the ritual:
/// the review was not written into it, so the screen offers to go back to
/// Review — the ritual must not be latched to Close Day, or the user is stuck
/// with a day that cannot be ended and choices that cannot be made.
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
import 'package:jeeves/screens/shutdown/shutdown_copy.dart';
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
        'a session closed elsewhere offers the way out and writes nothing',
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
        notifier.finishAnythingElseStep();
        notifier.goToStep(kShutdownCloseDayStep);
        await _settle(tester);

        expect(find.text('Close Day'), findsOneWidget,
            reason: 'the Close Day button is shown');

        // The session closes on another device while the ritual is open.
        await db.focusSessionDao.closeSession(sessionId: sessionId);

        await tester.tap(find.text('Close Day'));
        await _settle(tester);

        expect(find.text(shutdownSessionAlreadyClosedText), findsOneWidget,
            reason: 'the user is told the session had already closed');
        expect(find.text('Go to Now'), findsOneWidget,
            reason: 'the button offers the way out, not another close');
        expect(find.text('Close Day'), findsNothing,
            reason: 'no close is offered: none of them could be written');
        expect(await db.select(db.timeLogs).get(), isEmpty,
            reason: 'nothing was written into a session that was closed');
        expect(
          container.read(eveningShutdownProvider).heldLoggedMinutesByOutcomeId,
          {'t1': 30},
          reason: 'the minutes the user typed are still held, not lost',
        );

        await tester.tap(find.text('Go to Now'));
        await _settle(tester);

        expect(find.text('execution home'), findsOneWidget,
            reason: 'the ceremony is left for Now');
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
        notifier.finishAnythingElseStep();
        notifier.goToStep(kShutdownCloseDayStep);
        await _settle(tester);

        // Another session is open in place of the one the ritual reviewed,
        // and the performance follows it — a new session is a new
        // performance, so the ritual is for that one now.
        await db.focusSessionDao.closeSession(sessionId: first);
        await db.focusSessionDao.openSession(userId: _userId, taskIds: ['t1']);
        await notifier.markStarted();
        notifier.finishAnythingElseStep();
        notifier.goToStep(kShutdownCloseDayStep);
        await _settle(tester);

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
