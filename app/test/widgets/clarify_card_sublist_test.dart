/// Widget tests for the clarify card's Sublist chooser (issue #1305).
///
/// A user with Sublists wants to say *which* one when they put an Outcome
/// down, so tapping Someday opens the chooser instead of routing straight to
/// the default Someday/Maybe list. A user with no Sublists keeps the one tap.
///
/// The chooser writes nothing itself: it hands back a choice, and the routing
/// write that follows carries it, so the Outcome is never routed without the
/// Sublist it was filed under.
///
/// A Sublist deleted while the chooser is open cannot hold the Outcome, so
/// nothing is filed and the Outcome keeps the Sublist it was in (#1418).
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Action;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/tag_dao.dart' show sublistTagType;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/widgets/clarify_card.dart';
import 'package:jeeves/widgets/filing_report.dart';

import '../helpers/clarify_card.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

Future<Capture> _insertCapture(
  GtdDatabase db, {
  required String id,
  required String title,
}) async {
  final now = DateTime.now();
  await db.captureDao.insertCapture(
    CapturesCompanion(
      id: Value(id),
      title: Value(title),
      captureSource: const Value('manual'),
      userId: const Value(_userId),
      createdAt: Value(now),
      updatedAt: Value(now),
    ),
  );
  return (await db.captureDao.getCapture(id))!;
}

Future<Todo> _insertOutcome(
  GtdDatabase db, {
  required String id,
  required String title,
  String intent = 'next',
}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(
        TodosCompanion(
          id: Value(id),
          title: Value(title),
          intent: Value(intent),
          captureSource: const Value('manual'),
          userId: const Value(_userId),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
  return (await db.todoDao.getTodo(id))!;
}

Future<Tag> _insertSublist(
  GtdDatabase db, {
  required String id,
  required String name,
}) async {
  await db.tagDao.upsertTag(
    TagsCompanion(
      id: Value(id),
      name: Value(name),
      type: const Value(sublistTagType),
      userId: const Value(_userId),
    ),
  );
  return (db.select(db.tags)..where((t) => t.id.equals(id))).getSingle();
}

/// The Inbox surface: a Capture on its first pass. Routing creates a new
/// Outcome rather than editing one (ADR-0006).
///
/// The Sublists are read from the database, where the test puts them: the
/// chooser reads them once, at the tap.
Widget _captureHarness(
  GtdDatabase db, {
  required Capture capture,
}) {
  return ProviderScope(
    overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      // Static streams so drift's StreamQueryStore doesn't leave a pending
      // timer behind on dispose.
      captureProvider(capture.id).overrideWith((_) => Stream.value(capture)),
      captureTagHintsProvider(
        capture.id,
      ).overrideWith((_) => Stream.value(const <Tag>[])),
      personTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
      contextTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
      contextTagsWithCountProvider.overrideWith(
        (_) => Stream.value(const <TagWithCount>[]),
      ),
      projectTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: ClarifyCard.forCapture(
          captureId: capture.id,
          tagSection: ClarifyTagSection.editablePickers,
        ),
      ),
    ),
  );
}

/// The re-clarify surface: an Outcome that has already been through the flow.
Widget _outcomeHarness(
  GtdDatabase db, {
  required Todo todo,
}) {
  return ProviderScope(
    overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      taskDetailTodoProvider(todo.id).overrideWith((_) => Stream.value(todo)),
      ...clarifyHostOverrides(db, todo.id),
      personTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
      contextTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
      contextTagsWithCountProvider.overrideWith(
        (_) => Stream.value(const <TagWithCount>[]),
      ),
      projectTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
      taskTagsProvider(
        todo.id,
      ).overrideWith((_) => Stream.value(const <Tag>[])),
    ],
    child: MaterialApp(
      home: Scaffold(body: ClarifyCard.forOutcome(todoId: todo.id)),
    ),
  );
}

/// The Sublist an Outcome is in, as the Sublist chooser sees it.
Future<String?> _sublistOf(GtdDatabase db, String outcomeId) async {
  final links = await db.tagDao.sublistOfOutcomes({outcomeId});
  return links[outcomeId];
}

