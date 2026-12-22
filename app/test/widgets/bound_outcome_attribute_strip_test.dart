/// The attribute strip bound to a stored Outcome (issue #1524): the values it
/// shows, and the writes its editors make.
///
/// Providers are not stubbed here, so live Drift watches are running: pump
/// fixed durations, never `pumpAndSettle` while a stream is open (TESTING.md).
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/meta_chip.dart';
import 'package:jeeves/widgets/outcome_attribute_strip.dart';
import 'package:jeeves/widgets/priority_label.dart';
import 'package:jeeves/widgets/timeboxed_glyph.dart';

import '../test_helpers.dart';

const _userId = 'local';
const _outcomeId = 'report';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

/// An Outcome with the values the strip reads.
Future<Todo> _seedOutcome(
  GtdDatabase db, {
  String id = _outcomeId,
  String title = 'Write the report',
  String? energyLevel = 'high',
  int? timeEstimate = 125,
  DateTime? dueDate,
  OutcomePriority? priority,
}) async {
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title),
        userId: const Value(_userId),
        intent: const Value('next'),
        energyLevel: Value(energyLevel),
        timeEstimate: Value(timeEstimate),
        dueDate: Value(dueDate),
        priority: Value(priority?.storedRank),
        createdAt: Value(DateTime.now()),
        updatedAt: Value(DateTime.now()),
      ));
  return (await db.todoDao.getTodo(id))!;
}

Widget _harness(GtdDatabase db, Todo todo, {AsyncValue<int>? timeLogged}) {
  return ProviderScope(
    overrides: [databaseProvider.overrideWithValue(db)],
    child: MaterialApp(
      home: Scaffold(
        body: BoundOutcomeAttributeStrip(
          outcome: todo,
          keyPrefix: 'probe',
          timeLoggedMinutes: timeLogged,
        ),
      ),
    ),
  );
}

/// Lets the live watches re-emit and the sheets finish sliding in.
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

/// The stored row, read raw: `getTodo`'s projection folds the current
/// Action's values over the Outcome's columns, which can hide a write.
Future<Todo> _rawRow(WidgetTester tester, GtdDatabase db, String id) async {
  final row = (await tester.runAsync(
    () => (db.select(db.todos)..where((t) => t.id.equals(id))).getSingle(),
  ))!;
  return row;
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  setUp(() => db = _openInMemory());
  tearDown(() async => db.close());

  testWidgets('shows the values of the Outcome it is bound to', (tester) async {
    final todo = await _seedOutcome(
      db,
      dueDate: DateTime(2030, 3, 15),
      priority: OutcomePriority.high,
    );
    await tester.pumpWidget(_harness(db, todo));
    await _settle(tester);

    expect(find.byType(PriorityLabel), findsOneWidget);
    expect(
      tester.widgetList<MetaChip>(find.byType(MetaChip)).map((chip) => chip.label),
      ['High', '2h 5m', 'Mar 15, 2030'],
    );
    expect(find.byKey(const Key('probe_priority')), findsOneWidget);
    expect(find.byKey(const Key('probe_energy')), findsOneWidget);
    expect(find.byKey(const Key('probe_time')), findsOneWidget);
    expect(find.byKey(const Key('probe_due')), findsOneWidget);
    expect(find.byKey(const Key('probe_due_clear')), findsOneWidget);
    // No logged time: the caller passes none, so the chip is not there.
    expect(find.text('No time logged yet'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('shows the logged time it is given', (tester) async {
    final todo = await _seedOutcome(db);
    await tester.pumpWidget(_harness(db, todo, timeLogged: const AsyncData(30)));
    await _settle(tester);

    expect(find.text('30m'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('a Timeboxed current Action marks the estimate', (tester) async {
    final now = DateTime.now().toUtc();
    await db.todoDao.insertOutcome(
      id: _outcomeId,
      title: 'Write the report',
      userId: _userId,
      now: now,
    );
    await db.actionDao.setCurrentAction(
      _outcomeId,
      'Draft the report',
      timeEstimate: 30,
      now: now,
    );
    await db.todoDao.updateFields(_outcomeId, timeboxed: true, now: now);
    final todo = (await db.todoDao.getTodo(_outcomeId))!;

    await tester.pumpWidget(_harness(db, todo));
    await _settle(tester);

    expect(find.byType(TimeboxedGlyph), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('the energy editor writes the level to the row', (tester) async {
    final todo = await _seedOutcome(db, priority: OutcomePriority.high);
    await tester.pumpWidget(_harness(db, todo));
    await _settle(tester);

    await tester.tap(find.byKey(const Key('probe_energy')));
    await _settle(tester);
    await tester.tap(find.text('Low'));
    await _settle(tester);

    expect((await _rawRow(tester, db, _outcomeId)).energyLevel, 'low');
    await _unmount(tester);
  });

  testWidgets('the Priority editor writes the level to the row', (tester) async {
    final todo = await _seedOutcome(db, priority: OutcomePriority.high);
    await tester.pumpWidget(_harness(db, todo));
    await _settle(tester);

    await tester.tap(find.byKey(const Key('probe_priority')));
    await _settle(tester);
    await tester.tap(find.text('Low'));
    await _settle(tester);

    expect(
      (await _rawRow(tester, db, _outcomeId)).priority,
      OutcomePriority.low.storedRank,
    );
    await _unmount(tester);
  });

  testWidgets('the clear-date control removes the stored date', (tester) async {
    final todo = await _seedOutcome(db, dueDate: DateTime(2030, 3, 15));
    await tester.pumpWidget(_harness(db, todo));
    await _settle(tester);

    await tester.tap(find.byKey(const Key('probe_due_clear')));
    await _settle(tester);

    expect((await _rawRow(tester, db, _outcomeId)).dueDate, isNull);
    await _unmount(tester);
  });
}
