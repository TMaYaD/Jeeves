/// Journey: Evening Shutdown asks "Did you work on anything else today?" once
/// the Plan is resolved, and the time the user states on an Outcome the Plan
/// never held is written at Close Day (#1349).
///
/// Real screen, real in-memory store; only the database provider is
/// overridden.
///
/// Per docs/TESTING.md the store is staged in `setUp` — one group per scenario
/// — and read inside a test body only through `tester.runAsync`.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Action;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/screens/shutdown/shutdown_ritual_screen.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';
const _nextStep = Key('shutdown_next_step');
const _question = 'Did you work on anything else today?';

/// Stages an Outcome with a current Action, so a stint has something to ride.
Future<void> _insertOutcome(
  GtdDatabase db,
  String id,
  String title,
) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title),
        intent: const Value('next'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  await seedCurrentAction(db,
      outcomeId: id, text: 'work on $title', userId: _userId);
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late String sessionId;
  late ProviderContainer container;

  /// Stages a session whose Plan is [planIds] alone; [offPlanIds] are
  /// Outcomes the Plan never held.
  void scenario(
    String name, {
    required List<String> planIds,
    required List<String> offPlanIds,
    required void Function() body,
  }) {
    group(name, () {
      setUp(() async {
        SharedPreferences.setMockInitialValues({});
        db = GtdDatabase(NativeDatabase.memory());
        for (final id in [...planIds, ...offPlanIds]) {
          await _insertOutcome(db, id, 'Outcome $id');
        }
        sessionId = await db.focusSessionDao
            .openSession(userId: _userId, taskIds: planIds);
      });
      tearDown(() async => db.close());
      body();
    });
  }

  /// Mounts the real ritual and crosses to "Resolve Unfinished".
  Future<void> mount(WidgetTester tester) async {
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
    ]);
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
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    await settleWithRealAsync(tester);
    await tester.tap(find.byKey(_nextStep));
    await settleWithRealAsync(tester);
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.runAsync(() async => container.dispose());
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// Resolves the Plan Outcome, which empties the resolve list and brings the
  /// question up.
  Future<void> resolveThePlan(WidgetTester tester) async {
    final choice = find.text('Return to Next');
    await tester.ensureVisible(choice);
    await tester.pumpAndSettle();
    await tester.tap(choice);
    await settleWithRealAsync(tester);
  }

  /// Picks [outcomeId] in the picker and logs [minutes] on it.
  Future<void> logTime(
    WidgetTester tester,
    String outcomeId,
    String minutes,
  ) async {
    await tester.tap(find.byKey(const Key('anything_else_step_log_time')));
    await settleWithRealAsync(tester);
    await tester.enterText(
        find.byKey(const Key('outcome_picker_search')), outcomeId);
    await settleWithRealAsync(tester);
    await tester.tap(find.byKey(Key('outcome_match_$outcomeId')));
    await settleWithRealAsync(tester);
    await tester.enterText(find.byKey(const Key('logged_time_field')), minutes);
    await tester.pump();
    final button = find.byKey(const Key('logged_time_sheet_log_time'));
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await settleWithRealAsync(tester);
  }

  /// The stints on the Outcomes, read through the store.
  Future<List<TimeLog>> logs(WidgetTester tester) async {
    final rows = await tester.runAsync(() => db.select(db.timeLogs).get());
    return rows ?? [];
  }

  /// The Dispositions the closed session left behind, read through the store.
  Future<List<FocusSessionDisposition>> dispositions(
      WidgetTester tester) async {
    final rows = await tester.runAsync(
        () => db.select(db.focusSessionDispositions).get());
    return rows ?? [];
  }

  scenario('one Outcome worked on outside the Plan',
      planIds: ['A'], offPlanIds: ['X'], body: () {
    testWidgets('the question shows after the Plan is resolved, and the time '
        'stated on X is written at Close Day', (tester) async {
      await mount(tester);
      try {
        await resolveThePlan(tester);

        expect(find.text(_question), findsOneWidget);

        await logTime(tester, 'X', '30');
        expect(find.text(_question), findsOneWidget,
            reason: 'the question stays up, so more can be added');
        expect(find.text('30m'), findsOneWidget);

        // Nothing is written before Close Day.
        expect(await logs(tester), isEmpty);

        await tester.tap(find.byKey(const Key('anything_else_step_no')));
        await settleWithRealAsync(tester);

        expect(find.text('Close Day'), findsWidgets);
        await tester.pump(const Duration(seconds: 2));
        await tester.tap(find.text('Close Day'));
        await settleWithRealAsync(tester);

        final rows = await logs(tester);
        expect(rows, hasLength(1));
        final log = rows.single;
        expect(log.endedAt, isNotNull, reason: 'the stint is written closed');
        expect(log.focusSessionId, sessionId,
            reason: 'the stint belongs to the session that was running');
        expect(log.taskId, 'X');

        final started = DateTime.parse(log.startedAt);
        final ended = DateTime.parse(log.endedAt!);
        expect(ended.difference(started).inMinutes, 30,
            reason: 'the stint is exactly as long as the user typed');

        // The stint rides X's current Action.
        final actionRows = await tester.runAsync(() => db.customSelect(
              'SELECT id FROM actions WHERE outcome_id = ?',
              variables: [Variable<String>('X')],
            ).get());
        expect(log.actionId, actionRows!.single.read<String>('id'));

        // X keeps a 'leave' Disposition and never joins the Plan.
        final written = await dispositions(tester);
        expect(written.map((d) => d.disposition), ['leave']);
        expect(written.single.taskId, 'X');
        final planRows = await tester.runAsync(() => db.customSelect(
              'SELECT task_id FROM focus_session_tasks WHERE focus_session_id = ?',
              variables: [Variable<String>(sessionId)],
            ).get());
        expect(planRows!.map((r) => r.read<String>('task_id')), ['A'],
            reason: 'the Plan never grows from an off-Plan stint');
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('two Outcomes worked on outside the Plan',
      planIds: ['A'], offPlanIds: ['X', 'Y'], body: () {
    testWidgets('each entry is written on its own Outcome', (tester) async {
      await mount(tester);
      try {
        await resolveThePlan(tester);

        await logTime(tester, 'X', '30');
        await logTime(tester, 'Y', '15');
        expect(find.text('30m'), findsOneWidget);
        expect(find.text('15m'), findsOneWidget);

        await tester.tap(find.byKey(const Key('anything_else_step_no')));
        await settleWithRealAsync(tester);
        await tester.pump(const Duration(seconds: 2));
        await tester.tap(find.text('Close Day'));
        await settleWithRealAsync(tester);

        final rows = await logs(tester);
        expect(rows, hasLength(2));
        final byOutcome = {for (final row in rows) row.taskId: row};
        expect(byOutcome.keys, {'X', 'Y'});
        expect(
          DateTime.parse(byOutcome['X']!.endedAt!)
              .difference(DateTime.parse(byOutcome['X']!.startedAt))
              .inMinutes,
          30,
        );
        expect(
          DateTime.parse(byOutcome['Y']!.endedAt!)
              .difference(DateTime.parse(byOutcome['Y']!.startedAt))
              .inMinutes,
          15,
        );

        final written = await dispositions(tester);
        expect(written.map((d) => d.taskId).toSet(), {'X', 'Y'});
        expect(written.map((d) => d.disposition), everyElement('leave'));
      } finally {
        await unmount(tester);
      }
    });
  });
}
