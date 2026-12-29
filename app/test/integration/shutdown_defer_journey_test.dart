/// Journey: Evening Shutdown's Defer, end to end over a real store (issue
/// #1235).
///
/// On the Resolve Unfinished card, **Defer** opens the same chooser the
/// re-clarify prompt opens: a **Time context** on the Outcome's current
/// Action, or **Someday/Maybe**. The time is held in memory until Close Day
/// and written there, in the same transaction as the Disposition.
///
/// The journey runs on the real screen against a real in-memory database, so
/// every assertion is a statement about the rows the app reads.
///
/// The clock is fixed: Monday 23 November 2026, so the time the user picks —
/// Thursday — is a day away, and moving the clock to Thursday is what brings
/// the Outcome back.
@TestOn('!browser')
library;

import 'dart:async';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Action;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/daos/tag_dao.dart' show sublistTagType;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/evening_shutdown_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/providers/time_context_provider.dart';
import 'package:jeeves/providers/time_gate_provider.dart';
import 'package:jeeves/screens/shutdown/shutdown_ritual_screen.dart';
import 'package:jeeves/services/clarification_service.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/outcome_review_card.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// A clarification service whose Action lookup fails, so the card's failure
/// path can be driven for real: the lookup is the one thing that decides
/// whether there is a Time context to offer.
class _FailingActionLookupService extends DaoClarificationService {
  _FailingActionLookupService(super.db);

  @override
  Future<Action?> getCurrentAction(String id) async =>
      throw StateError('the Action lookup failed');
}

/// A clarification service whose Action lookup waits to be let through, so
/// the lookup can be held open while the user navigates away from the card
/// it belongs to.
class _BlockingActionLookupService extends DaoClarificationService {
  _BlockingActionLookupService(super.db);

  final _gate = Completer<void>();

  @override
  Future<Action?> getCurrentAction(String id) async {
    await _gate.future;
    return super.getCurrentAction(id);
  }

  /// Lets the held lookup through.
  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }
}

/// The Outcomes on the session's Plan, in the order the card shows them.
const _first = 'first';
const _second = 'second';
const _third = 'third';

/// An Outcome on Next that is **not** in the session: the control the list
/// checks read against, because the rolled-over one cannot be — being
/// preselected takes it out of Up Next.
const _control = 'control';

/// Monday 23 November 2026, 20:00 — the day the session starts and closes.
final _monday = DateTime(2026, 11, 23, 20);

/// Thursday 26 November 2026, 09:00 — the day the deferred time opens.
final _thursday = DateTime(2026, 11, 26, 9);

const _nextStep = Key('shutdown_next_step');
const _back = Key('shutdown_back');

