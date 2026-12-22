/// Journey: Search names the list each Outcome is on, and leaves Trash out
/// (#1514).
///
/// The real Search screen over a real in-memory database. Live Drift streams
/// run, so the test pumps bounded frames instead of `pumpAndSettle` — a list
/// that is still loading shows a spinner, and a spinner never lets
/// `pumpAndSettle` settle (TESTING.md).
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Intent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/intent.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/search_provider.dart';
import 'package:jeeves/screens/search/search_screen.dart';
import 'package:jeeves/widgets/outcome_row.dart';

import '../test_helpers.dart';

const _userId = 'local';

/// Bounded frames: long enough for a live Drift stream's first emission to
/// land.
///
/// The emission arrives on the real event loop, so the queue is drained inside
/// `runAsync`; the frames are bounded, so a pending animation cannot spin the
/// wait for ever.
Future<void> _settle(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Waits for [finder] to match, on the real event loop — the same reason
/// [_settle] does.
///
/// Bounded, so a row that never arrives fails the test rather than hanging it.
Future<void> _untilFound(
  WidgetTester tester,
  Finder finder, {
  int rounds = 20,
}) async {
  for (var i = 0; i < rounds && finder.evaluate().isEmpty; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// The Search screen's recent-searches list, empty. The real notifier reads
/// the synced preferences, which this test does not stand up.
class _EmptyRecentSearchesNotifier extends RecentSearchesNotifier {
  @override
  List<String> build() => const [];
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  ProviderContainer? container;
  late GoRouter router;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());

    await db.tagDao.upsertTag(TagsCompanion(
      id: const Value('alice'),
      name: const Value('Alice'),
      type: const Value('person'),
      userId: const Value(_userId),
    ));

    // Every Outcome answers to "passport", so the term finds them all and the
    // journey can tell a row left out on purpose from one that never matched.
    Future<void> outcome(
      String id,
      String title, {
      String intent = 'next',
      String? personTagId,
    }) async {
      final now = DateTime.now();
      await db.into(db.todos).insert(TodosCompanion(
            id: Value(id),
            title: Value(title),
            intent: Value(intent),
            userId: const Value(_userId),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
      if (personTagId != null) {
        await db.tagDao.assignTag(id, personTagId, _userId);
      }
    }

    await outcome('next', 'Renew the passport');
    await outcome('waiting', 'Order passport photos', personTagId: 'alice');
    await outcome('somedayPerson', 'Apply for a second passport',
        intent: 'maybe', personTagId: 'alice');
    await outcome('someday', 'Get a passport card', intent: 'maybe');
    await outcome('done', 'Send off the passport form');
    await db.todoDao.markDone('done');
    // Two Outcomes the user threw away: one never completed, one completed
    // first and trashed afterwards.
    await outcome('trashed', 'Cancel the passport appointment');
    await db.todoDao.setIntent('trashed', Intent.trash);
    await outcome('trashedDone', 'Report the lost passport');
    await db.todoDao.markDone('trashedDone');
    await db.todoDao.setIntent('trashedDone', Intent.trash);
  });

  tearDown(() async {
    router.dispose();
    await db.close();
  });

  Future<void> openSearch(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        // The recent-searches list would read the synced preferences; an
        // empty list keeps the Search screen's empty state deterministic.
        recentSearchesProvider.overrideWith(
          () => _EmptyRecentSearchesNotifier(),
        ),
      ],
    );
    router = GoRouter(
      initialLocation: '/search',
      routes: [
        // /search sits outside the shell, as in router.dart: it has its own
        // Scaffold and its own title bar.
        GoRoute(
          path: '/search',
          builder: (_, _) => const SearchScreen(),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container!,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _untilFound(tester, find.text('Start typing to search'));
    await _settle(tester);
  }

  /// Unmounts the widget tree and disposes the container, in that order: the
  /// container holds the drift watchers, and the tear-down's database close
  /// waits for queries nobody will read (TESTING.md, Frontend traps).
  ///
  /// It runs in the test body's `finally` rather than in a tear-down, because
  /// Flutter checks for pending timers when the body ends — and because a
  /// failed assertion must not skip it: the tear-down closes the database
  /// while the container still owns its drift subscriptions.
  Future<void> releaseApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      container?.dispose();
      await pumpEventQueue();
    });
  }

  /// The result row carrying [title].
  Finder rowOf(String title) => find.ancestor(
        of: find.text(title),
        matching: find.byType(OutcomeRow),
      );

  /// The chip text inside the row carrying [title].
  Finder chipIn(String title, String label) => find.descendant(
        of: rowOf(title),
        matching: find.text(label),
      );

  testWidgets('every result names its real list, and Trash stays out',
      (tester) async {
    await openSearch(tester);
    try {
      await tester.enterText(find.byType(TextField), 'passport');
      await _settle(tester);
      await _untilFound(tester, find.text('Renew the passport'));
      await _settle(tester);

      expect(find.byType(OutcomeRow), findsNWidgets(4),
          reason: 'the two trashed Outcomes are left out');
      expect(find.text('Cancel the passport appointment'), findsNothing);
      expect(find.text('Report the lost passport'), findsNothing);

      expect(chipIn('Renew the passport', 'Next'), findsOneWidget);
      expect(chipIn('Order passport photos', 'Waiting For'), findsOneWidget);
      expect(chipIn('Apply for a second passport', 'Someday'), findsOneWidget);
      expect(chipIn('Get a passport card', 'Someday'), findsOneWidget);
      expect(find.text('Waiting'), findsNothing,
          reason: 'a person tag alone no longer reads "Waiting"');

      // Include Done brings the completed Outcome in under its own name; the
      // trashed Outcomes stay out, completed first or not.
      await tester.tap(find.text('Include Done'));
      await _untilFound(tester, find.text('Send off the passport form'));
      await _settle(tester);

      expect(chipIn('Send off the passport form', 'Done'), findsOneWidget);
      expect(find.text('Cancel the passport appointment'), findsNothing);
      expect(find.text('Report the lost passport'), findsNothing);
      expect(find.byType(OutcomeRow), findsNWidgets(5));
    } finally {
      await releaseApp(tester);
    }
  });
}
