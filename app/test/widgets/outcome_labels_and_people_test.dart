/// The shared Labels-and-people block (#1505): the one widget Task detail and
/// the Daily Planning peek both draw.
///
/// A real in-memory `GtdDatabase` and no stubbed providers, so the widget
/// reads live Drift watches: pump fixed durations, never `pumpAndSettle`
/// (TESTING.md).
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/outcome_labels_and_people.dart';

import '../test_helpers.dart';

const _userId = 'local';

/// The key prefix the harness draws the block under.
const _keyPrefix = 'block';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

Future<void> _seedOutcome(GtdDatabase db, String id) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Ship the release'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
}

/// Creates the tag and links it to the Outcome, in that order: the link row
/// then carries the tag's own rowid.
Future<void> _linkTag(
  GtdDatabase db,
  String todoId,
  String tagId,
  String name,
  String type,
) async {
  await db.tagDao.upsertTag(TagsCompanion(
    id: Value(tagId),
    name: Value(name),
    type: Value(type),
    userId: const Value(_userId),
  ));
  await db.tagDao.assignTag(todoId, tagId, _userId);
}

Widget _harness(GtdDatabase db) {
  return ProviderScope(
    overrides: [databaseProvider.overrideWithValue(db)],
    child: const MaterialApp(
      home: Scaffold(
        body: OutcomeLabelsAndPeople(
          outcomeId: 'o1',
          keyPrefix: _keyPrefix,
        ),
      ),
    ),
  );
}

/// Lets the live watches deliver and the frames rebuild, without settling.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}

/// Unmounts the tree inside the test body. The binding would otherwise do it
/// after the body, where Drift's stream-close timer is left pending.
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.runAsync(() => pumpEventQueue());
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  setUp(() => db = _openInMemory());
  tearDown(() async => db.close());

  test('sortPeopleByName orders by name, ignoring case, then by id', () {
    final sorted = sortPeopleByName(const [
      Tag(id: 'p3', name: 'Zoe', type: 'person', userId: _userId),
      Tag(id: 'p2', name: 'adam', type: 'person', userId: _userId),
      Tag(id: 'p1', name: 'Adam', type: 'person', userId: _userId),
    ]);
    expect(sorted.map((t) => t.name), ['Adam', 'adam', 'Zoe']);
  });

  testWidgets('lists the people an Outcome waits on alphabetically',
      (tester) async {
    await tester.runAsync(() async {
      await _seedOutcome(db, 'o1');
      // Zoe is linked first, so the unsorted order would read "Zoe, Adam".
      await _linkTag(db, 'o1', 'person-zoe', 'Zoe', 'person');
      await _linkTag(db, 'o1', 'person-adam', 'Adam', 'person');
    });
    await tester.pumpWidget(_harness(db));
    await _settle(tester);

    expect(
      find.descendant(
        of: find.byKey(const Key('${_keyPrefix}_delegates')),
        matching: find.text('Adam, Zoe'),
      ),
      findsOneWidget,
    );
    await _unmount(tester);
  });

  testWidgets('shows Nobody and both headings when nothing is linked',
      (tester) async {
    await tester.runAsync(() => _seedOutcome(db, 'o1'));
    await tester.pumpWidget(_harness(db));
    await _settle(tester);

    expect(
      find.descendant(
        of: find.byKey(const Key('${_keyPrefix}_delegates')),
        matching: find.text('Nobody'),
      ),
      findsOneWidget,
    );
    expect(find.text('LABELS'), findsOneWidget);
    expect(find.text('WAITING FOR'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('shows a linked Label and the add button', (tester) async {
    await tester.runAsync(() async {
      await _seedOutcome(db, 'o1');
      await _linkTag(db, 'o1', 'ctx-home', 'home', 'context');
    });
    await tester.pumpWidget(_harness(db));
    await _settle(tester);

    expect(find.text('@home'), findsOneWidget);
    expect(find.byKey(const Key('${_keyPrefix}_add_context')), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('tapping the people opens the person picker', (tester) async {
    await tester.runAsync(() async {
      await _seedOutcome(db, 'o1');
      await _linkTag(db, 'o1', 'person-alice', 'Alice', 'person');
    });
    await tester.pumpWidget(_harness(db));
    await _settle(tester);

    await tester.tap(find.byKey(const Key('${_keyPrefix}_delegates')));
    await _settle(tester);

    expect(find.text('Done'), findsOneWidget);
    await _unmount(tester);
  });
}
