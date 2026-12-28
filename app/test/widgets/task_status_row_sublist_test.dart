/// The status menu on Task detail asks for the Sublist before it sends an
/// Outcome to Someday (issue #1521).
///
/// The chooser opens over the menu, so dismissing it leaves the user where
/// they were with nothing written.
library;

import 'dart:async';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/tag_dao.dart' show sublistTagType;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/sync/collection_codecs.dart' show todosCollection;
import 'package:jeeves/sync/domain_op_capture.dart';
import 'package:jeeves/widgets/task_status_row.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';

Future<Todo> _insertOutcome(GtdDatabase db, {String intent = 'next'}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(
        TodosCompanion(
          id: const Value('o1'),
          title: const Value('Read a book'),
          intent: Value(intent),
          userId: const Value(_userId),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
  return (await db.todoDao.getTodo('o1'))!;
}

Future<void> _insertSublist(GtdDatabase db) => db.tagDao.upsertTag(
      const TagsCompanion(
        id: Value('sub-books'),
        name: Value('Books to read'),
        type: Value(sublistTagType),
        userId: Value(_userId),
      ),
    );

Future<String?> _sublistOf(GtdDatabase db) async {
  final links = await db.tagDao.sublistOfOutcomes({'o1'});
  return links['o1'];
}

Future<void> _openMenuAndTap(
  WidgetTester tester,
  GtdDatabase db,
  Todo todo,
  String tile,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Scaffold(body: TaskStatusRow(todo: todo, tags: const <Tag>[])),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('status_pill')));
  await tester.pumpAndSettle();
  await tester.tap(find.text(tile));
  await tester.pumpAndSettle();
  await drainRealAsync(tester);
}

