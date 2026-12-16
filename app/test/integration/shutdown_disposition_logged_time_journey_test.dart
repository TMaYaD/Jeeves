/// Journey: Evening Shutdown's "Resolve Unfinished" step lets the user say
/// how long an Outcome took, by hand, with every Disposition but Done
/// (#1348).
///
/// Real screen, real in-memory store; only the database provider, the clock
/// and the notification service are overridden.
///
/// A duration typed with a Disposition is held in memory until Close Day and
/// written there, in the same transaction as the Disposition it belongs to.
/// Before Close Day the store says nothing about it: the time is the user's,
/// and it lands with the Disposition.
@TestOn('!browser')
library;

import 'dart:async';

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Action;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/evening_shutdown_provider.dart';
import 'package:jeeves/screens/shutdown/shutdown_ritual_screen.dart';
import 'package:jeeves/services/clarification_service.dart';
import 'package:jeeves/services/notification_service.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// The two Outcomes on the session's Plan.
const _first = 'first';
const _second = 'second';

const _nextStep = Key('shutdown_next_step');
const _back = Key('shutdown_back');
const _loggedTimeField = Key('logged_time_field');

/// Monday 23 November 2026, 20:00 — the day the session starts and closes.
final _monday = DateTime(2026, 11, 23, 20);

/// The production clarification service with the Done write parked on a gate,
/// so a test can leave the step while the write is under way.
///
/// A subclass rather than a fake: every other method on it is the production
/// one, so this cannot drift out of step with the interface.
class _GatedClarificationService extends DaoClarificationService {
  _GatedClarificationService(super.db);

  /// Completes when the test lets the write land. Null parks nothing.
  Completer<void>? gate;

