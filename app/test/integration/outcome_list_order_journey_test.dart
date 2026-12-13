/// The Next list's order: by Priority, then by due date (issue #1313).
///
/// The journey runs against a real database and the real list screen, so it
/// covers the rows, the sort and the live update together: the Outcome that
/// changes its Priority or its due date moves to its new place without a
/// reload.
library;

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/screens/common/gtd_list_screen.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// The titles of the Outcomes on the list, in the order they are drawn.
const _titles = [
  'Pay the invoice',
  'Order the parts',
  'Renew the passport',
  'Book the flights',
  'Call the plumber',
];

/// Seeds an Outcome on Next: [priority] is the stored rank, [dueDate] the
/// deadline, [createdAt] its place in the list's own order.
Future<void> _insertOutcome(
  GtdDatabase db, {
  required String id,
  required String title,
  int? priority,
  DateTime? dueDate,
  required DateTime createdAt,
}) async {
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title),
        priority: Value(priority),
        dueDate: Value(dueDate),
        userId: const Value(_userId),
        intent: const Value('next'),
        createdAt: Value(createdAt),
      ));
  await seedCurrentAction(
    db,
    outcomeId: id,
    text: 'work on $title',
    userId: _userId,
  );
}

/// The titles on the list, read off the screen: the row that is drawn
/// highest comes first.
Future<List<String>> _onScreenOrder(WidgetTester tester) async {
  final tops = <String, double>{};
  for (final title in _titles) {
    final finder = find.text(title);
    expect(finder, findsOneWidget, reason: 'the row "$title" is on the list');
    tops[title] = tester.getTopLeft(finder).dy;
  }
  final ordered = tops.keys.toList()
    ..sort((a, b) => tops[a]!.compareTo(tops[b]!));
  return ordered;
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() {
    db = GtdDatabase(NativeDatabase.memory());
  });
  tearDown(() async => db.close());

  testWidgets('Next lists Outcomes by Priority, then due date, and follows the '
      'edits', (tester) async {
    final now = DateTime.now();
    final created = DateTime(now.year, now.month, now.day, 9);
    // The list's own order is the creation order, so each Outcome gets its
    // own minute.
    await _insertOutcome(
      db,
      id: 'invoice',
      title: 'Pay the invoice',
      priority: OutcomePriority.low.storedRank,
      createdAt: created,
    );
    await _insertOutcome(
      db,
      id: 'parts',
      title: 'Order the parts',
      createdAt: created.add(const Duration(minutes: 1)),
    );
    await _insertOutcome(
      db,
      id: 'passport',
      title: 'Renew the passport',
      priority: OutcomePriority.high.storedRank,
      dueDate: now.add(const Duration(days: 3)),
      createdAt: created.add(const Duration(minutes: 2)),
    );
    await _insertOutcome(
      db,
      id: 'flights',
      title: 'Book the flights',
      priority: OutcomePriority.high.storedRank,
      dueDate: now.add(const Duration(days: 1)),
      createdAt: created.add(const Duration(minutes: 3)),
    );
    await _insertOutcome(
      db,
      id: 'plumber',
      title: 'Call the plumber',
      priority: OutcomePriority.medium.storedRank,
      createdAt: created.add(const Duration(minutes: 4)),
    );

    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => GtdListScreen(provider: nextProvider),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    try {
      await settleWithRealAsync(tester, rounds: 3);

      // High first, and inside High the earliest due date first. Then the
      // rest by Priority, and the Outcome with no Priority last.
      expect(
        await _onScreenOrder(tester),
        [
          'Book the flights',
          'Renew the passport',
          'Call the plumber',
          'Pay the invoice',
          'Order the parts',
        ],
      );

      // A Priority the user sets moves the Outcome up, without a reload.
      await tester.runAsync(() => db.todoDao.updateFields(
            'parts',
            priority: OutcomePriority.high,
          ));
      await settleWithRealAsync(tester, rounds: 3);

      expect(
        await _onScreenOrder(tester),
        [
          'Book the flights',
          'Renew the passport',
          'Order the parts',
          'Call the plumber',
          'Pay the invoice',
        ],
        reason: 'the Outcome with no Priority is High now, so it sits with '
            'the Highs — and with no due date, after the two that have one',
      );

      // A due date the user clears moves the Outcome down, behind the High
      // that carries no due date either.
      await tester.runAsync(() => db.todoDao.updateFields(
            'passport',
            clearDueDate: true,
          ));
      await settleWithRealAsync(tester, rounds: 3);

      expect(
        await _onScreenOrder(tester),
        [
          'Book the flights',
          'Order the parts',
          'Renew the passport',
          'Call the plumber',
          'Pay the invoice',
        ],
        reason: 'the Outcome with no due date sorts after the one that has '
            'one, and the two that have none keep the list\'s own order',
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      await settleWithRealAsync(tester, rounds: 1);
      router.dispose();
    }
  });
}
