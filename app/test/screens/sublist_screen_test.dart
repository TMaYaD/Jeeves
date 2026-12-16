/// A Sublist's page (issue #1305).
///
/// The page lists the Someday/Maybe Outcomes filed under that Sublist, and
/// leaves for the default Someday/Maybe list when the Sublist is gone — here
/// or on another device — rather than render an empty list under a blank
/// title.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart' hide Intent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/intent.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/screens/someday_maybe/sublist_screen.dart';

import '../helpers/record_surface_test_helpers.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';

Future<void> _sublist(GtdDatabase db, String tagId, {String name = 'Books'}) =>
    db.tagDao.upsertTag(TagsCompanion(
      id: Value(tagId),
      name: Value(name),
      type: const Value('sublist'),
      userId: const Value('local'),
    ));

Future<void> _file(GtdDatabase db, String todoId, String tagId) async {
  await db.into(db.todoTags).insert(TodoTagsCompanion(
    id: Value('tt-$tagId-$todoId'),
    todoId: Value(todoId),
    tagId: Value(tagId),
    userId: const Value('local'),
  ));
}

void main() {
  setUpAll(configureSqliteForTests);

  group('SublistScreen', () {
    late GtdDatabase db;

    setUp(() => db = openInMemoryDb());
    tearDown(() async => db.close());

    Widget buildScreen() => buildRecordSurfaceApp(
          db,
          path: '/sublists/books',
          screen: const SublistScreen(sublistTagId: 'books'),
        );

    // The shared harness has no default Someday/Maybe route, so a redirect
    // would have nowhere to land. This one does, and the assertions name the
    // destination.
    Widget buildScreenWithDefaultList() {
      final router = GoRouter(
        initialLocation: '/sublists/books',
        routes: [
          GoRoute(
            path: '/sublists/books',
            builder: (_, _) => const SublistScreen(sublistTagId: 'books'),
          ),
          GoRoute(
            path: '/someday-maybe',
            builder: (_, _) =>
                const Scaffold(body: Text('Someday/Maybe page')),
          ),
        ],
      );
      return ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp.router(routerConfig: router),
      );
    }

    testWidgets('lists the Outcomes filed under the Sublist', (tester) async {
      await _sublist(db, 'books');
      await insertClarifiedTodo(db, id: 'o1', title: 'Read a book');
      await db.todoDao.setIntent('o1', Intent.maybe);
      await _file(db, 'o1', 'books');
      await insertClarifiedTodo(db, id: 'o2', title: 'Read another');
      await db.todoDao.setIntent('o2', Intent.maybe);
      await _file(db, 'o2', 'trips');

      await tester.pumpWidget(buildScreen());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Read a book'), findsOneWidget);
      expect(find.text('Read another'), findsNothing);

      await disposeScreen(tester);
    });

    testWidgets('shows the empty state for a Sublist with no Outcomes',
        (tester) async {
      await _sublist(db, 'books');
      await tester.pumpWidget(buildScreen());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Nothing in this Sublist'), findsOneWidget);
      expect(
        find.text('File an Outcome under this Sublist to see it here.'),
        findsOneWidget,
      );

      await disposeScreen(tester);
    });

    testWidgets('leaves for the default list when its Sublist does not exist',
        (tester) async {
      // No `books` tag row: the Sublist was deleted elsewhere.
      await tester.pumpWidget(buildScreenWithDefaultList());
      await settleWithRealAsync(tester, rounds: 2);

      expect(find.text('Someday/Maybe page'), findsOneWidget);
      expect(find.text('Nothing in this Sublist'), findsNothing);

      await disposeScreen(tester);
    });

    testWidgets('leaves for the default list when its Sublist is deleted '
        'while the page is open', (tester) async {
      await _sublist(db, 'books');
      await tester.pumpWidget(buildScreenWithDefaultList());
      await settleWithRealAsync(tester, rounds: 2);
      expect(find.text('Nothing in this Sublist'), findsOneWidget);
      expect(find.text('Someday/Maybe page'), findsNothing);

      await tester.runAsync(() => db.tagDao.deleteTag('books'));
      await settleWithRealAsync(tester, rounds: 2);

      expect(find.text('Someday/Maybe page'), findsOneWidget);

      await disposeScreen(tester);
    });
  });
}
