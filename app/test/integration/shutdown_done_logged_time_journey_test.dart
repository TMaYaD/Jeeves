/// Journey: Evening Shutdown's "Resolve Unfinished" step lets the user say
/// how long an Outcome took, by hand, when they mark it Done (#1347).
///
/// Real screen, real in-memory store; only the database provider (and the
/// person-tag list the verdict sheet's picker reads) is overridden.
///
/// Per docs/TESTING.md the store is staged in `setUp` — one group per scenario
/// — and read inside a test body only through `tester.runAsync`.
///
/// Every mounted journey unmounts in a `finally`: the shutdown provider owns
/// a midnight timer that is cancelled on disposal, and a cleanup skipped
/// because an assertion failed leaves it running.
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
import 'package:jeeves/providers/evening_shutdown_provider.dart';
import 'package:jeeves/providers/tags_provider.dart' show personTagsProvider;
import 'package:jeeves/screens/shutdown/shutdown_ritual_screen.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';
const _nextStep = Key('shutdown_next_step');
const _loggedTimeField = Key('logged_time_field');

Future<void> _insertOutcome(
  GtdDatabase db,
  String id, {
  bool engaged = true,
}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Outcome $id'),
        intent: const Value('next'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  if (engaged) {
    await seedCurrentAction(db,
        outcomeId: id, text: 'work on $id', userId: _userId);
  }
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await settleWithRealAsync(tester);
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late String sessionId;
  ProviderContainer? container;

  /// Stages [ids] as the session Plan, all unengaged, in `setUp`.
  void scenario(
    String name,
    List<String> ids,
    void Function() body, {
    bool engaged = true,
  }) {
    group(name, () {
      setUp(() async {
        SharedPreferences.setMockInitialValues({});
        db = GtdDatabase(NativeDatabase.memory());
        for (final id in ids) {
          await _insertOutcome(db, id, engaged: engaged);
        }
        await db.tagDao.upsertTag(TagsCompanion(
          id: const Value('alice'),
          name: const Value('Alice'),
          type: const Value('person'),
          userId: const Value(_userId),
        ));
        sessionId = await db.focusSessionDao
            .openSession(userId: _userId, taskIds: ids);
      });
      tearDown(() async => db.close());
      body();
    });
  }

  /// Mounts the real ritual and crosses to "Resolve Unfinished" with the
  /// footer's Next button.
  ///
  /// [keepUnfinishedOnScreen] holds the resolve step on screen when the
  /// Outcome it shows is gone from the store. The ritual would otherwise move
  /// on to its next step, which is right — there is nothing left to resolve —
  /// and the user would never reach the Done that saves the minutes.
  Future<void> mount(
    WidgetTester tester, {
    bool keepUnfinishedOnScreen = false,
  }) async {
    final todo = keepUnfinishedOnScreen
        ? await db.select(db.todos).getSingle()
        : null;
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      personTagsProvider.overrideWith(
        (ref) => Stream.value([
          Tag(id: 'alice', name: 'Alice', type: 'person', userId: _userId),
        ]),
      ),
      if (todo != null)
        unfinishedSelectedTodayProvider.overrideWith(
          (_) => Stream.value([todo]),
        ),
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
      container: container!,
      child: MaterialApp.router(routerConfig: router),
    ));
    await settleWithRealAsync(tester);
    await tester.tap(find.byKey(_nextStep));
    await settleWithRealAsync(tester);
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.runAsync(() async => container?.dispose());
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// The stints on the Outcome, read through the store.
  Future<List<TimeLog>> logs(WidgetTester tester) async {
    final rows = await tester.runAsync(() => db.select(db.timeLogs).get());
    return rows ?? [];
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

  scenario('Done with minutes', ['only'], () {
    testWidgets('writes one closed stint of that length on the Action it '
        'completes', (tester) async {
      try {
        await mount(tester);
        await typeMinutes(tester, '25');

        await _tapVisible(tester, find.text('Done'));
        expect(find.text('Outcome achieved'), findsOneWidget);
        await tester.tap(find.text('Outcome achieved'));
        await settleWithRealAsync(tester);

        final rows = await logs(tester);
        expect(rows, hasLength(1));
        final log = rows.single;
        expect(log.endedAt, isNotNull, reason: 'the stint is written closed');
        expect(log.focusSessionId, sessionId,
            reason: 'the stint belongs to the session that was running');
        expect(log.taskId, 'only');

        final started = DateTime.parse(log.startedAt);
        final ended = DateTime.parse(log.endedAt!);
        expect(ended.difference(started).inMinutes, 25,
            reason: 'the stint is exactly as long as the user typed');

        // The Action the stint rides is the one Done completed.
        final rows2 = await tester.runAsync(() => db.customSelect(
              'SELECT id, role FROM actions WHERE outcome_id = ?',
              variables: [Variable<String>('only')],
            ).get());
        expect(rows2!.single.read<String>('role'), 'done');
        expect(log.actionId, rows2.single.read<String>('id'));
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('Done without minutes', ['only'], () {
    testWidgets('writes no stint at all', (tester) async {
      try {
        await mount(tester);

        await _tapVisible(tester, find.text('Done'));
        await tester.tap(find.text('Outcome achieved'));
        await settleWithRealAsync(tester);

        expect(await logs(tester), isEmpty);
        final rows = await tester.runAsync(() => db.customSelect(
              'SELECT role FROM actions WHERE outcome_id = ?',
              variables: [Variable<String>('only')],
            ).get());
        expect(rows!.single.read<String>('role'), 'done',
            reason: 'the Action is still completed');
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('Done with zero minutes', ['only'], () {
    testWidgets('writes no stint at all', (tester) async {
      try {
        await mount(tester);
        await typeMinutes(tester, '0');

        await _tapVisible(tester, find.text('Done'));
        await tester.tap(find.text('Outcome achieved'));
        await settleWithRealAsync(tester);

        expect(await logs(tester), isEmpty);
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('Done with a value over the ceiling', ['only'], () {
    testWidgets('refuses the Done and keeps the value and its reason',
        (tester) async {
      try {
        await mount(tester);
        await typeMinutes(tester, '601');

        await _tapVisible(tester, find.text('Done'));

        expect(await logs(tester), isEmpty,
            reason: 'a value over the ceiling is never written');
        final rows = await tester.runAsync(() => db.customSelect(
              'SELECT role FROM actions WHERE outcome_id = ?',
              variables: [Variable<String>('only')],
            ).get());
        expect(rows!.single.read<String>('role'), 'current',
            reason: 'the Action is not completed');
        expect(find.text('Outcome achieved'), findsNothing,
            reason: 'no verdict sheet floats, because nothing was completed');
        expect(fieldText(tester), '601',
            reason: 'the minutes stay in the field');
        expect(find.textContaining('more than'), findsOneWidget,
            reason: 'the field still says why the value was refused');
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('Done with a value no int can hold', ['only'], () {
    testWidgets('refuses the Done and keeps the value and its reason',
        (tester) async {
      try {
        await mount(tester);
        await typeMinutes(tester, '9223372036854775808');

        await _tapVisible(tester, find.text('Done'));

        expect(await logs(tester), isEmpty,
            reason: 'a value no int can hold is never written');
        final rows = await tester.runAsync(() => db.customSelect(
              'SELECT role FROM actions WHERE outcome_id = ?',
              variables: [Variable<String>('only')],
            ).get());
        expect(rows!.single.read<String>('role'), 'current',
            reason: 'the Action is not completed');
        expect(find.text('Outcome achieved'), findsNothing,
            reason: 'no verdict sheet floats, because nothing was completed');
        expect(fieldText(tester), '9223372036854775808',
            reason: 'the minutes stay in the field');
        expect(find.textContaining('more than'), findsOneWidget,
            reason: 'the field still says why the value was refused');
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('An Outcome that was never engaged', ['only'], () {
    testWidgets('takes its title as the Action, logs on it, and completes it',
        (tester) async {
      try {
        await mount(tester);
        await typeMinutes(tester, '40');

        await _tapVisible(tester, find.text('Done'));
        await tester.tap(find.text('Outcome achieved'));
        await settleWithRealAsync(tester);

        final rows = await logs(tester);
        expect(rows, hasLength(1));
        final log = rows.single;
        expect(log.actionId, isNotNull,
            reason: 'the stint rides a real Action');

        final actionRows = await tester.runAsync(() => db.customSelect(
              'SELECT id, role, text FROM actions WHERE outcome_id = ?',
              variables: [Variable<String>('only')],
            ).get());
        expect(actionRows!.single.read<String>('role'), 'done');
        expect(actionRows.single.read<String>('text'), 'Outcome only');
        expect(log.actionId, actionRows.single.read<String>('id'));
      } finally {
        await unmount(tester);
      }
    });
  }, engaged: false);

  scenario('An Outcome that was deleted after the snapshot', ['only'], () {
    testWidgets('keeps the minutes and says the time was not saved',
        (tester) async {
      try {
        await mount(tester, keepUnfinishedOnScreen: true);
        await typeMinutes(tester, '30');

        // The Outcome is gone from the store — deleted on another device, or
        // by another path — while the snapshot still holds it.
        await tester.runAsync(() => (db.delete(db.todos)
              ..where((t) => t.id.equals('only')))
            .go());

        await _tapVisible(tester, find.text('Done'));

        expect(await logs(tester), isEmpty,
            reason: 'no stint is written for an Outcome that is gone');
        expect(find.textContaining('could not be saved'), findsOneWidget,
            reason: 'the card says the time was not saved');
        expect(find.byKey(const Key('logged_time_message')), findsOneWidget,
            reason: 'the reason is on the card, beside the field it is about');
        expect(find.byType(SnackBar), findsNothing,
            reason: 'the reason is not in a SnackBar, which dismisses itself');
        expect(fieldText(tester), '30',
            reason: 'the minutes stay in the field');
        expect(find.text('Outcome achieved'), findsNothing,
            reason: 'no verdict sheet floats, because nothing was completed');

        // A new value is a new attempt, so the reason for the last refusal
        // goes with the minutes it was about.
        await typeMinutes(tester, '45');
        expect(find.byKey(const Key('logged_time_message')), findsNothing,
            reason: 'the reason was about the minutes as they were');
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('A second Done on the same Outcome', ['only'], () {
    testWidgets('says the minutes are already logged, and writes no second '
        'stint', (tester) async {
      try {
        await mount(tester);
        await typeMinutes(tester, '25');

        await _tapVisible(tester, find.text('Done'));
        expect(find.text('Outcome achieved'), findsOneWidget);
        // The sheet is dismissed, so the card stays as it was and the user can
        // ask for the same Outcome again.
        await tester.tapAt(const Offset(10, 10));
        await settleWithRealAsync(tester);

        await typeMinutes(tester, '25');
        await _tapVisible(tester, find.text('Done'));

        expect(find.textContaining('already has time logged'), findsOneWidget,
            reason: 'the card says the minutes are already on the Outcome');
        expect(await logs(tester), hasLength(1),
            reason: 'the replay writes no second stint');
        expect(fieldText(tester), isEmpty,
            reason: 'the field starts empty again');
        expect(find.text('Outcome achieved'), findsOneWidget,
            reason: 'the verdict sheet floats, because the Outcome is done');

        // The sheet covers the card while it is up. Dismissed, the reason is
        // still on the card — a SnackBar would have gone with itself.
        await tester.tapAt(const Offset(10, 10));
        await settleWithRealAsync(tester);
        expect(find.byKey(const Key('logged_time_message')), findsOneWidget,
            reason: 'the reason outlives the sheet that covered it');
        expect(find.byType(SnackBar), findsNothing,
            reason: 'the reason is not in a SnackBar, which dismisses itself');
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('A second Done on an Outcome with a new Action', ['only'], () {
    testWidgets('writes the minutes on the new Action and completes it',
        (tester) async {
      try {
        await mount(tester);
        await typeMinutes(tester, '25');

        await _tapVisible(tester, find.text('Done'));
        expect(find.text('Outcome achieved'), findsOneWidget);
        // The sheet is dismissed, so the card stays as it was and the user can
        // ask for the same Outcome again.
        await tester.tapAt(const Offset(10, 10));
        await settleWithRealAsync(tester);

        // The user is back on the Outcome with a fresh Action named after it —
        // "More to do…" in the verdict sheet leaves exactly this behind.
        await tester.runAsync(() => seedCurrentAction(
              db,
              outcomeId: 'only',
              text: 'work on only again',
              userId: _userId,
              id: 'action-only-2',
            ));
        await tester.pumpAndSettle();

        await typeMinutes(tester, '10');
        await _tapVisible(tester, find.text('Done'));

        expect(find.textContaining('already has time logged'), findsNothing,
            reason: 'the new Action takes the minutes; nothing is refused');
        expect(find.text('Outcome achieved'), findsOneWidget,
            reason: 'the verdict sheet floats for the completed Action');

        final rows = await logs(tester);
        expect(rows, hasLength(2),
            reason: 'the new Action takes a stint of its own');
        final second = rows.firstWhere((r) => r.actionId == 'action-only-2');
        expect(second.taskId, 'only');
        final started = DateTime.parse(second.startedAt);
        final ended = DateTime.parse(second.endedAt!);
        expect(ended.difference(started).inMinutes, 10,
            reason: 'the stint is exactly as long as the user typed');

        final actionRows = await tester.runAsync(() => db.customSelect(
              'SELECT id, role FROM actions WHERE outcome_id = ?',
              variables: [Variable<String>('only')],
            ).get());
        expect(
          actionRows!
              .firstWhere((r) => r.read<String>('id') == 'action-only-2')
              .read<String>('role'),
          'done',
          reason: 'the Action the stint rides is completed as usual',
        );
      } finally {
        await unmount(tester);
      }
    });
  });

  scenario('Two Outcomes', ['first', 'second'], () {
    testWidgets('the minutes do not follow the cursor to the next Outcome',
        (tester) async {
      try {
        await mount(tester);
        await typeMinutes(tester, '25');
        expect(fieldText(tester), '25');

        await _tapVisible(tester, find.text('Roll Over to Tomorrow'));
        await settleWithRealAsync(tester);

        expect(container!.read(eveningShutdownProvider).unfinishedNav.current?.id,
            'second');
        expect(fieldText(tester), isEmpty,
            reason: 'a minute typed for one Outcome is not carried to the next');
        expect(await logs(tester), isEmpty,
            reason: 'a Roll Over records no time');
      } finally {
        await unmount(tester);
      }
    });

    testWidgets('the settled summary counts the minutes', (tester) async {
      try {
        await mount(tester);
        await typeMinutes(tester, '25');

        await _tapVisible(tester, find.text('Done'));
        await tester.tap(find.text('Outcome achieved'));
        await settleWithRealAsync(tester);

        // Back from the resolve step crosses to the day's settled summary,
        // which reads the same minutes the card's chip reads.
        await _tapVisible(tester, find.byKey(const Key('shutdown_back')));
        expect(find.text('Actual 25m'), findsOneWidget);
      } finally {
        await unmount(tester);
      }
    });

    testWidgets('the field is empty once Done has written the minutes',
        (tester) async {
      try {
        await mount(tester);
        await typeMinutes(tester, '25');

        await _tapVisible(tester, find.text('Done'));
        await tester.tap(find.text('Outcome achieved'));
        await settleWithRealAsync(tester);

        expect(fieldText(tester), isEmpty);
      } finally {
        await unmount(tester);
      }
    });
  });
}