void main() {
  late GtdDatabase db;

  setUp(() {
    db = _openInMemory();
  });

  tearDown(() async {
    await db.close();
  });

  testWidgets('Capture → Someday → a Sublist creates a maybe Outcome in it', (
    tester,
  ) async {
    final capture = await _insertCapture(db, id: 'c1', title: 'Read a book');
    await _insertSublist(
      db,
      id: 'sub-books',
      name: 'Books to read',
    );

    await tester.pumpWidget(
      _captureHarness(db, capture: capture),
    );
    await tester.pumpAndSettle();

    await tapClarifyCardButton(tester, 'Someday');
    await tester.pumpAndSettle();

    // The chooser opened: the default list, the Sublist, and the row that
    // makes a new one.
    expect(find.text('Move to Sublist'), findsOneWidget);
    expect(find.text('Someday/Maybe'), findsOneWidget);
    expect(find.text('Books to read'), findsOneWidget);
    expect(find.text('New Sublist…'), findsOneWidget);

    await tester.tap(find.text('Books to read'));
    await tester.pumpAndSettle();

    await drainRealAsync(tester);
    final outcomeIds = await db.captureDao.outcomeIdsCreatedFrom(capture.id);
    expect(outcomeIds, hasLength(1));
    final outcome = await db.todoDao.getTodo(outcomeIds.single);
    expect(outcome!.intent, 'maybe');
    expect(await _sublistOf(db, outcomeIds.single), 'sub-books');
  });

  testWidgets('an Outcome in a Sublist → Someday → Someday/Maybe clears it', (
    tester,
  ) async {
    final todo = await _insertOutcome(db, id: 'o1', title: 'Read a book');
    final books = await _insertSublist(
      db,
      id: 'sub-books',
      name: 'Books to read',
    );
    await db.tagDao.setSublistOfOutcome(todo.id, _userId, books.id);

    await tester.pumpWidget(_outcomeHarness(db, todo: todo));
    await tester.pumpAndSettle();

    await tapClarifyCardButton(tester, 'Someday');
    await tester.pumpAndSettle();

    // The Sublist the Outcome is in now is preselected.
    expect(
      find.descendant(
        of: find.byKey(const Key('sublist_chooser_sub-books')),
        matching: find.byIcon(Icons.check),
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Someday/Maybe'));
    await tester.pumpAndSettle();

    await drainRealAsync(tester);
    final outcome = await db.todoDao.getTodo(todo.id);
    expect(outcome!.intent, 'maybe');
    expect(await _sublistOf(db, todo.id), isNull);
  });

  testWidgets('an Outcome moves from one Sublist to another', (tester) async {
    final todo = await _insertOutcome(db, id: 'o1', title: 'Read a book');
    final books = await _insertSublist(
      db,
      id: 'sub-books',
      name: 'Books to read',
    );
    await _insertSublist(
      db,
      id: 'sub-trips',
      name: 'Trips to take',
    );
    await db.tagDao.setSublistOfOutcome(todo.id, _userId, books.id);

    await tester.pumpWidget(
      _outcomeHarness(db, todo: todo),
    );
    await tester.pumpAndSettle();

    await tapClarifyCardButton(tester, 'Someday');
    await tester.pumpAndSettle();

    await tester.tap(find.text('Trips to take'));
    await tester.pumpAndSettle();

    await drainRealAsync(tester);
    final outcome = await db.todoDao.getTodo(todo.id);
    expect(outcome!.intent, 'maybe');
    expect(await _sublistOf(db, todo.id), 'sub-trips');
  });

  testWidgets('dismissing the chooser writes nothing', (tester) async {
    final capture = await _insertCapture(db, id: 'c1', title: 'Read a book');
    await _insertSublist(
      db,
      id: 'sub-books',
      name: 'Books to read',
    );

    await tester.pumpWidget(
      _captureHarness(db, capture: capture),
    );
    await tester.pumpAndSettle();

    await tapClarifyCardButton(tester, 'Someday');
    await tester.pumpAndSettle();
    expect(find.text('Move to Sublist'), findsOneWidget);

    // The barrier tap dismisses the sheet.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(find.text('Move to Sublist'), findsNothing);
    await drainRealAsync(tester);
    expect(await db.select(db.todos).get(), isEmpty);
    expect(await db.select(db.todoTags).get(), isEmpty);
  });

  testWidgets('with no Sublists, Someday routes in one tap as today', (
    tester,
  ) async {
    final capture = await _insertCapture(db, id: 'c1', title: 'Read a book');

    await tester.pumpWidget(_captureHarness(db, capture: capture));
    await tester.pumpAndSettle();

    await tapClarifyCardButton(tester, 'Someday');
    await tester.pumpAndSettle();

    // No chooser: the route landed on the tap.
    expect(find.text('Move to Sublist'), findsNothing);
    await drainRealAsync(tester);
    final outcomeIds = await db.captureDao.outcomeIdsCreatedFrom(capture.id);
    expect(outcomeIds, hasLength(1));
    final outcome = await db.todoDao.getTodo(outcomeIds.single);
    expect(outcome!.intent, 'maybe');
  });

  testWidgets('a vanished subject writes no link', (tester) async {
    final capture = await _insertCapture(db, id: 'c1', title: 'Read a book');
    await _insertSublist(
      db,
      id: 'sub-books',
      name: 'Books to read',
    );

    await tester.pumpWidget(
      _captureHarness(db, capture: capture),
    );
    await tester.pumpAndSettle();

    // The Capture goes away while the card is open: the card still shows it,
    // because the harness feeds it a static stream.
    await (db.delete(db.captures)..where((c) => c.id.equals('c1'))).go();

    await tapClarifyCardButton(tester, 'Someday');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Books to read'));
    await tester.pumpAndSettle();

    // Nothing was written: no Outcome, no link.
    await drainRealAsync(tester);
    expect(await db.select(db.todos).get(), isEmpty);
    expect(await db.select(db.todoTags).get(), isEmpty);
  });

  testWidgets('a Sublist that has gone is reported and nothing is filed', (
    tester,
  ) async {
    final capture = await _insertCapture(db, id: 'c1', title: 'Read a book');
    await _insertSublist(db, id: 'sub-books', name: 'Books to read');

    await tester.pumpWidget(_captureHarness(db, capture: capture));
    await tester.pumpAndSettle();

    await tapClarifyCardButton(tester, 'Someday');
    await tester.pumpAndSettle();

    // The Sublist is deleted while the chooser is open — a sync from another
    // Device does it. The chooser keeps the list it opened with.
    await db.tagDao.deleteTag('sub-books');
    await tester.tap(find.text('Books to read'));
    await tester.pumpAndSettle();

    expect(find.byKey(filingDestinationGoneSnackBarKey), findsOneWidget);
    // Nothing was filed: no Outcome, no link.
    expect(await db.select(db.todos).get(), isEmpty);
    expect(await db.select(db.todoTags).get(), isEmpty);
  });

  testWidgets('an Outcome keeps the Sublist it was in when the chosen one has '
      'gone', (tester) async {
    final todo = await _insertOutcome(db, id: 'o1', title: 'Read a book');
    final books = await _insertSublist(
      db,
      id: 'sub-books',
      name: 'Books to read',
    );
    await _insertSublist(db, id: 'sub-trips', name: 'Trips to take');
    await db.tagDao.setSublistOfOutcome(todo.id, _userId, books.id);

    await tester.pumpWidget(_outcomeHarness(db, todo: todo));
    await tester.pumpAndSettle();

    await tapClarifyCardButton(tester, 'Someday');
    await tester.pumpAndSettle();

    await db.tagDao.deleteTag('sub-trips');
    await tester.tap(find.text('Trips to take'));
    await tester.pumpAndSettle();

    expect(find.byKey(filingDestinationGoneSnackBarKey), findsOneWidget);
    // The Outcome stays where it was: not routed, and still in its Sublist.
    final outcome = await db.todoDao.getTodo(todo.id);
    expect(outcome!.intent, 'next');
    expect(await _sublistOf(db, todo.id), 'sub-books');
  });
}
