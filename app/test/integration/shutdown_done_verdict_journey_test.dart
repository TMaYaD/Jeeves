/// Journey: Evening Shutdown's "Resolve Unfinished" step offers Done, which
/// floats the session screen's verdict sheet (#822). Real screen, real
/// in-memory store; only the database provider (and the person-tag list the
/// sheet's picker reads) is overridden.
///
/// Per docs/TESTING.md the store is staged in `setUp` — one group per scenario
/// — and read inside a test body only through `tester.runAsync`.
library;

import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/evening_shutdown_provider.dart';
import 'package:jeeves/providers/tags_provider.dart' show personTagsProvider;
import 'package:jeeves/screens/shutdown/shutdown_ritual_screen.dart';
import 'package:jeeves/widgets/next_action_dialog.dart';
import 'package:jeeves/widgets/reclarify_prompt_sheet.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';
const _nextStep = Key('shutdown_next_step');

Future<void> _insertOutcome(GtdDatabase db, String id) async {
  // UTC, so every timestamp in the store is spelled the same way and the
  // rows order by the instant they name.
  final now = DateTime.now().toUtc();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Outcome $id'),
        intent: const Value('next'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  await seedCurrentAction(db,
      outcomeId: id, text: 'work on $id', userId: _userId, createdAt: now);
}

/// Holds the first UPDATE of [holdTable] issued after [armed] is set until
/// [release] is called, so a test can carry on while the real write is
/// provably still pending. Everything else passes straight through to the real
/// in-memory store.
///
/// `todos` is the UPDATE that completes an Outcome; `actions` is the UPDATE
/// that completes the Action a Done writes its minutes on.
class _HoldCompletionWrite extends QueryInterceptor {
  bool armed = false;
  String holdTable = 'todos';
  final reached = Completer<void>();
  final _gate = Completer<void>();

  void release() => _gate.complete();

  Future<T> _maybeHold<T>(String statement, Future<T> Function() run) async {
    if (armed &&
        !reached.isCompleted &&
        statement.trimLeft().toUpperCase().startsWith('UPDATE') &&
        statement.contains(holdTable)) {
      reached.complete();
      await _gate.future;
    }
    return run();
  }

  @override
  Future<int> runUpdate(
          QueryExecutor executor, String statement, List<Object?> args) =>
      _maybeHold(statement, () => super.runUpdate(executor, statement, args));

  @override
  Future<void> runCustom(
          QueryExecutor executor, String statement, List<Object?> args) =>
      _maybeHold(statement, () => super.runCustom(executor, statement, args));
}

/// Queues an Action for the Outcome and gives it a named window that opens
/// only on [weekday].
Future<void> _stageQueuedActionWithWindow(
  GtdDatabase db, {
  required int weekday,
}) async {
  final windowId = await db.timeWindowDao.createTimeWindow(
    name: 'Office hours',
    hours: {weekday: (startMinute: 16 * 60, endMinute: 20 * 60)},
    userId: _userId,
  );
  await db.actionDao.addPlannedAction('only', 'Send the draft');
  final planned = await db.actionDao.getPlannedActions('only');
  await db.actionDao.setTimeWindow(planned.single.id, windowId);
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await settleWithRealAsync(tester);
}

/// The minutes the card's time field holds.
String _fieldText(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const Key('logged_time_field')))
    .controller!
    .text;

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late String sessionId;
  late ProviderContainer container;
  late _HoldCompletionWrite hold;

  /// Stages [ids] as the session Plan, all unengaged, in `setUp`.
  void scenario(
    String name,
    List<String> ids,
    void Function() body, {
    DateTime? clock,
    Future<void> Function(GtdDatabase db)? stage,
  }) {
    group(name, () {
      setUp(() async {
        SharedPreferences.setMockInitialValues({});
        hold = _HoldCompletionWrite();
        db = GtdDatabase(NativeDatabase.memory().interceptWith(hold));
        for (final id in ids) {
          await _insertOutcome(db, id);
        }
        await db.tagDao.upsertTag(TagsCompanion(
          id: const Value('alice'),
          name: const Value('Alice'),
          type: const Value('person'),
          userId: const Value(_userId),
        ));
        await stage?.call(db);
        sessionId = await db.focusSessionDao
            .openSession(userId: _userId, taskIds: ids, now: clock);
      });
      tearDown(() async => db.close());
      body();
    });
  }

  /// Mounts the real ritual and crosses to "Resolve Unfinished" with the
  /// footer's Next button.
  Future<void> mount(WidgetTester tester, {DateTime? clock}) async {
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      personTagsProvider.overrideWith(
        (ref) => Stream.value([
          Tag(id: 'alice', name: 'Alice', type: 'person', userId: _userId),
        ]),
      ),
      if (clock != null) clockProvider.overrideWithValue(() => clock),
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
        GoRoute(
          path: '/focus-session-planning',
          builder: (_, _) => const Scaffold(body: Text('planning')),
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
    // Disposing the container cancels the Drift streams it was watching, and
    // that leaves a pending timer: let it run before the test ends.
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// Answers "No" on the "Did you work on anything else today?" question.
  /// Nothing else was worked on, so the ritual goes on to Close Day.
  Future<void> answerNoOnTheQuestion(WidgetTester tester) async {
    final no = find.byKey(const Key('anything_else_step_no'));
    expect(no, findsOneWidget,
        reason: 'the question stands between Resolve Unfinished and Close Day');
    await tester.ensureVisible(no);
    await tester.tap(no);
    await settleWithRealAsync(tester, rounds: 2);
  }

  Future<void> closeDay(WidgetTester tester) async {
    expect(container.read(eveningShutdownProvider).currentStep, 2);
    await answerNoOnTheQuestion(tester);
    // The button fades in after the moon-rise animation.
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('Close Day'));
    await settleWithRealAsync(tester);
  }

  Future<String?> disposition(WidgetTester tester, String taskId) async {
    final rows = await tester.runAsync(() => db.customSelect(
          'SELECT disposition FROM focus_session_tasks '
          'WHERE focus_session_id = ? AND task_id = ?',
          variables: [Variable<String>(sessionId), Variable<String>(taskId)],
        ).get());
    return rows!.single.read<String?>('disposition');
  }

  Future<List<Map<String, Object?>>> actions(
      WidgetTester tester, String outcomeId) async {
    final rows = await tester.runAsync(() => db.customSelect(
          'SELECT role, text FROM actions WHERE outcome_id = ? '
          'ORDER BY created_at',
          variables: [Variable<String>(outcomeId)],
        ).get());
    return [
      for (final r in rows!)
        {
          'role': r.read<String>('role'),
          'text': r.read<String?>('text'),
        },
    ];
  }

  Future<Todo> todo(WidgetTester tester, String id) async =>
      (await tester.runAsync(() => db.todoDao.getTodo(id)))!;

  Future<void> openSheet(WidgetTester tester) async {
    await _tapVisible(tester, find.text('Done'));
    expect(find.text('Outcome achieved'), findsOneWidget);
    expect(find.text('More to do…'), findsOneWidget);
    expect(find.text('Waiting on someone…'), findsOneWidget);
    // The card behind the prompt also says "Defer" now, so the prompt's own
    // Defer is looked for inside the prompt.
    expect(
      find.descendant(
        of: find.byType(ReclarifyPromptSheet),
        matching: find.text('Defer'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Trash'), findsNothing);
  }

  scenario('Outcome achieved', ['finished', 'open'], () {
    testWidgets('records the Completion, groups it in the summary, and Close '
        'Day gives it no Disposition', (tester) async {
      await mount(tester);
      try {
        expect(find.text('Done'), findsOneWidget);
        expect(find.text('Roll Over to Tomorrow'), findsOneWidget);

        await openSheet(tester);
        await tester.tap(find.text('Outcome achieved'));
        await settleWithRealAsync(tester);

        final state = container.read(eveningShutdownProvider);
        expect(state.unfinishedNav.items!.map((t) => t.id), ['open']);
        expect(state.dispositions.containsKey('finished'), isFalse);
        expect((await todo(tester, 'finished')).doneAt, isNotNull);
        expect((await actions(tester, 'finished')).single['role'], 'done');

        // Back crosses to the summary, which groups the achieved task.
        await tester.tap(find.text('Back'));
        await settleWithRealAsync(tester);
        expect(container.read(eveningShutdownProvider).currentStep, 0);
        expect(find.text('COMPLETED TODAY (1)'), findsOneWidget);
        expect(find.text('Outcome finished'), findsOneWidget);

        await tester.tap(find.byKey(_nextStep));
        await settleWithRealAsync(tester);
        await _tapVisible(tester, find.text('Roll Over to Tomorrow'));
        await closeDay(tester);

        expect(await disposition(tester, 'open'), 'rollover');
        expect(await disposition(tester, 'finished'), isNull);
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('More to do…', ['only'], () {
    testWidgets('completes the Action, queues the typed one, and rolls over',
        (tester) async {
      await mount(tester);
      try {
        await openSheet(tester);
        await tester.tap(find.text('More to do…'));
        await settleWithRealAsync(tester);
        await tester.enterText(find.byType(TextField).last, 'send the draft');
        await tester.tap(find.text('Save'));
        await settleWithRealAsync(tester);

        final rows = await actions(tester, 'only');
        expect(rows.first['role'], 'done', reason: 'not superseded');
        expect(rows.last, {'role': 'current', 'text': 'send the draft'});
        final row = await todo(tester, 'only');
        expect(row.intent, 'next');
        expect(row.doneAt, isNull);

        // Only task: the ritual went straight to Close Day.
        await closeDay(tester);
        expect(await disposition(tester, 'only'), 'rollover');
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('Waiting on someone…', ['only'], () {
    testWidgets('tags the person, stays on Next, and leaves at close',
        (tester) async {
      await mount(tester);
      try {
        await openSheet(tester);
        await tester.tap(find.text('Waiting on someone…'));
        await settleWithRealAsync(tester);
        await tester.tap(find.text('Alice'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Done'));
        await settleWithRealAsync(tester);

        final tagIds = await tester
            .runAsync(() => db.todoDao.getPersonTagIdsForTodo('only'));
        expect(tagIds, contains('alice'));
        expect((await todo(tester, 'only')).intent, 'next');

        await closeDay(tester);
        expect(await disposition(tester, 'only'), 'leave');
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('Defer \u2192 Someday/Maybe', ['only'], () {
    testWidgets('moves to Someday and Close Day does not re-stamp it',
        (tester) async {
      await mount(tester);
      try {
        await openSheet(tester);
        await tester.tap(find.descendant(
          of: find.byType(ReclarifyPromptSheet),
          matching: find.text('Defer'),
        ));
        await settleWithRealAsync(tester);
        await tester.tap(find.byKey(const Key('defer_chooser_someday')));
        await settleWithRealAsync(tester);

        final before = await todo(tester, 'only');
        expect(before.intent, 'maybe');
        expect(before.lastClarifiedAt, isNotNull);

        await closeDay(tester);
        expect(await disposition(tester, 'only'), 'leave');
        final after = await todo(tester, 'only');
        expect(after.intent, 'maybe');
        expect(after.lastClarifiedAt, before.lastClarifiedAt);
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('Defer \u2192 Set a Time context', ['only'], () {
    testWidgets(
        'puts the time on the next Action, and leaves the work out of the '
        'next plan when the time does not open that day', (tester) async {
      // Monday 23 November 2026: the next plan is for Tuesday.
      await mount(tester, clock: DateTime(2026, 11, 23, 20));
      try {
        await openSheet(tester);

        await tester.tap(find.descendant(
          of: find.byType(ReclarifyPromptSheet),
          matching: find.text('Defer'),
        ));
        await settleWithRealAsync(tester);
        await tester.tap(find.byKey(const Key('defer_chooser_time_context')));
        await settleWithRealAsync(tester);

        // The next Action is named: a blank one cannot be saved here.
        await tester.enterText(
          find.descendant(
            of: find.byType(NextActionDialog),
            matching: find.byType(TextField),
          ),
          'Send the draft',
        );
        // The Save button follows the text, so let the dialog rebuild before
        // tapping it.
        await tester.pump();
        await tester.tap(find.text('Save'));
        await settleWithRealAsync(tester);

        // Thursday — the next plan is for Tuesday, so this work is left out.
        await tester.tap(find.byKey(const Key('time_context_day_4')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('time_context_save')));
        await settleWithRealAsync(tester);

        final after = await todo(tester, 'only');
        expect(after.intent, 'next');
        expect(after.lastClarifiedAt, isNotNull);
        final action = (await tester.runAsync(
            () => db.actionDao.getCurrentAction('only')))!;
        expect(action.actionText, 'Send the draft');
        expect(action.timeContext, '{"days":[4]}');

        await closeDay(tester);
        expect(await disposition(tester, 'only'), 'leave',
            reason: 'its time does not open on the day the next plan is for');
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('More to do\u2026 with a time', ['only'], () {
    testWidgets(
        'work whose time opens on the next plan\'s day carries over, and work '
        'whose time does not is left out', (tester) async {
      // Monday 23 November 2026: the next plan is for Tuesday.
      await mount(tester, clock: DateTime(2026, 11, 23, 20));
      try {
        await openSheet(tester);

        await tester.tap(find.text('More to do\u2026'));
        await settleWithRealAsync(tester);
        // The planned queue is offered, and its head is promoted.
        await tester.tap(find.text('Send the draft'));
        await settleWithRealAsync(tester);

        await closeDay(tester);
        expect(await disposition(tester, 'only'), 'leave',
            reason: 'its time does not open on the day the next plan is for');
      } finally {
        await unmount(tester);
      }
    });
  }, stage: (db) async {
    await _stageQueuedActionWithWindow(db, weekday: DateTime.wednesday);
  });

  scenario('More to do\u2026 with a time that opens tomorrow', ['only'], () {
    testWidgets('the work carries over', (tester) async {
      await mount(tester, clock: DateTime(2026, 11, 23, 20));
      try {
        await openSheet(tester);

        await tester.tap(find.text('More to do\u2026'));
        await settleWithRealAsync(tester);
        await tester.tap(find.text('Send the draft'));
        await settleWithRealAsync(tester);

        await closeDay(tester);
        expect(await disposition(tester, 'only'), 'rollover');
      } finally {
        await unmount(tester);
      }
    });
  }, stage: (db) async {
    await _stageQueuedActionWithWindow(db, weekday: DateTime.tuesday);
  });

  scenario('Dismissed sheet', ['only'], () {
    testWidgets('keeps the card and every choice; the Action stays done',
        (tester) async {
      await mount(tester);
      try {
        await openSheet(tester);

        // System back closes the sheet, not the ritual step.
        await tester.binding.handlePopRoute();
        await settleWithRealAsync(tester);

        expect(find.text('Outcome achieved'), findsNothing);
        final state = container.read(eveningShutdownProvider);
        expect(state.currentStep, 1);
        expect(state.unfinishedNav.items!.map((t) => t.id), ['only']);
        expect(state.dispositions, isEmpty);
        expect(find.text('Done'), findsOneWidget);
        expect(find.text('Roll Over to Tomorrow'), findsOneWidget);

        final row = await todo(tester, 'only');
        expect(row.doneAt, isNull);
        expect(row.lastClarifiedAt, isNull);
        expect((await actions(tester, 'only')).single['role'], 'done');
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('Sheet dismissed while the verdict write is pending', ['a', 'b'], () {
    testWidgets('the landed Completion still clears an earlier Roll Over',
        (tester) async {
      await mount(tester);
      try {
        // Roll Over a, move on to b, come Back to a: the Roll Over is held.
        await _tapVisible(tester, find.text('Roll Over to Tomorrow'));
        await settleWithRealAsync(tester);
        await tester.tap(find.text('Back'));
        await settleWithRealAsync(tester);
        expect(container.read(eveningShutdownProvider).dispositions['a'],
            'rollover');

        await openSheet(tester);
        // Hold the real Completion write at the store, then dismiss the sheet
        // while it is provably pending: dismissal precedes commit by construction.
        hold.armed = true;
        await tester.tap(find.text('Outcome achieved'));
        await tester.runAsync(() => hold.reached.future
            .timeout(const Duration(seconds: 10)));
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Outcome achieved'), findsNothing);
        // The store is not read here: the held write sits inside a transaction
        // that owns the connection, so a read would queue behind it. The gate
        // itself proves the write is uncommitted; the unchanged Roll Over below
        // proves the ritual has not been told about a verdict yet.
        expect(container.read(eveningShutdownProvider).dispositions['a'],
            'rollover');

        // Let the write land. The verdict must still reach the ritual state.
        hold.release();
        await settleWithRealAsync(tester);
        expect((await todo(tester, 'a')).doneAt, isNotNull);
        final state = container.read(eveningShutdownProvider);
        expect(state.dispositions.containsKey('a'), isFalse);
        expect(state.unfinishedNav.items!.map((t) => t.id), ['b']);

        // Finish the ritual: the achieved Outcome gets no Disposition row.
        await _tapVisible(tester, find.text('Roll Over to Tomorrow'));
        await closeDay(tester);
        expect(await disposition(tester, 'a'), isNull);
        expect(await disposition(tester, 'b'), 'rollover');
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('The cursor moves while the Done write is pending', ['b', 'a', 'c'],
      () {
    testWidgets(
        "the landed Completion leaves the next card's minutes alone",
        (tester) async {
      await mount(tester);
      try {
        // The user holds 15 minutes with B's Disposition.
        await _tapVisible(tester, find.byKey(const Key('logged_time_quick_15')));
        await _tapVisible(tester, find.text('Roll Over to Tomorrow'));
        await settleWithRealAsync(tester);
        expect(container.read(eveningShutdownProvider).unfinishedNav.current?.id,
            'a');

        // On A: type 40 minutes and press Done. The Completion write is held
        // open at the store, so the card on screen is A's while it is pending.
        await tester.ensureVisible(find.byKey(const Key('logged_time_field')));
        await tester.enterText(find.byKey(const Key('logged_time_field')), '40');
        hold.holdTable = 'actions';
        hold.armed = true;
        await _tapVisible(tester, find.text('Done'));
        await tester.runAsync(() =>
            hold.reached.future.timeout(const Duration(seconds: 10)));

        // The user presses Back while the write is under way: the cursor
        // lands on B, which shows the 15 minutes held with its Disposition.
        await tester.tap(find.text('Back'));
        await settleWithRealAsync(tester);
        expect(container.read(eveningShutdownProvider).unfinishedNav.current?.id,
            'b');
        expect(_fieldText(tester), '15',
            reason: "B's minutes are held with B's Disposition");

        // Let the write land. The card on screen keeps its minutes: the Done
        // wrote A's minutes, and B's are not its to take.
        hold.release();
        await settleWithRealAsync(tester);
        expect(_fieldText(tester), '15',
            reason: "the Done that landed wrote A's minutes, not B's");

        // The verdict sheet floats for A; dismiss it. B keeps its minutes.
        await tester.binding.handlePopRoute();
        await settleWithRealAsync(tester);
        expect(
          container
              .read(eveningShutdownProvider)
              .heldLoggedMinutesByOutcomeId['b'],
          15,
          reason: "B's minutes are held with the choice the user made for B",
        );
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('Single task achieved', ['only'], () {
    testWidgets('advances the ritual straight to Close Day', (tester) async {
      await mount(tester);
      try {
        await openSheet(tester);
        await tester.tap(find.text('Outcome achieved'));
        await settleWithRealAsync(tester);

        expect(container.read(eveningShutdownProvider).currentStep, 2);
        await closeDay(tester);
        expect(await disposition(tester, 'only'), isNull);
      } finally {
        await unmount(tester);
      }
    });
  });
}