void main() {
  setUpAll(configureSqliteForTests);

  late RecordingDomainOpCapture capture;
  late GtdDatabase db;
  setUp(() {
    capture = RecordingDomainOpCapture();
    db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
  });
  tearDown(() async => db.close());

  testWidgets('Someday files the Outcome in the chosen Sublist',
      (tester) async {
    final todo = await _insertOutcome(db);
    await _insertSublist(db);
    await _openMenuAndTap(tester, db, todo, 'Someday');

    expect(find.text('Move to Sublist'), findsOneWidget);
    await tester.tap(find.byKey(const Key('sublist_chooser_sub-books')));
    await tester.pumpAndSettle();
    await drainRealAsync(tester);

    expect((await db.todoDao.getTodo('o1'))?.intent, 'maybe');
    expect(await _sublistOf(db), 'sub-books');
    expect(find.text('Set Status'), findsNothing);
  });

  testWidgets('a second tap on Someday opens one chooser', (tester) async {
    final todo = await _insertOutcome(db);
    await _insertSublist(db);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          home: Scaffold(body: TaskStatusRow(todo: todo, tags: const <Tag>[])),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('status_pill')));
    await tester.pumpAndSettle();

    // Both taps land before the Sublists have been read.
    await tester.tap(find.text('Someday'));
    await tester.tap(find.text('Someday'));
    await tester.pumpAndSettle();
    await drainRealAsync(tester);
    await tester.pumpAndSettle();

    expect(find.text('Move to Sublist'), findsOneWidget);
  });

  testWidgets('dismissing the chooser leaves the menu open and writes nothing',
      (tester) async {
    final todo = await _insertOutcome(db);
    await _insertSublist(db);
    await _openMenuAndTap(tester, db, todo, 'Someday');
    expect(find.text('Move to Sublist'), findsOneWidget);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await drainRealAsync(tester);

    expect(find.text('Move to Sublist'), findsNothing);
    expect(find.text('Set Status'), findsOneWidget);
    expect((await db.todoDao.getTodo('o1'))?.intent, 'next');
    expect(await _sublistOf(db), isNull);

    // The dismissed question can be asked again.
    await tester.tap(find.text('Someday'));
    await tester.pumpAndSettle();
    await drainRealAsync(tester);
    expect(find.text('Move to Sublist'), findsOneWidget);
  });

  testWidgets('Restore to Someday/Maybe asks, with the old Sublist preselected',
      (tester) async {
    final todo = await _insertOutcome(db, intent: 'trash');
    await _insertSublist(db);
    await db.tagDao.setSublistOfOutcome('o1', _userId, 'sub-books');
    await _openMenuAndTap(tester, db, todo, 'Restore to Someday/Maybe');

    expect(
      find.descendant(
        of: find.byKey(const Key('sublist_chooser_sub-books')),
        matching: find.byIcon(Icons.check),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('sublist_chooser_default')));
    await tester.pumpAndSettle();
    await drainRealAsync(tester);

    expect((await db.todoDao.getTodo('o1'))?.intent, 'maybe');
    expect(await _sublistOf(db), isNull);
    expect(find.text('Set Status'), findsNothing);
  });

  testWidgets('with no Sublist, Someday is one tap', (tester) async {
    final todo = await _insertOutcome(db);
    await _openMenuAndTap(tester, db, todo, 'Someday');

    expect(find.text('Move to Sublist'), findsNothing);
    expect(find.text('Set Status'), findsNothing);
    expect((await db.todoDao.getTodo('o1'))?.intent, 'maybe');
  });

  group('a completion that lands while the menu is open (#1568)', () {
    const alreadyDone = 'This Outcome is already done, so it was not moved. '
        'To reopen it, use Restore.';

    Future<void> openMenu(WidgetTester tester, Todo todo) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [databaseProvider.overrideWithValue(db)],
          child: MaterialApp(
            home:
                Scaffold(body: TaskStatusRow(todo: todo, tags: const <Tag>[])),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('status_pill')));
      await tester.pumpAndSettle();
    }

    /// The completion, as a sync pull would land it under the open picker.
    Future<String> complete(WidgetTester tester) async {
      final doneAt = await tester.runAsync(() async {
        await db.todoDao.markDone('o1');
        return (await db.todoDao.getTodo('o1'))!.doneAt!;
      });
      return doneAt!;
    }

    Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
      await drainRealAsync(tester);
      await tester.pumpAndSettle();
    }

    testWidgets('Someday with no Sublist keeps it', (tester) async {
      final todo = await _insertOutcome(db);
      await openMenu(tester, todo);
      final doneAt = await complete(tester);

      await tapAndSettle(tester, find.text('Someday'));

      final row = (await db.todoDao.getTodo('o1'))!;
      expect(row.doneAt, doneAt);
      expect(row.intent, 'next');
      expect(find.text(alreadyDone), findsOneWidget);
    });

    testWidgets('Someday keeps it when it lands while the chooser is open',
        (tester) async {
      final todo = await _insertOutcome(db);
      await _insertSublist(db);
      await openMenu(tester, todo);
      await tapAndSettle(tester, find.text('Someday'));
      final doneAt = await complete(tester);

      await tapAndSettle(
          tester, find.byKey(const Key('sublist_chooser_sub-books')));

      final row = (await db.todoDao.getTodo('o1'))!;
      expect(row.doneAt, doneAt);
      expect(row.intent, 'next');
      expect(await _sublistOf(db), isNull);
      expect(find.text(alreadyDone), findsOneWidget);
    });

    testWidgets('Next on a Someday Outcome keeps it', (tester) async {
      final todo = await _insertOutcome(db, intent: 'maybe');
      await openMenu(tester, todo);
      final doneAt = await complete(tester);

      await tapAndSettle(tester, find.text('Next Action'));

      final row = (await db.todoDao.getTodo('o1'))!;
      expect(row.doneAt, doneAt);
      expect(row.intent, 'maybe');
      expect(find.text(alreadyDone), findsOneWidget);
    });

    testWidgets('Restore to Next still reopens it', (tester) async {
      final todo = await _insertOutcome(db, intent: 'trash');
      await openMenu(tester, todo);
      await complete(tester);

      await tapAndSettle(tester, find.text('Restore to Next'));

      final row = (await db.todoDao.getTodo('o1'))!;
      expect(row.doneAt, isNull);
      expect(row.intent, 'next');
      expect(find.text(alreadyDone), findsNothing);
    });
  });

  /// Opens the menu over a screen pushed on a home route, so that a menu that
  /// closes twice takes the screen with it.
  Future<void> openMenuOnPushedScreen(WidgetTester tester, Todo todo) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => Scaffold(
                      body: TaskStatusRow(todo: todo, tags: const <Tag>[]),
                    ),
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('status_pill')));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'closing the menu while the Sublists are read still moves to Someday',
      (tester) async {
    final todo = await _insertOutcome(db);
    await openMenuOnPushedScreen(tester, todo);

    // Hold the database, so the Sublist read is still pending when the menu
    // is closed.
    final release = Completer<void>();
    final holder = db.uncapturedTransaction(() => release.future);
    await tester.tap(find.text('Someday'));
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('Set Status'), findsNothing);

    release.complete();
    await holder;
    await drainRealAsync(tester);
    await tester.pumpAndSettle();

    expect((await db.todoDao.getTodo('o1'))?.intent, 'maybe');
    expect(find.byType(TaskStatusRow), findsOneWidget);
  });

  testWidgets(
      'closing the menu before the chooser can open writes nothing',
      (tester) async {
    final todo = await _insertOutcome(db);
    await _insertSublist(db);
    await openMenuOnPushedScreen(tester, todo);
    capture.clear();

    final release = Completer<void>();
    final holder = db.uncapturedTransaction(() => release.future);
    await tester.tap(find.text('Someday'));
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    release.complete();
    await holder;
    await drainRealAsync(tester);
    await tester.pumpAndSettle();

    // Which Sublist was never answered, so there is no verdict to write.
    expect(find.text('Move to Sublist'), findsNothing);
    expect((await db.todoDao.getTodo('o1'))?.intent, 'next');
    expect(capture.forCollection(todosCollection), isEmpty);
    expect(find.byType(TaskStatusRow), findsOneWidget);
  });

  testWidgets('Done tapped in a reopened menu wins over a pending Someday',
      (tester) async {
    final todo = await _insertOutcome(db);
    await openMenuOnPushedScreen(tester, todo);

    final release = Completer<void>();
    final holder = db.uncapturedTransaction(() => release.future);
    await tester.tap(find.text('Someday'));
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('status_pill')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    release.complete();
    await holder;
    await drainRealAsync(tester);
    await tester.pumpAndSettle();

    final outcome = await db.todoDao.getTodo('o1');
    expect(outcome?.intent, 'next');
    expect(outcome?.doneAt, isNotNull);
    expect(find.byType(TaskStatusRow), findsOneWidget);
  });

  // Done leaves the Intent as it was, so it is the case that comparing the
  // Intent before and after the read would miss.
  for (final later in ['Trash', 'Done']) {
    testWidgets('$later tapped while the Sublists are read wins over Someday',
        (tester) async {
      final todo = await _insertOutcome(db);
      await openMenuOnPushedScreen(tester, todo);

      // Hold the database, so the Sublist read is still pending when the
      // second tile is tapped.
      final release = Completer<void>();
      final holder = db.uncapturedTransaction(() => release.future);
      await tester.tap(find.text('Someday'));
      await tester.tap(find.text(later));
      await tester.pumpAndSettle();
      release.complete();
      await holder;
      await drainRealAsync(tester);
      await tester.pumpAndSettle();

      final outcome = await db.todoDao.getTodo('o1');
      expect(outcome?.intent, later == 'Trash' ? 'trash' : 'next');
      expect(outcome?.doneAt, later == 'Done' ? isNotNull : isNull);
      expect(find.byType(TaskStatusRow), findsOneWidget);
    });
  }

  testWidgets('Waiting For tapped while the Sublists are read wins over Someday',
      (tester) async {
    final todo = await _insertOutcome(db);
    await openMenuOnPushedScreen(tester, todo);

    final release = Completer<void>();
    final holder = db.uncapturedTransaction(() => release.future);
    await tester.tap(find.text('Someday'));
    await tester.tap(find.text('Waiting For ›'));
    await tester.pumpAndSettle();
    release.complete();
    await holder;
    await drainRealAsync(tester);
    await tester.pumpAndSettle();

    // Who the Outcome waits on is still being asked; Someday wrote nothing.
    expect((await db.todoDao.getTodo('o1'))?.intent, 'next');
    expect(find.byType(TaskStatusRow), findsOneWidget);

    // Leave the picker, and let its watch on the People wind down.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await drainRealAsync(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('a second tap on Someday with no Sublist writes once',
      (tester) async {
    final todo = await _insertOutcome(db);
    await openMenuOnPushedScreen(tester, todo);
    capture.clear();

    // Hold the database, so both taps are still reading the Sublists when the
    // first of them closes the menu.
    final release = Completer<void>();
    final holder = db.uncapturedTransaction(() => release.future);
    await tester.tap(find.text('Someday'));
    await tester.tap(find.text('Someday'));
    release.complete();
    await holder;
    await drainRealAsync(tester);
    await tester.pumpAndSettle();

    expect((await db.todoDao.getTodo('o1'))?.intent, 'maybe');
    expect(capture.forCollection(todosCollection), hasLength(1));
    // Only the menu closed, not the screen under it.
    expect(find.byType(TaskStatusRow), findsOneWidget);
  });
}
