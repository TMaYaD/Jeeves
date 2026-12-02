/// Widget tests for the ceremony back-navigation contract on Evening
/// Shutdown (issue #180, Gap 2). Shares the contract pinned in detail by
/// `focus_session_planning_back_test.dart`: system back mirrors the footer
/// Back affordance; when Back is unavailable it exits to the execution home
/// screen (`/focus`).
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
import 'package:jeeves/models/habit_progress.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/evening_shutdown_provider.dart';
import 'package:jeeves/providers/habit_progress_provider.dart';
import 'package:jeeves/screens/shutdown/shutdown_ritual_screen.dart';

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
    overrides: [databaseProvider.overrideWithValue(db), ...extraOverrides],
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

  group('Evening Shutdown — system back contract', () {
    late GtdDatabase db;

    setUp(() => db = GtdDatabase(NativeDatabase.memory()));
    tearDown(() async => db.close());

    testWidgets(
        'system back on Resolve Unfinished mid-list retreats the item '
        'cursor and stays on step 1', (tester) async {
      await _insertTodo(db, 't1');
      await _insertTodo(db, 't2');
      await db.focusSessionDao
          .openSession(userId: _userId, taskIds: ['t1', 't2']);

      final (widget, container) = _app(db);
      try {
        await tester.pumpWidget(widget);
        await _settle(tester);

        final notifier = container.read(eveningShutdownProvider.notifier);
        notifier.goToStep(1);
        await _settle(tester);
        expect(find.text('Return to Next'), findsOneWidget);
        expect(find.text('Move to Someday/Maybe'), findsOneWidget);
        notifier.nextUnfinishedTask();
        await tester.pumpAndSettle();

        expect(container.read(eveningShutdownProvider).unfinishedNav.index, 1);
        expect(
          container.read(eveningShutdownProvider).unfinishedNav.canGoBack,
          isTrue,
        );

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();

        final state = container.read(eveningShutdownProvider);
        expect(state.unfinishedNav.index, 0,
            reason:
                'system back retreats the per-item cursor like footer Back');
        expect(state.currentStep, 1,
            reason: 'no step change while the cursor can retreat');
        expect(find.byType(ShutdownRitualScreen), findsOneWidget);
      } finally {
        await _dispose(tester, container);
      }
    });

    testWidgets(
        'system back on the habit load-error screen at Review exits to the '
        'execution home instead of re-showing the error', (tester) async {
      await _insertTodo(db, 't1');
      await db.focusSessionDao.openSession(userId: _userId, taskIds: ['t1']);

      final (widget, container) = _app(db, extraOverrides: [
        habitHistoriesProvider
            .overrideWith((ref) => Stream<List<HabitHistory>>.error('boom')),
      ]);
      try {
        await tester.pumpWidget(widget);
        await _settle(tester);

        expect(find.byKey(const Key('shutdown_habit_load_error')),
            findsOneWidget);

        await tester.binding.handlePopRoute();
        await _settle(tester);

        expect(find.text('execution home'), findsOneWidget);
        expect(find.byKey(const Key('shutdown_habit_load_error')), findsNothing);
      } finally {
        await _dispose(tester, container);
      }
    });
  });
}
