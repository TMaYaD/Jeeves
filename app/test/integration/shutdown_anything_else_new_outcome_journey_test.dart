/// Journey: the "anything else" question takes a title that names no Outcome,
/// and the work it describes becomes a real Outcome at Close Day (#1350).
///
/// Real screen, real in-memory store; only the database provider is
/// overridden.
///
/// Per docs/TESTING.md the store is staged in `setUp` and read inside a test
/// body only through `tester.runAsync`.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Action;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/current_location_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/screens/next/next_screen.dart';
import 'package:jeeves/screens/shutdown/shutdown_ritual_screen.dart';
import 'package:jeeves/widgets/outcome_peek_sheet.dart';

import '../helpers/fake_location_source.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';
const _nextStep = Key('shutdown_next_step');
const _question = 'Did you work on anything else today?';

/// The title the user types for work the day has no Outcome for.
const _typedTitle = 'Call the plumber';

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
  late FakeLocationSource location;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    location = FakeLocationSource();
    // The Plan holds A; X is an Outcome the Plan never held.
    await _insertOutcome(db, 'A', 'Outcome A');
    await _insertOutcome(db, 'X', 'Fix the bike');
    sessionId =
        await db.focusSessionDao.openSession(userId: _userId, taskIds: ['A']);
  });

  tearDown(() async {
    await location.dispose();
    await db.close();
  });

  /// Mounts the real ritual and crosses to "Resolve Unfinished".
  Future<void> mount(WidgetTester tester) async {
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      locationSourceProvider.overrideWithValue(location),
      // With no location, nothing is hidden by place.
      currentLocationProvider.overrideWith(
          () => FixedLocationNotifier(const LocationUnknown())),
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

  /// Types [minutes] into the open time sheet and logs them.
  Future<void> logMinutes(WidgetTester tester, String minutes) async {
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

  testWidgets('a title that names no Outcome becomes one at Close Day, and '
      'the time it took is written on it', (tester) async {
    await mount(tester);
    try {
      await resolveThePlan(tester);
      expect(find.text(_question), findsOneWidget);

      // The typed title is offered as a new Outcome.
      await tester.tap(find.byKey(const Key('anything_else_step_log_time')));
      await settleWithRealAsync(tester);
      await tester.enterText(
          find.byKey(const Key('outcome_picker_search')), _typedTitle);
      await settleWithRealAsync(tester);
      expect(find.byKey(const Key('outcome_picker_new')), findsOneWidget);
      expect(find.text('New Outcome "$_typedTitle"'), findsOneWidget);
      await tester.tap(find.byKey(const Key('outcome_picker_new')));
      await settleWithRealAsync(tester);

      // The time sheet names the work the time belongs to.
      expect(find.text(_typedTitle), findsWidgets);

      await logMinutes(tester, '45');
      expect(find.text('45m'), findsOneWidget,
          reason: 'the held entry shows the time the user stated');

      // An Outcome that already exists is offered before the new one, and
      // the user picks it rather than making a second.
      await tester.tap(find.byKey(const Key('anything_else_step_log_time')));
      await settleWithRealAsync(tester);
      await tester.enterText(
          find.byKey(const Key('outcome_picker_search')), 'fix');
      await settleWithRealAsync(tester);
      expect(find.byKey(Key('outcome_match_X')), findsOneWidget);
      expect(find.byKey(const Key('outcome_picker_new')), findsOneWidget);
      expect(
        tester.getTopLeft(find.byKey(Key('outcome_match_X'))).dy,
        lessThan(
            tester.getTopLeft(find.byKey(const Key('outcome_picker_new'))).dy),
        reason: 'the Outcome that exists is listed above the offer to make '
            'one',
      );
      await tester.tap(find.byKey(Key('outcome_match_X')));
      await settleWithRealAsync(tester);
      await logMinutes(tester, '30');
      expect(find.text('30m'), findsOneWidget);

      // Nothing is written before Close Day.
      expect(await logs(tester), isEmpty);

      await tester.tap(find.byKey(const Key('anything_else_step_no')));
      await settleWithRealAsync(tester);

      expect(find.text('Close Day'), findsWidgets);
      await tester.pump(const Duration(seconds: 2));
      await tester.tap(find.text('Close Day'));
      await settleWithRealAsync(tester);

      // The minutes were written, so nothing is named as not saved.
      expect(
        find.textContaining('was not saved'),
        findsNothing,
        reason: 'the time the user stated was written, so the close names '
            'nothing',
      );

      // The typed title is an Outcome now: on Next, with the time the user
      // stated written on it.
      final outcomes = await tester.runAsync(() => db.select(db.todos).get());
      final typed = (outcomes ?? []).where((t) => t.title == _typedTitle);
      expect(typed, hasLength(1), reason: 'one Outcome for the typed title');
      final typedOutcome = typed.single;
      expect(typedOutcome.intent, 'next');
      expect(typedOutcome.doneAt, isNull);

      // Its Capture was clarified: the title left the Inbox.
      final captures = await tester.runAsync(() => db.select(db.captures).get());
      final typedCapture =
          (captures ?? []).where((c) => c.title == _typedTitle);
      expect(typedCapture, hasLength(1));
      expect(typedCapture.single.clarifiedAt, isNotNull,
          reason: 'the Capture was clarified, not left in the Inbox');

      // Two stints: one on the new Outcome, one on the Outcome that existed.
      final rows = await logs(tester);
      expect(rows, hasLength(2));
      final minutesByOutcome = {
        for (final row in rows)
          row.taskId: DateTime.parse(row.endedAt!)
              .difference(DateTime.parse(row.startedAt))
              .inMinutes
      };
      expect(minutesByOutcome[typedOutcome.id], 45);
      expect(minutesByOutcome['X'], 30);
      for (final row in rows) {
        expect(row.endedAt, isNotNull, reason: 'the stint is written closed');
        expect(row.focusSessionId, sessionId,
            reason: 'the stint belongs to the session that was running');
      }

      // The new Outcome rides its own current Action.
      final actionRows = await tester.runAsync(() => db.customSelect(
            'SELECT id FROM actions WHERE outcome_id = ?',
            variables: [Variable<String>(typedOutcome.id)],
          ).get());
      expect(actionRows, hasLength(1));
      expect(
        rows.firstWhere((r) => r.taskId == typedOutcome.id).actionId,
        actionRows!.single.read<String>('id'),
      );

      // The new Outcome keeps a 'leave' Disposition and never joins the Plan.
      final written = await dispositions(tester);
      expect(written.map((d) => d.taskId).toSet(), {typedOutcome.id, 'X'});
      expect(written.map((d) => d.disposition), everyElement('leave'));
      final planRows = await tester.runAsync(() => db.customSelect(
            'SELECT task_id FROM focus_session_tasks WHERE focus_session_id = ?',
            variables: [Variable<String>(sessionId)],
          ).get());
      expect(planRows!.map((r) => r.read<String>('task_id')), ['A'],
          reason: 'the Plan never grows from an off-Plan stint');

      // Visible afterwards: the new Outcome is on Next, and it carries the
      // time the user stated.
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: NextScreen()),
      ));
      await settleWithRealAsync(tester);
      expect(find.text(_typedTitle), findsOneWidget);

      final todo =
          await tester.runAsync(() => db.todoDao.getTodo(typedOutcome.id));
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => OutcomePeekSheet.show(context, todo!),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await settleWithRealAsync(tester);

      expect(
        find.descendant(
          of: find.byType(OutcomePeekSheet),
          matching: find.text('45m'),
        ),
        findsOneWidget,
        reason: 'the peek sheet reads the logged time off the store',
      );
    } finally {
      await unmount(tester);
    }
  });
}
