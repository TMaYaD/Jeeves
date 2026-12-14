/// Journey: Evening Shutdown's "Resolve Unfinished" step lets the user say
/// how long an Outcome took, by hand, when they mark it Done (#1347).
///
/// Real screen, real in-memory store; only the database provider (and the
/// person-tag list the verdict sheet's picker reads) is overridden.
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
  late ProviderContainer container;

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
  Future<void> mount(WidgetTester tester) async {
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      personTagsProvider.overrideWith(
        (ref) => Stream.value([
          Tag(id: 'alice', name: 'Alice', type: 'person', userId: _userId),
        ]),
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
      await unmount(tester);
    });
  });

  scenario('Done without minutes', ['only'], () {
    testWidgets('writes no stint at all', (tester) async {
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
      await unmount(tester);
    });
  });

  scenario('Done with zero minutes', ['only'], () {
    testWidgets('writes no stint at all', (tester) async {
      await mount(tester);
      await typeMinutes(tester, '0');

      await _tapVisible(tester, find.text('Done'));
      await tester.tap(find.text('Outcome achieved'));
      await settleWithRealAsync(tester);

      expect(await logs(tester), isEmpty);
      await unmount(tester);
    });
  });

  scenario('Done with a value over the ceiling', ['only'], () {
    testWidgets('refuses the Done and keeps the value and its reason',
        (tester) async {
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
      await unmount(tester);
    });
  });

  scenario('An Outcome that was never engaged', ['only'], () {
    testWidgets('takes its title as the Action, logs on it, and completes it',
        (tester) async {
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
      await unmount(tester);
    });
  }, engaged: false);

  scenario('Two Outcomes', ['first', 'second'], () {
    testWidgets('the minutes do not follow the cursor to the next Outcome',
        (tester) async {
      await mount(tester);
      await typeMinutes(tester, '25');
      expect(fieldText(tester), '25');

      await _tapVisible(tester, find.text('Roll Over to Tomorrow'));
      await settleWithRealAsync(tester);

      expect(container.read(eveningShutdownProvider).unfinishedNav.current?.id,
          'second');
      expect(fieldText(tester), isEmpty,
          reason: 'a minute typed for one Outcome is not carried to the next');
      expect(await logs(tester), isEmpty,
          reason: 'a Roll Over records no time');
      await unmount(tester);
    });

    testWidgets('the settled summary counts the minutes', (tester) async {
      await mount(tester);
      await typeMinutes(tester, '25');

      await _tapVisible(tester, find.text('Done'));
      await tester.tap(find.text('Outcome achieved'));
      await settleWithRealAsync(tester);

      // Back from the resolve step crosses to the day's settled summary,
      // which reads the same minutes the card's chip reads.
      await _tapVisible(tester, find.byKey(const Key('shutdown_back')));
      expect(find.text('Actual 25m'), findsOneWidget);
      await unmount(tester);
    });

    testWidgets('the field is empty once Done has written the minutes',
        (tester) async {
      await mount(tester);
      await typeMinutes(tester, '25');

      await _tapVisible(tester, find.text('Done'));
      await tester.tap(find.text('Outcome achieved'));
      await settleWithRealAsync(tester);

      expect(fieldText(tester), isEmpty);
      await unmount(tester);
    });
  });
}
