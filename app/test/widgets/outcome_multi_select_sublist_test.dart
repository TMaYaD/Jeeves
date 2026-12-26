import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/screens/next/next_screen.dart';
import 'package:jeeves/screens/someday_maybe/someday_maybe_screen.dart';
import 'package:jeeves/screens/someday_maybe/sublist_screen.dart';
import 'package:jeeves/widgets/outcome_multi_select.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

// ---------------------------------------------------------------------------
// The bulk Sublist action: file the selected Outcomes under a Sublist, and
// put them back in the default Someday/Maybe list (issue #1305).
// ---------------------------------------------------------------------------

/// Lets the real event loop run, so a Drift write and the streams it wakes
/// land before the next assertion (docs/TESTING.md).
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}

/// Reads through a real-async turn: a Drift query awaited inside
/// `testWidgets` would otherwise wait on a clock that never ticks.
Future<T> _real<T>(WidgetTester tester, Future<T> Function() body) async {
  final result = await tester.runAsync(body);
  return result as T;
}

Future<void> _insertOutcome(
  GtdDatabase db,
  String id,
  String title, {
  String intent = 'maybe',
  DateTime? clarifiedAt,
}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title),
        userId: const Value('local'),
        intent: Value(intent),
        lastClarifiedAt: Value(clarifiedAt),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
}

Future<String> _insertSublist(
    GtdDatabase db, String id, String name) async {
  await db.into(db.tags).insert(TagsCompanion(
        id: Value(id),
        name: Value(name),
        type: const Value('sublist'),
        userId: const Value('local'),
      ));
  return id;
}

/// Selects every row of the list: a long-press enters the mode with one row
/// selected, and "Select all" takes the rest.
Future<void> _selectAll(WidgetTester tester, String firstTitle) async {
  await tester.longPress(find.text(firstTitle));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Select all'));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
  });
  tearDown(() async => db.close());

  Future<void> pumpScreen(
    WidgetTester tester,
    ProviderContainer container,
    Widget screen,
  ) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: screen),
      ),
    );
    await _settle(tester);
  }

  testWidgets(
      'the Someday/Maybe list files the selected Outcomes under a Sublist',
      (tester) async {
    final clarifiedAt = DateTime.utc(2026, 1, 2, 3, 4, 5);
    await _real(tester, () async {
      await _insertOutcome(db, 'o1', 'Read a book', clarifiedAt: clarifiedAt);
      await _insertOutcome(db, 'o2', 'Learn the cello', clarifiedAt: clarifiedAt);
      await _insertOutcome(db, 'o3', 'Visit the museum', clarifiedAt: clarifiedAt);
      await _insertSublist(db, 'sub1', 'Books to read');
    });

    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await pumpScreen(tester, container, const SomedayMaybeScreen());

    await _selectAll(tester, 'Read a book');

    // The list offers the Sublist action.
    expect(find.byType(OutcomeSelectionBar), findsOneWidget);
    expect(find.text('Sublist'), findsOneWidget);

    await tester.tap(find.text('Sublist'));
    await tester.pumpAndSettle();
    expect(find.text('Move to Sublist'), findsOneWidget);
    await tester.tap(find.text('Books to read'));
    await _settle(tester);

    // All three Outcomes are filed under the Sublist.
    final links = await _real(
        tester, () => db.tagDao.sublistOfOutcomes({'o1', 'o2', 'o3'}));
    expect(links, hasLength(3));

    // Filing an Outcome under a Sublist is not a clarification.
    final todos = await _real(tester, () => db.select(db.todos).get());
    expect(todos, hasLength(3));
    for (final todo in todos) {
      expect(todo.lastClarifiedAt, clarifiedAt);
    }

    // And they leave the default list for the Sublist's own.
    expect(find.text('Read a book'), findsNothing);
  });

  testWidgets('the Next list does not offer the Sublist action',
      (tester) async {
    await _real(
        tester, () => _insertOutcome(db, 'n1', 'Call the plumber', intent: 'next'));

    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await pumpScreen(tester, container, const NextScreen());

    await tester.longPress(find.text('Call the plumber'));
    await tester.pumpAndSettle();

    expect(find.byType(OutcomeSelectionBar), findsOneWidget);
    expect(find.text('Sublist'), findsNothing);
  });

  testWidgets(
      'the Sublist list puts the selected Outcomes back in the default list',
      (tester) async {
    final sublistId = await _real(tester, () async {
      final id = await _insertSublist(db, 'sub1', 'Books to read');
      await _insertOutcome(db, 'o1', 'Read a book');
      await _insertOutcome(db, 'o2', 'Learn the cello');
      await db.tagDao.setSublistForOutcomes({'o1', 'o2'}, id, 'local');
      return id;
    });

    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await pumpScreen(
        tester, container, SublistScreen(sublistTagId: sublistId));

    await _selectAll(tester, 'Read a book');

    await tester.tap(find.text('Sublist'));
    await tester.pumpAndSettle();
    expect(find.text('Move to Sublist'), findsOneWidget);

    // The way back to the default list is on offer even though the Outcomes
    // hold no single Sublist between them.
    await tester.tap(find.text('Back to Someday/Maybe'));
    await _settle(tester);

    final links =
        await _real(tester, () => db.tagDao.sublistOfOutcomes({'o1', 'o2'}));
    expect(links, isEmpty);
    expect(find.text('Nothing in this Sublist'), findsOneWidget);
  });

  Future<void> selectAllAndPickSomeday(WidgetTester tester) async {
    await _selectAll(tester, 'Call the plumber');
    await tester.tap(find.text('Status'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Someday'));
    await _settle(tester);
  }

  Future<ProviderContainer> pumpTwoNextOutcomes(WidgetTester tester) async {
    await _real(tester, () async {
      await _insertOutcome(db, 'n1', 'Call the plumber', intent: 'next');
      await _insertOutcome(db, 'n2', 'Read a book', intent: 'next');
      await _insertSublist(db, 'sub1', 'Books to read');
    });
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await pumpScreen(tester, container, const NextScreen());
    return container;
  }

  testWidgets('bulk Status → Someday files every selected Outcome in the '
      'chosen Sublist', (tester) async {
    await pumpTwoNextOutcomes(tester);
    await selectAllAndPickSomeday(tester);

    expect(find.text('Move to Sublist'), findsOneWidget);
    // Bulk preselects nothing: the Outcomes may sit in different Sublists.
    expect(find.byIcon(Icons.check), findsNothing);
    await tester.tap(find.byKey(const Key('sublist_chooser_sub1')));
    await _settle(tester);

    final links =
        await _real(tester, () => db.tagDao.sublistOfOutcomes({'n1', 'n2'}));
    expect(links, {'n1': 'sub1', 'n2': 'sub1'});
    final todos = await _real(tester, () => db.select(db.todos).get());
    expect(todos.map((t) => t.intent), everyElement('maybe'));
    expect(find.byType(OutcomeSelectionBar), findsNothing);
  });

  testWidgets('dismissing the chooser from bulk Status writes nothing and '
      'keeps the selection', (tester) async {
    await pumpTwoNextOutcomes(tester);
    await selectAllAndPickSomeday(tester);
    expect(find.text('Move to Sublist'), findsOneWidget);

    await tester.tapAt(const Offset(10, 10));
    await _settle(tester);

    expect(find.text('Move to Sublist'), findsNothing);
    final todos = await _real(tester, () => db.select(db.todos).get());
    expect(todos.map((t) => t.intent), everyElement('next'));
    expect(find.byType(OutcomeSelectionBar), findsOneWidget);
  });
}