  @override
  Future<void> completeCurrentAction(String id, {int? loggedMinutes}) async {
    final parked = gate;
    if (parked != null) await parked.future;
    await super.completeCurrentAction(id, loggedMinutes: loggedMinutes);
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late String sessionId;
  late ProviderContainer container;
  late _GatedClarificationService clarification;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    for (final id in [_first, _second]) {
      await db.todoDao.insertOutcome(
        id: id,
        title: 'Outcome $id',
        userId: _userId,
        now: _monday,
      );
      await db.actionDao.setCurrentAction(
        id,
        'the next move for $id',
        now: _monday,
      );
    }
    sessionId = await db.focusSessionDao.openSession(
      userId: _userId,
      taskIds: [_first, _second],
      now: _monday,
    );
    clarification = _GatedClarificationService(db);
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWith((ref) => () => _monday),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      clarificationServiceProvider.overrideWithValue(clarification),
    ]);
  });
  tearDown(() async => db.close());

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

  /// Types [minutes] into the Time spent field.
  Future<void> typeMinutes(WidgetTester tester, String minutes) async {
    await tester.ensureVisible(find.byKey(_loggedTimeField));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(_loggedTimeField), minutes);
    await tester.pump();
  }

  /// The text the Time spent field holds right now.
  String fieldText(WidgetTester tester) =>
      tester.widget<TextField>(find.byKey(_loggedTimeField)).controller!.text;

  /// The stints in the store.
  Future<List<TimeLog>> logs(WidgetTester tester) async {
    final rows = await tester.runAsync(() => db.select(db.timeLogs).get());
    return rows ?? [];
  }

  /// The id of the Outcome's current Action.
  Future<String?> currentActionId(
    WidgetTester tester,
    String outcomeId,
  ) async {
    final action = await tester
        .runAsync<Action?>(() => db.actionDao.getCurrentAction(outcomeId));
    return action?.id;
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

  /// Closes the day.
  ///
  /// The ritual asks "Did you work on anything else today?" before Close Day
  /// (#1349). This journey has nothing else to report, so the question is
  /// answered with No and the day is closed after it.
  Future<void> closeDay(WidgetTester tester) async {
    expect(container.read(eveningShutdownProvider).currentStep, 2);
    await tester.tap(find.byKey(const Key('anything_else_step_no')));
    await settleWithRealAsync(tester);
    // The button fades in after the moon-rise animation.
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('Close Day'));
    await settleWithRealAsync(tester);
  }

  group('A duration typed with a Disposition', () {
    testWidgets('a Roll Over writes it at Close Day', (tester) async {
      try {
        await mount(tester);

        await typeMinutes(tester, '40');
        await tapCard(tester, 'Roll Over to Tomorrow');

        // The second Outcome takes another Disposition, with no duration.
        await tapCard(tester, 'Defer');
        await tapChooser(tester, 'defer_chooser_someday');

        // Before Close Day nothing is written: the duration is held.
        expect(await logs(tester), isEmpty);

        await closeDay(tester);

        final rows = await logs(tester);
        expect(rows, hasLength(1));
        final log = rows.single;
        expect(log.taskId, _first);
        expect(log.endedAt, isNotNull,
            reason: 'the stint is written closed');
        expect(log.focusSessionId, sessionId,
            reason: 'the stint belongs to the session under review');
        expect(log.actionId, await currentActionId(tester, _first),
            reason: 'the stint rides the Action the Outcome was engaged on');

        final started = DateTime.parse(log.startedAt);
        final ended = DateTime.parse(log.endedAt!);
        expect(ended.difference(started).inMinutes, 40,
            reason: 'the stint is exactly as long as the user typed');

        expect(await disposition(tester, _first), 'rollover');
        expect(await disposition(tester, _second), 'maybe');
        expect(
            (await tester.runAsync(() => db.todoDao.getTodo(_second)))!.intent,
            'maybe',
            reason: 'the Disposition is the one the user chose');
      } finally {
        await unmount(tester);
      }
    });

    testWidgets('a Return to Next writes it at Close Day', (tester) async {
      try {
        await mount(tester);

        await typeMinutes(tester, '25');
        await tapCard(tester, 'Return to Next');

        await tapCard(tester, 'Roll Over to Tomorrow');
        await closeDay(tester);

        final rows = await logs(tester);
        expect(rows, hasLength(1));
        final log = rows.single;
        expect(log.taskId, _first);
        final started = DateTime.parse(log.startedAt);
        final ended = DateTime.parse(log.endedAt!);
        expect(ended.difference(started).inMinutes, 25);
        expect(await disposition(tester, _first), 'leave');
      } finally {
        await unmount(tester);
      }
    });

    testWidgets('a Defer writes it at Close Day', (tester) async {
      try {
        await mount(tester);

        await typeMinutes(tester, '15');
        await tapCard(tester, 'Defer');
        await tapChooser(tester, 'defer_chooser_time_context');
        await pickThursday(tester);

        await tapCard(tester, 'Roll Over to Tomorrow');
        await closeDay(tester);

        final rows = await logs(tester);
        expect(rows, hasLength(1));
        final log = rows.single;
        expect(log.taskId, _first);
        final started = DateTime.parse(log.startedAt);
        final ended = DateTime.parse(log.endedAt!);
        expect(ended.difference(started).inMinutes, 15);
        expect(await disposition(tester, _first), 'leave');
      } finally {
        await unmount(tester);
      }
    });

    testWidgets('no duration writes no stint at all', (tester) async {
      try {
        await mount(tester);

        await tapCard(tester, 'Roll Over to Tomorrow');
        await tapCard(tester, 'Return to Next');
        await closeDay(tester);

        expect(await logs(tester), isEmpty);
        expect(await disposition(tester, _first), 'rollover');
        expect(await disposition(tester, _second), 'leave');
      } finally {
        await unmount(tester);
      }
    });

    testWidgets('the duration does not follow the cursor to the next Outcome',
        (tester) async {
      try {
        await mount(tester);

        await typeMinutes(tester, '40');
        await tapCard(tester, 'Roll Over to Tomorrow');

        expect(fieldText(tester), isEmpty,
            reason: 'a minute typed for one Outcome is not carried to the next');
        expect(await logs(tester), isEmpty);
      } finally {
        await unmount(tester);
      }
    });

    testWidgets('a Done writes its own time, and the duration held for the '
        'same Outcome is not written again at Close Day', (tester) async {
      try {
        await mount(tester);

        await typeMinutes(tester, '40');
        await tapCard(tester, 'Roll Over to Tomorrow');

        // Back returns to the card the duration was typed on.
        await tester.tap(find.byKey(_back));
        await settleWithRealAsync(tester);

        // Done writes the minutes at once.
        await tapCard(tester, 'Done');
        expect(find.text('Outcome achieved'), findsOneWidget,
            reason: 'the verdict sheet floats over the card');
        // The sheet is dismissed, so no verdict lands and the ritual state is
        // left as it was.
        await tester.binding.handlePopRoute();
        await settleWithRealAsync(tester);

        expect(
          container.read(eveningShutdownProvider).heldLoggedMinutesByOutcomeId,
          isEmpty,
          reason: 'the Done wrote the minutes, so the duration held for the '
              'same Outcome goes with them',
        );

        await tapCard(tester, 'Roll Over to Tomorrow');
        // The other Outcome takes a Disposition too, so the ritual moves on
        // to Close Day.
        await tapCard(tester, 'Defer');
        await tapChooser(tester, 'defer_chooser_someday');
        await closeDay(tester);

        final rows = await logs(tester);
        expect(rows, hasLength(1),
            reason: 'the stint is written once, by the Done');
        expect(rows.single.taskId, _first);
      } finally {
        await unmount(tester);
      }
    });

    testWidgets('a Done that lands after the step is disposed does not leave '
        'the duration held for the same Outcome', (tester) async {
      try {
        await mount(tester);

        await typeMinutes(tester, '40');
        await tapCard(tester, 'Roll Over to Tomorrow');

        // Back returns to the card the duration was typed on.
        await tester.tap(find.byKey(_back));
        await settleWithRealAsync(tester);

        // The Done write parks, so the user can leave the step while it is
        // under way.
        final gate = Completer<void>();
        clarification.gate = gate;
        await tester.ensureVisible(find.text('Done'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Done'));
        await tester.pump();

        // Back leaves the step for Review: there is no earlier card, so the
        // ritual goes back a step and the step is disposed.
        await tester.tap(find.byKey(_back));
        await settleWithRealAsync(tester);
        expect(container.read(eveningShutdownProvider).currentStep, 0,
            reason: 'the ritual is back on Review');

        // The write lands after the step is gone.
        gate.complete();
        await settleWithRealAsync(tester);

        expect(
          container.read(eveningShutdownProvider).heldLoggedMinutesByOutcomeId,
          isEmpty,
          reason: 'the Done wrote the minutes, so the duration held for the '
              'same Outcome goes with them',
        );
        final rows = await logs(tester);
        expect(rows, hasLength(1),
            reason: 'the stint is written once, by the Done');
        expect(rows.single.taskId, _first);
      } finally {
        await unmount(tester);
      }
    });
  });

  group('A value over the ceiling', () {
    testWidgets('is refused by every Disposition and stays in the field',
        (tester) async {
      try {
        await mount(tester);

        await typeMinutes(tester, '601');

        // The same rule as Done: a value over the ceiling is not "no time",
        // so no Disposition takes it while it stands.
        await tapCard(tester, 'Roll Over to Tomorrow');
        expect(
          container.read(eveningShutdownProvider).dispositions[_first],
          isNull,
          reason: 'a value over the ceiling is not a Disposition',
        );
        expect(
          container.read(eveningShutdownProvider).unfinishedNav.current?.id,
          _first,
          reason: 'the cursor stays on the card',
        );

        await tapCard(tester, 'Return to Next');
        expect(
          container.read(eveningShutdownProvider).dispositions[_first],
          isNull,
          reason: 'a value over the ceiling is not a Disposition',
        );

        await tapCard(tester, 'Defer');
        expect(find.byKey(const Key('defer_chooser_someday')), findsNothing,
            reason: 'the Defer chooser does not open for a refused value');

        // The minutes stay in the field, with the field's own reason.
        expect(fieldText(tester), '601',
            reason: 'the minutes stay in the field');
        expect(find.textContaining('more than'), findsOneWidget,
            reason: 'the field still says why the value was refused');
        expect(await logs(tester), isEmpty,
            reason: 'a value over the ceiling is never written');
      } finally {
        await unmount(tester);
      }
    });
  });

  group('Going back and choosing again', () {
    testWidgets('the duration comes back with the card', (tester) async {
      try {
        await mount(tester);

        await typeMinutes(tester, '40');
        await tapCard(tester, 'Roll Over to Tomorrow');

        // Back returns to the card the duration was typed on.
        await tester.tap(find.byKey(_back));
        await settleWithRealAsync(tester);
        expect(fieldText(tester), '40',
            reason: 'the duration stays with the Disposition it was typed for');

        // The other Disposition takes it: the duration goes with the choice.
        await typeMinutes(tester, '');
        await tapCard(tester, 'Return to Next');

        await tapCard(tester, 'Roll Over to Tomorrow');
        await closeDay(tester);

        expect(await logs(tester), isEmpty,
            reason: 'a duration the user took back is not written');
        expect(await disposition(tester, _first), 'leave');
      } finally {
        await unmount(tester);
      }
    });

    testWidgets('the duration comes back when the step is built again',
        (tester) async {
      try {
        await mount(tester);

        await typeMinutes(tester, '40');
        await tapCard(tester, 'Roll Over to Tomorrow');

        // Back returns to the card the duration was typed on.
        await tester.tap(find.byKey(_back));
        await settleWithRealAsync(tester);
        expect(fieldText(tester), '40');

        // Back again leaves the step for Review.
        await tester.tap(find.byKey(_back));
        await settleWithRealAsync(tester);
        expect(container.read(eveningShutdownProvider).currentStep, 0,
            reason: 'the ritual is back on Review');

        // Forward to Resolve Unfinished: the step is built again, with the
        // cursor on the card the duration was typed for.
        await tester.tap(find.byKey(_nextStep));
        await settleWithRealAsync(tester);
        expect(container.read(eveningShutdownProvider).currentStep, 1,
            reason: 'the ritual is back on Resolve Unfinished');

        expect(fieldText(tester), '40',
            reason: 'the duration held for the card comes back with it');
      } finally {
        await unmount(tester);
      }
    });

    testWidgets('a duration typed again replaces the held one',
        (tester) async {
      try {
        await mount(tester);

        await typeMinutes(tester, '40');
        await tapCard(tester, 'Roll Over to Tomorrow');

        await tester.tap(find.byKey(_back));
        await settleWithRealAsync(tester);
        expect(fieldText(tester), '40');

        await typeMinutes(tester, '10');
        await tapCard(tester, 'Return to Next');

        await tapCard(tester, 'Roll Over to Tomorrow');
        await closeDay(tester);

        final rows = await logs(tester);
        expect(rows, hasLength(1));
        final started = DateTime.parse(rows.single.startedAt);
        final ended = DateTime.parse(rows.single.endedAt!);
        expect(ended.difference(started).inMinutes, 10,
            reason: 'the duration typed last is the one that is written');
      } finally {
        await unmount(tester);
      }
    });
  });
}
