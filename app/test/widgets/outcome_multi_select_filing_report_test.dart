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
import 'package:jeeves/widgets/filing_report.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../sync/harness/fault_injecting_store.dart';
import '../test_helpers.dart';

// ---------------------------------------------------------------------------
// The bulk Folder and Sublist actions say when nothing was filed or moved
// (issue #1404).
// ---------------------------------------------------------------------------

/// Lets the real event loop run, so a Drift write and the streams it wakes
/// land before the next assertion (docs/TESTING.md).
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<T> _real<T>(WidgetTester tester, Future<T> Function() body) async {
  final result = await tester.runAsync(body);
  return result as T;
}

Future<void> _insertOutcome(
    GtdDatabase db, String id, String title, String intent) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title),
        userId: const Value('local'),
        intent: Value(intent),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
}

Future<void> _insertTag(GtdDatabase db, String id, String type) =>
    db.tagDao.upsertTag(TagsCompanion(
      id: Value(id),
      name: Value(id),
      type: Value(type),
      userId: const Value('local'),
    ));

Future<void> _selectAll(WidgetTester tester, String firstTitle) async {
  await tester.longPress(find.text(firstTitle));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Select all'));
  await tester.pumpAndSettle();
}

Finder _rowIn(String name) =>
    find.descendant(of: find.byType(AlertDialog), matching: find.text(name));

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late FaultInjectingInterceptor faults;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    faults = FaultInjectingInterceptor();
    db = GtdDatabase(NativeDatabase.memory().interceptWith(faults));
  });
  tearDown(() async => db.close());

  Future<void> pumpScreen(WidgetTester tester, Widget screen) async {
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: screen),
      ),
    );
    await _settle(tester);
  }

  Future<Map<String, Set<String>>> linksByOutcome(WidgetTester tester) async {
    final rows = await _real(tester, () => db.select(db.todoTags).get());
    final byOutcome = <String, Set<String>>{};
    for (final row in rows) {
      byOutcome.putIfAbsent(row.todoId, () => {}).add(row.tagId);
    }
    return byOutcome;
  }

  Future<void> insertFolderedOutcomes(WidgetTester tester) =>
      _real(tester, () async {
        await _insertTag(db, 'folder-a', 'project');
        await _insertTag(db, 'folder-b', 'project');
        await _insertOutcome(db, 'x', 'Call the plumber', 'next');
        await _insertOutcome(db, 'y', 'Water the plants', 'next');
        await db.tagDao.setProjectForOutcomes({'x', 'y'}, 'folder-a', 'local');
      });

  void expectNoFilingReport() {
    expect(find.byKey(filingDestinationGoneSnackBarKey), findsNothing);
    expect(find.byKey(filingFailedSnackBarKey), findsNothing);
  }

  testWidgets('bulk Sublist: a Sublist that has gone is reported',
      (tester) async {
    await _real(tester, () async {
      await _insertOutcome(db, 'o1', 'Read a book', 'maybe');
      await _insertOutcome(db, 'o2', 'Learn the cello', 'maybe');
      await _insertTag(db, 'sub1', 'sublist');
    });
    await pumpScreen(tester, const SomedayMaybeScreen());
    await _selectAll(tester, 'Read a book');

    await tester.tap(find.text('Sublist'));
    await tester.pumpAndSettle();
    await _real(tester, () => db.tagDao.deleteTag('sub1'));
    await tester.tap(_rowIn('sub1'));
    await _settle(tester);

    expect(find.byKey(filingDestinationGoneSnackBarKey), findsOneWidget);
    expect(find.byKey(filingFailedSnackBarKey), findsNothing);
    expect(await linksByOutcome(tester), isEmpty);
  });

  testWidgets('bulk Folder: a Folder that has gone is reported',
      (tester) async {
    await insertFolderedOutcomes(tester);
    await pumpScreen(tester, const NextScreen());
    await _selectAll(tester, 'Call the plumber');

    await tester.tap(find.text('Folder'));
    await tester.pumpAndSettle();
    await _real(tester, () => db.tagDao.deleteTag('folder-b'));
    await tester.tap(_rowIn('folder-b'));
    await _settle(tester);

    expect(find.byKey(filingDestinationGoneSnackBarKey), findsOneWidget);
    expect(find.byKey(filingFailedSnackBarKey), findsNothing);
    expect(await linksByOutcome(tester), {
      'x': {'folder-a'},
      'y': {'folder-a'},
    });
  });

  testWidgets('bulk Sublist: Outcomes already in the Sublist say nothing',
      (tester) async {
    await _real(tester, () async {
      await _insertOutcome(db, 'o1', 'Read a book', 'maybe');
      await _insertOutcome(db, 'o2', 'Learn the cello', 'maybe');
      await _insertTag(db, 'sub1', 'sublist');
      await db.tagDao.setSublistForOutcomes({'o1', 'o2'}, 'sub1', 'local');
    });
    // Both Outcomes sit in the Sublist, so the default list is empty: use the
    // Sublist's own list.
    await pumpScreen(tester, const SublistScreen(sublistTagId: 'sub1'));
    await _selectAll(tester, 'Read a book');

    await tester.tap(find.text('Sublist'));
    await tester.pumpAndSettle();
    await tester.tap(_rowIn('sub1'));
    await _settle(tester);

    expectNoFilingReport();
    expect(await linksByOutcome(tester), {
      'o1': {'sub1'},
      'o2': {'sub1'},
    });
  });

  testWidgets('bulk Folder: a write that throws is reported and rolled back',
      (tester) async {
    await insertFolderedOutcomes(tester);
    await pumpScreen(tester, const NextScreen());
    await _selectAll(tester, 'Call the plumber');

    // The first Outcome's link lands, the second's throws: the batch must
    // leave neither behind.
    faults.failNthInsertInto('todo_tags', 2, includeInsertOrReplace: true);
    await tester.tap(find.text('Folder'));
    await tester.pumpAndSettle();
    await tester.tap(_rowIn('folder-b'));
    await _settle(tester);

    expect(faults.firedCount, 1);
    expect(find.byKey(filingFailedSnackBarKey), findsOneWidget);
    expect(find.byKey(filingDestinationGoneSnackBarKey), findsNothing);
    expect(await linksByOutcome(tester), {
      'x': {'folder-a'},
      'y': {'folder-a'},
    });
  });

  testWidgets('bulk Sublist: a write that throws is reported and rolled back',
      (tester) async {
    await _real(tester, () async {
      await _insertOutcome(db, 'o1', 'Read a book', 'maybe');
      await _insertOutcome(db, 'o2', 'Learn the cello', 'maybe');
      await _insertTag(db, 'sub1', 'sublist');
    });
    await pumpScreen(tester, const SomedayMaybeScreen());
    await _selectAll(tester, 'Read a book');

    faults.failNthInsertInto('todo_tags', 2, includeInsertOrReplace: true);
    await tester.tap(find.text('Sublist'));
    await tester.pumpAndSettle();
    await tester.tap(_rowIn('sub1'));
    await _settle(tester);

    expect(faults.firedCount, 1);
    expect(find.byKey(filingFailedSnackBarKey), findsOneWidget);
    expect(find.byKey(filingDestinationGoneSnackBarKey), findsNothing);
    expect(await linksByOutcome(tester), isEmpty);
  });
}

