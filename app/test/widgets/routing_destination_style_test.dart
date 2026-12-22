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
}