/// The ids a stream provider currently holds, read with a listener open so the
/// stream keeps running (docs/TESTING.md § Frontend).
///
/// [done] is the content the caller waits for — the **settled** content, as in
/// "the list holds this Outcome and not that one". When it is given and never
/// arrives, the read fails: a list that never loaded has no ids, and an
/// absence check on an empty list passes without ever having looked at
/// anything.
Future<Set<String>> _idsOf(
  ProviderContainer c,
  StreamProvider<List<Todo>> provider, {
  bool Function(Set<String> ids)? done,
}) async {
  final sub = c.listen(provider, (_, _) {});
  try {
    for (var i = 0; i < 200; i++) {
      final value = sub.read();
      if (value.hasValue) {
        final ids = {for (final t in value.value!) t.id};
        // A stream provider keeps its last value, so "has a value" is not
        // "has the value we are waiting for": wait for the content.
        if (done == null || done(ids)) return ids;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final value = sub.read();
    if (value.hasValue) {
      final ids = {for (final t in value.value!) t.id};
      if (done == null || done(ids)) return ids;
    }
    if (done != null) {
      fail('The list did not reach the awaited content before the timeout.');
    }
    return <String>{};
  } finally {
    sub.close();
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late String sessionId;
  late ProviderContainer container;
  late DateTime clock;

  /// The service whose Action lookup is held open, when the test asked for
  /// one.
  _BlockingActionLookupService? blockingService;

  /// Stages the Outcomes and opens the session over [planIds].
  ///
  /// [withoutCurrentAction] names Outcomes that are given no current Action,
  /// [offPlan] names Outcomes that are on Next but were never in the session,
  /// and [maybeIntent] names Outcomes the user left on Someday/Maybe and then
  /// put on the Plan by hand.
  ///
  /// With [failingActionLookup], the card's Action lookup fails, so the path
  /// that has no chooser to open can be driven. With [blockingActionLookup],
  /// the lookup waits to be let through, so it can be held open while the
  /// user navigates.
  Future<void> stage(
    List<String> planIds, {
    List<String> withoutCurrentAction = const [],
    List<String> offPlan = const [],
    List<String> maybeIntent = const [],
    bool failingActionLookup = false,
    bool blockingActionLookup = false,
  }) async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    clock = _monday;

    for (final id in [...planIds, ...offPlan]) {
      await db.todoDao.insertOutcome(
        id: id,
        title: 'Outcome $id',
        userId: _userId,
        now: _monday,
      );
      if (withoutCurrentAction.contains(id)) continue;
      await db.actionDao.setCurrentAction(
        id,
        'the next move for $id',
        now: _monday,
      );
    }

    for (final id in maybeIntent) {
      await db.customUpdate(
        'UPDATE todos SET intent = ? WHERE id = ?',
        variables: [Variable('maybe'), Variable(id)],
        updates: {db.todos},
      );
    }

    // The session starts on the journey's Monday, so the day Evening
    // Shutdown closes is pinned too.
    sessionId = await db.focusSessionDao.openSession(
      userId: _userId,
      taskIds: planIds,
      now: _monday,
    );

    final _BlockingActionLookupService? blocking =
        blockingActionLookup ? _BlockingActionLookupService(db) : null;
    blockingService = blocking;

    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWith((ref) => () => clock),
      notificationServiceProvider
          .overrideWithValue(StubNotificationService()),
      if (failingActionLookup)
        clarificationServiceProvider
            .overrideWithValue(_FailingActionLookupService(db)),
      if (blocking != null)
        clarificationServiceProvider.overrideWithValue(blocking),
    ]);
  }

  /// Mounts the real ritual and crosses to "Resolve Unfinished" with the
  /// footer's Next button.
  Future<void> mount(WidgetTester tester) async {
    final router = GoRouter(
      initialLocation: '/shutdown',
      routes: [
        GoRoute(
          path: '/shutdown',
          builder: (_, _) => const ShutdownRitualScreen(),
        ),
        GoRoute(
          path: '/focus',
          builder: (_, _) => const Scaffold(body: Text('execution home')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    await settleWithRealAsync(tester);
    await tester.tap(find.byKey(_nextStep));
    await settleWithRealAsync(tester);
  }

  /// Takes the tree and the container down, inside the test body: the
  /// shutdown rule arms a timer, and Flutter checks for pending timers before
  /// `tearDown` runs.
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      container.dispose();
      await pumpEventQueue();
    });
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// Taps a label on the Resolve Unfinished card.
  ///
  /// The card is taller than the test surface, so the target is scrolled into
  /// view first.
  Future<void> tapCard(WidgetTester tester, String label) async {
    final finder = find.text(label);
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await settleWithRealAsync(tester);
  }

  /// Scrolls the card back to its top.
  ///
  /// The card is a list, so the Outcome's title and Action are only built
  /// while they are on screen. Tapping a button near the bottom leaves the
  /// list scrolled down, and the header is brought back into view before it
  /// is read.
  Future<void> scrollCardToTop(WidgetTester tester) async {
    final scrollable = find
        .descendant(
          of: find.byType(OutcomeReviewCard),
          matching: find.byType(Scrollable),
        )
        // The card's own list, not the text field's: the list is the
        // ancestor, so it comes first.
        .first;
    tester.state<ScrollableState>(scrollable).position.jumpTo(0);
    await settleWithRealAsync(tester);
  }

  /// Taps a row of the Defer chooser.
  Future<void> tapChooser(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await settleWithRealAsync(tester);
  }

  /// Picks Thursday in the time sheet and saves it.
  Future<void> pickThursday(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('time_context_day_4')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('time_context_save')));
    await settleWithRealAsync(tester);
  }

  /// Whether the resolution button with [label] shows as previously
  /// selected: the thicker, tinted border is how the card says so.
  bool isPreviouslySelected(WidgetTester tester, String label) {
    final container = tester.widget<Container>(
      find
          .ancestor(of: find.text(label), matching: find.byType(Container))
          .first,
    );
    final decoration = container.decoration as BoxDecoration;
    final border = decoration.border! as Border;
    return border.top.color != Colors.transparent;
  }

  /// Whether the resolution button with [label] takes a tap. A button that
  /// takes no tap is disabled: another resolution is under way.
  bool takesTap(WidgetTester tester, String label) {
    final wells = find
        .ancestor(of: find.text(label), matching: find.byType(InkWell))
        .evaluate()
        .map((element) => element.widget as InkWell)
        .toList();
    expect(wells, hasLength(1), reason: 'One button carries the label "$label"');
    return wells.single.onTap != null;
  }

  /// The Disposition the closed session recorded for [outcomeId].
  Future<String?> disposition(WidgetTester tester, String outcomeId) async {
    final rows = await tester.runAsync(() => db.customSelect(
          'SELECT disposition FROM focus_session_tasks '
          'WHERE focus_session_id = ? AND task_id = ?',
          variables: [
            Variable<String>(sessionId),
            Variable<String>(outcomeId),
          ],
        ).get());
    return rows!.single.read<String?>('disposition');
  }

  /// The current Action of [outcomeId].
  Future<Action?> currentAction(WidgetTester tester, String outcomeId) async {
    final action = await tester
        .runAsync<Action?>(() => db.actionDao.getCurrentAction(outcomeId));
    return action;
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

  /// Closes the day.
  Future<void> closeDay(WidgetTester tester) async {
    expect(container.read(eveningShutdownProvider).currentStep, 2);
    await answerNoOnTheQuestion(tester);
    // The button fades in after the moon-rise animation.
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('Close Day'));
    await settleWithRealAsync(tester);
  }

  /// The ids [provider] holds once the list has settled.
  ///
  /// The Next list and Up Next are fed by two watches: the Outcomes on Next,
  /// and the Time contexts that hide them. Close Day writes both at once — the
  /// Outcome's Intent and the time on its Action — and the two arrive in
  /// their own time, so a list can hold the deferred Outcome for one emission
  /// before the time that hides it has arrived. The list is therefore read
  /// once it has settled: the control is on it, and the deferred Outcome is
  /// not.
  ///
  /// A list that never settles is a failure, not a pass: the wait ends in
  /// "the list did not reach the awaited content", which says the Outcome was
  /// never hidden.
  Future<Set<String>?> settledIds(
    WidgetTester tester,
    StreamProvider<List<Todo>> provider,
  ) =>
      tester.runAsync(
        () => _idsOf(container, provider,
            done: (ids) => ids.contains(_control) && !ids.contains(_first)),
      );

  group('Defer on Resolve Unfinished', () {
    setUp(() => stage([_first, _second, _third], offPlan: [_control]));
    tearDown(() async => db.close());

    testWidgets(
        'all three choices reach Close Day: the time is written there, the '
        'Someday/Maybe Intent changes there, and the rolled-over Outcome is '
        'the only one preselected', (tester) async {
      try {
        await mount(tester);

        // The first Outcome: Defer → Set a Time context → Thursday.
        await tapCard(tester, 'Defer');
        await tapChooser(tester, 'defer_chooser_time_context');
        await pickThursday(tester);

        // The second: Defer → Someday/Maybe.
        await tapCard(tester, 'Defer');
        await tapChooser(tester, 'defer_chooser_someday');

        // The third: Roll Over to Tomorrow.
        await tapCard(tester, 'Roll Over to Tomorrow');

        // Before Close Day nothing has been written: the time is held, and
        // no Intent has changed.
        expect((await currentAction(tester, _first))!.timeContext, isNull);
        for (final id in [_first, _second, _third]) {
          final row = await tester.runAsync(() => db.todoDao.getTodo(id));
          expect(row!.intent, 'next');
        }

        await closeDay(tester);

        // The first: still on Next, with the time on the same Action.
        final first = await currentAction(tester, _first);
        expect(first!.actionText, 'the next move for $_first');
        expect(first.timeContext, '{"days":[4]}');
        expect((await tester.runAsync(() => db.todoDao.getTodo(_first)))!.intent,
            'next');
        expect(await disposition(tester, _first), 'leave');

        // The second: Someday/Maybe.
        expect((await tester.runAsync(() => db.todoDao.getTodo(_second)))!.intent,
            'maybe');
        expect(await disposition(tester, _second), 'maybe');

        // The third: the only one preselected in the next plan.
        final rolloverIds =
            await tester.runAsync(db.focusSessionDao.getLastClosedSessionRolloverTaskIds);
        expect(rolloverIds, unorderedEquals([_third]));

        // The Outcome deferred to a time stays on Next, but its time is not
        // open until Thursday, so it is off the Next List and off Up Next.
        final nextIds = await settledIds(tester, nextProvider);
        expect(nextIds, contains(_control));
        expect(nextIds, isNot(contains(_first)));
        final upNextIds =
            await settledIds(tester, nextForFocusSessionPlanningProvider);
        expect(upNextIds, contains(_control));
        expect(upNextIds, isNot(contains(_first)));

        // On Thursday its time opens and it is back.
        clock = _thursday;
        container.invalidate(timeContextBoundaryTickProvider);
        container.invalidate(timeGateProvider);
        final backIds = await tester.runAsync(
          () => _idsOf(container, nextProvider,
              done: (ids) => ids.contains(_first)),
        );
        expect(backIds, contains(_first));
        final backUpNextIds = await tester.runAsync(
          () => _idsOf(container, nextForFocusSessionPlanningProvider,
              done: (ids) => ids.contains(_first)),
        );
        expect(backUpNextIds, contains(_first));
      } finally {
        await unmount(tester);
      }
    });

    testWidgets('backing out of either sheet leaves the card as it was',
        (tester) async {
      try {
        await mount(tester);

        // Dismiss the chooser.
        await tapCard(tester, 'Defer');
        await tester.tapAt(const Offset(10, 10));
        await settleWithRealAsync(tester);

        await scrollCardToTop(tester);
        expect(find.text('the next move for $_first'), findsOneWidget);
        expect(container.read(eveningShutdownProvider).dispositions, isEmpty);
        expect(container.read(eveningShutdownProvider).deferredTimes, isEmpty);
        expect((await currentAction(tester, _first))!.timeContext, isNull);

        // Open it again and dismiss the time sheet.
        await tapCard(tester, 'Defer');
        await tapChooser(tester, 'defer_chooser_time_context');
        await tester.tapAt(const Offset(10, 10));
        await settleWithRealAsync(tester);

        await scrollCardToTop(tester);
        expect(find.text('the next move for $_first'), findsOneWidget);
        expect(container.read(eveningShutdownProvider).dispositions, isEmpty);
        expect(container.read(eveningShutdownProvider).deferredTimes, isEmpty);
        expect((await currentAction(tester, _first))!.timeContext, isNull);
      } finally {
        await unmount(tester);
      }
    });

    testWidgets('the other resolutions take no tap while a Defer is under '
        'way', (tester) async {
      try {
        await mount(tester);

        expect(takesTap(tester, 'Roll Over to Tomorrow'), isTrue);
        expect(takesTap(tester, 'Return to Next'), isTrue);

        await tapCard(tester, 'Defer');

        // The chooser is open, so a resolution is under way. A second one
        // joining it would advance the card twice and skip the next Outcome
        // without a Disposition.
        expect(takesTap(tester, 'Roll Over to Tomorrow'), isFalse);
        expect(takesTap(tester, 'Return to Next'), isFalse);

        // Backing out ends the resolution, and the buttons come back.
        await tester.tapAt(const Offset(10, 10));
        await settleWithRealAsync(tester);
        expect(takesTap(tester, 'Roll Over to Tomorrow'), isTrue);
        expect(takesTap(tester, 'Return to Next'), isTrue);
      } finally {
        await unmount(tester);
      }
    });
  });

  group('The card moves on while a resolution is under way', () {
    setUp(() => stage([_first, _second, _third]));
    tearDown(() async => db.close());

    testWidgets('a tap that lands before the card is rebuilt takes no effect',
        (tester) async {
      try {
        await mount(tester);

        // The card is taller than the test surface, so the target is
        // scrolled into view first.
        final rollOver = find.text('Roll Over to Tomorrow');
        await tester.ensureVisible(rollOver);
        await tester.pumpAndSettle();

        // Two taps on the same card, with no frame in between: the second
        // lands on the button the first one is about to replace.
        await tester.tap(rollOver);
        await tester.tap(rollOver);

        await settleWithRealAsync(tester);

        // The cursor is on the second Outcome. A second resolution on the
        // first card would have advanced it again and skipped the second
        // Outcome, which would get no Disposition at all.
        expect(find.text('the next move for $_second'), findsOneWidget);
        expect(container.read(eveningShutdownProvider).dispositions,
            {_first: 'rollover'});
      } finally {
        await unmount(tester);
      }
    });

  });

  group('Back while the Action is being looked up', () {
    setUp(() => stage([_first, _second, _third], blockingActionLookup: true));
    tearDown(() async => db.close());

    testWidgets('Back while the Action is being looked up ends the Defer',
        (tester) async {
      try {
        await mount(tester);

        // Resolve the first Outcome, so Back has somewhere to go.
        await tapCard(tester, 'Roll Over to Tomorrow');

        // The Defer's Action lookup waits to be let through.
        await tapCard(tester, 'Defer');

        // The user goes back while the lookup is in flight.
        await tester.tap(find.byKey(_back));
        await settleWithRealAsync(tester);
        expect(find.text('the next move for $_first'), findsOneWidget);

        blockingService!.release();
        await settleWithRealAsync(tester);

        // The lookup came back for an Outcome the cursor has left, so the
        // chooser never opens and nothing is chosen.
        expect(find.text('Set a Time context'), findsNothing);
        expect(find.text('Someday/Maybe'), findsNothing);
        expect(container.read(eveningShutdownProvider).deferredTimes, isEmpty);
        expect(container.read(eveningShutdownProvider).dispositions,
            {_first: 'rollover'});
      } finally {
        await unmount(tester);
      }
    });
  });

  group('Deferring a Someday/Maybe Outcome to a time', () {
    setUp(() => stage([_first], offPlan: [_control], maybeIntent: [_first]));
    tearDown(() async => db.close());

    testWidgets('the time brings it back to Next, and it stays off the Next '
        'List until the time opens', (tester) async {
      try {
        await mount(tester);

        await tapCard(tester, 'Defer');
        await tapChooser(tester, 'defer_chooser_time_context');
        await pickThursday(tester);

        // Before Close Day nothing is written: the time is held in memory.
        expect((await currentAction(tester, _first))!.timeContext, isNull);
        expect((await tester.runAsync(() => db.todoDao.getTodo(_first)))!.intent,
            'maybe');

        await closeDay(tester);

        // Close Day: the time is written, and the Outcome is on Next, where
        // the time holds it back.
        expect((await currentAction(tester, _first))!.timeContext,
            '{"days":[4]}');
        expect((await tester.runAsync(() => db.todoDao.getTodo(_first)))!.intent,
            'next');
        expect(await disposition(tester, _first), 'leave');

        final nextIds = await settledIds(tester, nextProvider);
        expect(nextIds, contains(_control));
        expect(nextIds, isNot(contains(_first)));

        // On Thursday its time opens and it is back.
        clock = _thursday;
        container.invalidate(timeContextBoundaryTickProvider);
        container.invalidate(timeGateProvider);
        final backIds = await tester.runAsync(
          () => _idsOf(container, nextProvider,
              done: (ids) => ids.contains(_first)),
        );
        expect(backIds, contains(_first));
      } finally {
        await unmount(tester);
      }
    });
  });

  group('When the Action cannot be loaded', () {
    setUp(() => stage([_first], failingActionLookup: true));
    tearDown(() async => db.close());

    testWidgets('the card says so and opens no chooser', (tester) async {
      try {
        await mount(tester);

        await tapCard(tester, 'Defer');

        expect(find.text('Set a Time context'), findsNothing);
        expect(find.text('Someday/Maybe'), findsNothing);
        expect(find.text("This Outcome's Action could not be loaded."),
            findsOneWidget);

        // The card is still there, and nothing was chosen.
        await scrollCardToTop(tester);
        expect(find.text('the next move for $_first'), findsOneWidget);
        expect(container.read(eveningShutdownProvider).dispositions, isEmpty);
        expect(container.read(eveningShutdownProvider).deferredTimes, isEmpty);
      } finally {
        await unmount(tester);
      }
    });
  });

  group('Going back and choosing again', () {
    setUp(() => stage([_first, _second]));
    tearDown(() async => db.close());

    /// Defers the first Outcome to Thursday, goes back to it, and chooses
    /// [choice] instead: the time is gone, and the Outcome takes the
    /// Disposition the new choice means.
    Future<void> changeYourMind(WidgetTester tester, String choice) async {
      await mount(tester);

      await tapCard(tester, 'Defer');
      await tapChooser(tester, 'defer_chooser_time_context');
      await pickThursday(tester);

      // Back returns to the card the time was chosen on.
      await tester.tap(find.byKey(_back));
      await settleWithRealAsync(tester);
      expect(find.text('the next move for $_first'), findsOneWidget);
      expect(isPreviouslySelected(tester, 'Defer'), isTrue,
          reason: 'Defer is the choice the user made');
      expect(isPreviouslySelected(tester, 'Return to Next'), isFalse);

      await tapCard(tester, choice);

      // Resolve the second Outcome, so the ritual reaches Close Day.
      await tapCard(tester, 'Return to Next');

      await closeDay(tester);
    }

    testWidgets('choosing Roll Over leaves no time behind', (tester) async {
      try {
        await changeYourMind(tester, 'Roll Over to Tomorrow');

        expect(await disposition(tester, _first), 'rollover');
        expect((await currentAction(tester, _first))!.timeContext, isNull);
      } finally {
        await unmount(tester);
      }
    });

    testWidgets('choosing Return to Next leaves no time behind',
        (tester) async {
      try {
        await changeYourMind(tester, 'Return to Next');

        expect(await disposition(tester, _first), 'leave');
        expect((await currentAction(tester, _first))!.timeContext, isNull);
      } finally {
        await unmount(tester);
      }
    });
  });

  group('Defer with no current Action', () {
    setUp(() => stage([_first], withoutCurrentAction: [_first]));
    tearDown(() async => db.close());

    testWidgets('only Someday/Maybe is on offer, and it sets the Intent at '
        'Close Day', (tester) async {
      try {
        await mount(tester);

        await tapCard(tester, 'Defer');
        expect(find.text('Set a Time context'), findsNothing);
        expect(find.text('Someday/Maybe'), findsOneWidget);

        await tapChooser(tester, 'defer_chooser_someday');
        await closeDay(tester);

        expect((await tester.runAsync(() => db.todoDao.getTodo(_first)))!.intent,
            'maybe');
        expect(await disposition(tester, _first), 'maybe');
      } finally {
        await unmount(tester);
      }
    });
  });

  group('Defer → Someday/Maybe with a Sublist (#1521)', () {
    setUp(() async {
      await stage([_first, _second]);
      await db.tagDao.upsertTag(
        const TagsCompanion(
          id: Value('sub-books'),
          name: Value('Books to read'),
          type: Value(sublistTagType),
          userId: Value(_userId),
        ),
      );
    });
    tearDown(() async => db.close());

    /// Defer → Someday/Maybe on the current card, up to the open chooser.
    Future<void> deferToSomeday(WidgetTester tester) async {
      await tapCard(tester, 'Defer');
      await tapChooser(tester, 'defer_chooser_someday');
      await drainRealAsync(tester);
      await tester.pumpAndSettle();
      expect(find.text('Move to Sublist'), findsOneWidget);
    }

    Future<String?> sublistOf(WidgetTester tester, String outcomeId) async {
      final links = await tester
          .runAsync(() => db.tagDao.sublistOfOutcomes({outcomeId}));
      return links![outcomeId];
    }

    testWidgets('the chosen Sublist is held until Close Day and written there',
        (tester) async {
      try {
        await mount(tester);

        await deferToSomeday(tester);
        await tester.tap(find.byKey(const Key('sublist_chooser_sub-books')));
        await settleWithRealAsync(tester);

        // The card moved on, and nothing is written yet.
        expect(find.text('the next move for $_second'), findsOneWidget);
        expect((await tester.runAsync(() => db.todoDao.getTodo(_first)))!.intent,
            'next');
        expect(await sublistOf(tester, _first), isNull);

        await tapCard(tester, 'Return to Next');
        await closeDay(tester);

        expect((await tester.runAsync(() => db.todoDao.getTodo(_first)))!.intent,
            'maybe');
        expect(await sublistOf(tester, _first), 'sub-books');
        expect(await disposition(tester, _first), 'maybe');
      } finally {
        await unmount(tester);
      }
    });

    testWidgets(
        'an Outcome completed before Close Day keeps the Sublist it had',
        (tester) async {
      try {
        await tester.runAsync(() async {
          await db.tagDao.upsertTag(
            const TagsCompanion(
              id: Value('sub-films'),
              name: Value('Films to watch'),
              type: Value(sublistTagType),
              userId: Value(_userId),
            ),
          );
          await db.tagDao.setSublistOfOutcome(_first, _userId, 'sub-films');
        });
        await mount(tester);

        await deferToSomeday(tester);
        await tester.tap(find.byKey(const Key('sublist_chooser_sub-books')));
        await settleWithRealAsync(tester);

        // Completed elsewhere while the choice is held.
        await tester.runAsync(() => db.todoDao.markDone(_first));
        await settleWithRealAsync(tester);
        await tapCard(tester, 'Return to Next');
        await closeDay(tester);

        expect(await sublistOf(tester, _first), 'sub-films');
        expect(await disposition(tester, _first), isNull);
        expect(
            (await tester.runAsync(() => db.todoDao.getTodo(_first)))!.intent,
            'next');
      } finally {
        await unmount(tester);
      }
    });

    testWidgets('dismissing the chooser holds nothing and keeps the card',
        (tester) async {
      try {
        await mount(tester);

        await deferToSomeday(tester);
        await tester.tapAt(const Offset(10, 10));
        await settleWithRealAsync(tester);

        expect(find.text('Move to Sublist'), findsNothing);
        expect(container.read(eveningShutdownProvider).dispositions, isEmpty);
        expect(takesTap(tester, 'Defer'), isTrue);
        await scrollCardToTop(tester);
        expect(find.text('the next move for $_first'), findsOneWidget);
      } finally {
        await unmount(tester);
      }
    });
  });
}
