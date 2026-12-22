/// The one table every routing-destination picker reads (issue #1520).
///
/// Next Action, Waiting For, Someday, Done and Trash must look the same
/// wherever the user picks one — the clarify/review routing bar, the bulk
/// status sheet and task detail's status menu. Before the table existed the
/// same destination carried three names and three glyphs, and the bulk sheet
/// carried no colour at all.
///
/// The file pins the table to the canonical set (the routing bar's, as
/// accepted for this change) and then checks that each picker renders what
/// the table says. A picker that names or draws a destination differently
/// fails against it, which is the drift this file guards against.
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/widgets/outcome_multi_select.dart';
import 'package:jeeves/widgets/process_to_handlers.dart';
import 'package:jeeves/widgets/routing_destination_style.dart';
import 'package:jeeves/widgets/task_status_row.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// The canonical name, glyph and colour of every destination.
///
/// The routing bar's set: CONTEXT.md and DESIGN.md name the destinations so,
/// and `star_border` is Someday's glyph everywhere else in the app.
const _kCanonical = <RoutingKind,
    ({String label, IconData icon, Color color})>{
  RoutingKind.nextAction: (
    label: 'Next Action',
    icon: Icons.check_circle_outline,
    color: Color(0xFF2563EB),
  ),
  RoutingKind.waitingFor: (
    label: 'Waiting For',
    icon: Icons.person_outlined,
    color: Color(0xFF7C3AED),
  ),
  RoutingKind.maybe: (
    label: 'Someday',
    icon: Icons.star_border,
    color: Color(0xFF6B7280),
  ),
  RoutingKind.done: (
    label: 'Done',
    icon: Icons.task_alt_outlined,
    color: Color(0xFF16A34A),
  ),
  RoutingKind.trash: (
    label: 'Trash',
    icon: Icons.delete_outline,
    color: Color(0xFFDC2626),
  ),
};

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() => db = GtdDatabase(NativeDatabase.memory()));
  tearDown(() async => db.close());

  /// The [Icon] among [scope]'s widgets that draws [data] — null when none
  /// does.
  Icon? iconDrawing(Finder scope, IconData data) {
    for (final element in scope.evaluate()) {
      final widget = element.widget;
      if (widget is Icon && widget.icon == data) return widget;
    }
    return null;
  }

  /// Every [Icon] inside [container].
  Finder iconsIn(Finder container) =>
      find.descendant(of: container, matching: find.byType(Icon));

  Future<void> pumpRoutingBar(WidgetTester tester) async {
    final now = DateTime.now();
    await db.into(db.todos).insert(TodosCompanion(
          id: const Value('o1'),
          title: const Value('Outcome o1'),
          intent: const Value('next'),
          userId: const Value(_userId),
          createdAt: Value(now),
          updatedAt: Value(now),
        ));
    final todo = (await db.todoDao.getTodo('o1'))!;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        // A single-value stream, so drift's StreamQueryStore (which leaves a
        // pending timer behind on dispose) is not subscribed to in tests.
        personTagsProvider.overrideWith((ref) => Stream.value(const <Tag>[])),
        projectTagsProvider.overrideWith((ref) => Stream.value(const <Tag>[])),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              ProcessToHandlers(subject: OutcomeSubject(todo)),
            ],
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  /// Inserts an Outcome and returns it.
  ///
  /// [doneAt] is the stored ISO-8601 UTC string; null leaves the Outcome
  /// open.
  Future<Todo> insertOutcome(
    String id, {
    String intent = 'next',
    String title = 'Outcome o1',
    String? doneAt,
  }) async {
    final now = DateTime.now();
    await db.into(db.todos).insert(TodosCompanion(
          id: Value(id),
          title: Value(title),
          intent: Value(intent),
          doneAt: Value(doneAt),
          userId: const Value(_userId),
          createdAt: Value(now),
          updatedAt: Value(now),
        ));
    return (await db.todoDao.getTodo(id))!;
  }

  /// Pumps the task detail status pill for [todo] and opens its menu.
  Future<void> pumpStatusMenu(WidgetTester tester, Todo todo) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Scaffold(
          body: TaskStatusRow(todo: todo, tags: const <Tag>[]),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('status_pill')));
    await tester.pumpAndSettle();
  }

  Future<void> pumpBulkStatusSheet(WidgetTester tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        // The bar's Folder picker reads the project's tags; the sheet under
        // test does not, so the list stays out of the way.
        projectTagsProvider.overrideWith((ref) => Stream.value(const <Tag>[])),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: OutcomeSelectionBar(
            selectedIds: const {'o1'},
            allIds: const {'o1'},
            onClear: () {},
            onSelectAll: () {},
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Status'));
    await tester.pumpAndSettle();
  }

  group('the destination table', () {
    test('holds the canonical name, glyph and colour for every destination',
        () {
      for (final entry in _kCanonical.entries) {
        final kind = entry.key;
        final canonical = entry.value;
        final style = kind.destinationStyle;
        expect(style.label, canonical.label, reason: '$kind is named so');
        expect(style.icon, canonical.icon, reason: '$kind draws this glyph');
        expect(style.color, canonical.color, reason: '$kind carries this colour');
      }
    });
  });

  group('the routing bar', () {
    testWidgets('every destination reads the table', (tester) async {
      await pumpRoutingBar(tester);

      for (final kind in _kCanonical.keys) {
        final style = kind.destinationStyle;
        expect(find.text(style.label), findsOneWidget,
            reason: 'the bar names $kind as ${style.label}');

        final button = find.ancestor(
          of: find.text(style.label),
          matching: find.byType(OutlinedButton),
        );
        expect(button, findsOneWidget, reason: 'the bar has a button for $kind');

        final icon = iconDrawing(iconsIn(button), style.icon);
        expect(icon, isNotNull,
            reason: 'the $kind button draws the table\'s glyph');
        expect(icon!.color, style.color,
            reason: 'the $kind button draws the table\'s colour');
      }
    });
  });

  group('the bulk status sheet', () {
    testWidgets('every destination reads the table', (tester) async {
      await pumpBulkStatusSheet(tester);

      for (final kind in _kCanonical.keys) {
        final style = kind.destinationStyle;
        expect(find.text(style.label), findsOneWidget,
            reason: 'the sheet names $kind as ${style.label}');

        final tile = find.widgetWithText(ListTile, style.label);
        expect(tile, findsOneWidget, reason: 'the sheet has a row for $kind');

        final icon = iconDrawing(iconsIn(tile), style.icon);
        expect(icon, isNotNull,
            reason: 'the $kind row draws the table\'s glyph');
        expect(icon!.color, style.color,
            reason: 'the $kind row draws the table\'s colour');
      }
    });
  });

  group('the task detail status menu', () {
    testWidgets('every destination reads the table', (tester) async {
      // A Next Outcome offers Waiting For, Someday, Done and Trash; a Someday
      // one adds Next Action. Together the menu covers all five.
      final next = await insertOutcome('o1');
      await pumpStatusMenu(tester, next);

      for (final kind in const [
        RoutingKind.waitingFor,
        RoutingKind.maybe,
        RoutingKind.done,
        RoutingKind.trash,
      ]) {
        final style = kind.destinationStyle;
        // Waiting For keeps its chevron; the rest are the bare name.
        final label = kind == RoutingKind.waitingFor
            ? '${style.label} ›'
            : style.label;
        final tile = find.widgetWithText(ListTile, label);
        expect(tile, findsOneWidget,
            reason: 'the menu has a row for $kind');

        final icon = iconDrawing(iconsIn(tile), style.icon);
        expect(icon, isNotNull,
            reason: 'the $kind row draws the table\'s glyph');
        expect(icon!.color, style.color,
            reason: 'the $kind row draws the table\'s colour');
      }

      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      final someday = await insertOutcome('o2', intent: 'maybe');
      await pumpStatusMenu(tester, someday);

      final nextStyle = RoutingKind.nextAction.destinationStyle;
      final nextTile = find.widgetWithText(ListTile, nextStyle.label);
      expect(nextTile, findsOneWidget, reason: 'the menu offers Next Action');
      final nextIcon = iconDrawing(iconsIn(nextTile), nextStyle.icon);
      expect(nextIcon, isNotNull,
          reason: 'the Next Action row draws the table\'s glyph');
      expect(nextIcon!.color, nextStyle.color,
          reason: 'the Next Action row draws the table\'s colour');
    });

    testWidgets('the pill dot carries the colour of the state it shows',
        (tester) async {
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('alice'),
        name: const Value('Alice'),
        type: const Value('person'),
        userId: const Value(_userId),
      ));
      final alice = (await db.select(db.tags).get()).single;

      // Every state `_dotColor` tells apart, in its own order of precedence:
      // Trash wins over Done, Done over Someday, Someday over Waiting For.
      final doneAt = DateTime.now().toUtc().toIso8601String();
      final states = <({
        String id,
        String intent,
        String? doneAt,
        List<Tag> tags,
        RoutingKind shown,
      })>[
        (
          id: 'o1',
          intent: 'trash',
          doneAt: null,
          tags: const <Tag>[],
          shown: RoutingKind.trash,
        ),
        (
          id: 'o2',
          intent: 'next',
          doneAt: doneAt,
          tags: const <Tag>[],
          shown: RoutingKind.done,
        ),
        (
          id: 'o3',
          intent: 'maybe',
          doneAt: null,
          tags: const <Tag>[],
          shown: RoutingKind.maybe,
        ),
        (
          id: 'o4',
          intent: 'next',
          doneAt: null,
          tags: [alice],
          shown: RoutingKind.waitingFor,
        ),
        (
          id: 'o5',
          intent: 'next',
          doneAt: null,
          tags: const <Tag>[],
          shown: RoutingKind.nextAction,
        ),
      ];

      for (final state in states) {
        final todo = await insertOutcome(state.id,
            intent: state.intent, doneAt: state.doneAt);
        await tester.pumpWidget(ProviderScope(
          overrides: [databaseProvider.overrideWithValue(db)],
          child: MaterialApp(
            home: Scaffold(
              body: TaskStatusRow(todo: todo, tags: state.tags),
            ),
          ),
        ));
        await tester.pumpAndSettle();

        final dot = tester.widget<DecoratedBox>(find.descendant(
          of: find.byKey(const Key('status_pill')),
          matching: find.byWidgetPredicate((w) =>
              w is DecoratedBox &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).shape == BoxShape.circle),
        ));
        expect(
          (dot.decoration as BoxDecoration).color,
          state.shown.destinationStyle.color,
          reason: 'the pill shows ${state.shown} in the table\'s colour',
        );
      }
    });

    // The three routes below land the same columns whichever write path the
    // menu uses, so they pin the stored result, not the path. The one after
    // them is the case that tells `applyRouting` from a bare intent write.

    testWidgets('Someday stores the maybe intent', (tester) async {
      final todo = await insertOutcome('o1');
      await pumpStatusMenu(tester, todo);

      await tester.tap(find.widgetWithText(ListTile, 'Someday'));
      await tester.pumpAndSettle();
      await drainRealAsync(tester);

      final updated = await db.todoDao.getTodo('o1');
      expect(updated!.intent, 'maybe');
    });

    testWidgets('Trash stores the trash intent', (tester) async {
      final todo = await insertOutcome('o1');
      await pumpStatusMenu(tester, todo);

      await tester.tap(find.widgetWithText(ListTile, 'Trash'));
      await tester.pumpAndSettle();
      await drainRealAsync(tester);

      final updated = await db.todoDao.getTodo('o1');
      expect(updated!.intent, 'trash');
    });

    testWidgets('Done marks the Outcome done and ends the current Action',
        (tester) async {
      final todo = await insertOutcome('o1');
      await db.actionDao.setCurrentAction('o1', 'Do the thing',
          now: DateTime.now());
      await pumpStatusMenu(tester, todo);

      await tester.tap(find.widgetWithText(ListTile, 'Done'));
      await tester.pumpAndSettle();
      await drainRealAsync(tester);

      final updated = await db.todoDao.getTodo('o1');
      expect(updated!.doneAt, isNotNull);

      final action = await db.actionDao.getCurrentAction('o1');
      expect(action, isNull,
          reason: 'the current Action is terminated, not left current');
      final terminated = await db.actionDao.getTerminatedActions('o1');
      expect(terminated.single.action.role, 'done');
    });

    testWidgets('Next Action reopens a Someday Outcome that was marked Done',
        (tester) async {
      // Marking a Someday Outcome Done leaves its intent at `maybe`, so its
      // menu still offers Next Action. Routing to Next Action clears
      // `done_at` with the intent, so the Outcome is reopened; a bare intent
      // write would leave it Done. This is the case that tells the routing
      // path from a column write.
      final todo = await insertOutcome('o1',
          intent: 'maybe', doneAt: DateTime.now().toUtc().toIso8601String());
      await pumpStatusMenu(tester, todo);

      final nextAction = find.widgetWithText(ListTile, 'Next Action');
      expect(nextAction, findsOneWidget,
          reason: 'a Someday Outcome offers Next Action even when Done');
      await tester.tap(nextAction);
      await tester.pumpAndSettle();
      await drainRealAsync(tester);

      final updated = await db.todoDao.getTodo('o1');
      expect(updated!.intent, 'next');
      expect(updated.doneAt, isNull,
          reason: 'the route reopens the Outcome instead of leaving it Done');
    });
  });
}
