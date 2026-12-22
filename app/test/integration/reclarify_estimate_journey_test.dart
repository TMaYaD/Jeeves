/// Re-clarifying an Outcome shows its estimate and whether it is a limit
/// (GitHub #1504).
///
/// Over a real in-memory store and the real clarify card: an Outcome whose
/// current Action carries a 45m limit shows '45m' as the chosen estimate —
/// 45m is not one of the clarify presets — and wears the Timeboxed mark, the
/// same mark Task detail and Peek put after an estimate. Choosing another
/// estimate writes through to the Action, and the Action stays a limit.
///
/// Harness rules this file obeys (docs/TESTING.md):
///
/// * **The store is built outside the fake zone.** A widget-test body runs
///   under `FakeAsync`, which cannot advance a real `NativeDatabase` round
///   trip, so a store built inside one never finishes its first write. The
///   staging runs through `tester.runAsync`.
/// * **The container is disposed in that same real zone**, so Drift's cleanup
///   timers can finish before Flutter checks for pending timers.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/clarify_card.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';
import 'package:jeeves/widgets/timeboxed_glyph.dart';

import '../helpers/clarify_card.dart' show pinAllOnOneScreen;
import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// The Outcome under test.
const _outcomeId = 'o1';

/// The store and the container one scenario runs against.
class _Scenario {
  _Scenario(this.db, this.container);

  final GtdDatabase db;
  final ProviderContainer container;

  /// Disposes the container and closes the store. Called in the real async
  /// zone: a Drift subscription's cleanup timers must be able to finish.
  Future<void> dispose() async {
    container.dispose();
    await db.close();
  }
}

/// Builds the store, seeds it and makes the container — outside the fake
/// zone, where a real database round trip can complete.
Future<_Scenario> _stage(
  WidgetTester tester, {
  required Future<void> Function(GtdDatabase db) seed,
}) async {
  final scenario = await tester.runAsync(() async {
    final db = GtdDatabase(NativeDatabase.memory());
    await seed(db);
    final container = ProviderContainer(overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
    ]);
    return _Scenario(db, container);
  });
  expect(scenario, isNotNull, reason: 'the store could not be staged');
  return scenario!;
}

/// Unmounts the card and disposes the store, the disposal in the real async
/// zone.
Future<void> _teardown(WidgetTester tester, _Scenario scenario) async {
  // Unmount first: a widget must not read a disposed container.
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await tester.runAsync(() => scenario.dispose());
}

/// Seeds the Outcome and its current Action.
///
/// The estimate and the Timeboxed switch are Action-grain, so the Action
/// carries both: the card reads the estimate through the Outcome and the
/// limit through the Action, the way Task detail and Peek read them.
Future<void> _seedOutcome(
  GtdDatabase db, {
  required int timeEstimate,
  required bool timeboxed,
}) async {
  final now = DateTime.utc(2026, 12, 12, 9);
  await db.into(db.todos).insert(TodosCompanion(
        id: const Value(_outcomeId),
        title: const Value('Write the brief'),
        intent: const Value('next'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  await db.into(db.actions).insert(ActionsCompanion(
        id: const Value('a1'),
        outcomeId: const Value(_outcomeId),
        userId: const Value(_userId),
        actionText: const Value('Draft the outline'),
        role: const Value('current'),
        timeEstimate: Value(timeEstimate),
        timeboxed: Value(timeboxed),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
}

/// Mounts the clarify card on the Outcome, the way the Re-clarify route
/// does.
Future<void> _pumpCard(WidgetTester tester, _Scenario scenario) async {
  tester.view.physicalSize = const Size(420, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: scenario.container,
      child: const MaterialApp(
        home: Scaffold(
          body: ClarifyCard.forOutcome(todoId: _outcomeId),
        ),
      ),
    ),
  );
  await settleWithRealAsync(tester);
}

/// The chip the picker shows for [label].
Finder _chip(String label) => find.widgetWithText(ClarifyEstimateChip, label);

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a limit shows as the chosen estimate and wears the mark',
      (tester) async {
    final scenario = await _stage(
      tester,
      seed: (db) => _seedOutcome(db, timeEstimate: 45, timeboxed: true),
    );

    try {
      await _pumpCard(tester, scenario);

      // The estimate the Outcome carries is the chosen one, even though 45m
      // is not one of the clarify presets.
      expect(
        tester.widget<ClarifyEstimateChip>(_chip('45m')).selected,
        isTrue,
        reason: 'the stored estimate is the chosen chip',
      );

      // And the mark says the estimate is a limit rather than a guess.
      expect(
        find.descendant(of: _chip('45m'), matching: find.byType(TimeboxedGlyph)),
        findsOneWidget,
        reason: 'the chosen estimate wears the mark',
      );
      expect(
        find.byType(TimeboxedGlyph),
        findsOneWidget,
        reason: 'only the chosen estimate wears the mark',
      );
    } finally {
      await _teardown(tester, scenario);
    }
  });

  testWidgets('another estimate writes through and the Action stays a limit',
      (tester) async {
    final scenario = await _stage(
      tester,
      seed: (db) => _seedOutcome(db, timeEstimate: 45, timeboxed: true),
    );

    try {
      await _pumpCard(tester, scenario);

      // Pick another estimate on the card.
      await tester.tap(_chip('30m'));
      await settleWithRealAsync(tester);

      // The Outcome carries the new estimate...
      final todo =
          (await tester.runAsync(() => scenario.db.todoDao.getTodo(_outcomeId)))!;
      expect(todo.timeEstimate, 30,
          reason: 'the Outcome carries the estimate that was picked');

      // ...and so does the Action, which stays a limit: the estimate is the
      // limit, so a new estimate is a new limit, not the end of one.
      final action = (await tester.runAsync(
        () => scenario.db.actionDao.getCurrentAction(_outcomeId),
      ))!;
      expect(action.timeEstimate, 30,
          reason: 'the Action carries the estimate that was picked');
      expect(action.timeboxed, isTrue,
          reason: 'the Action is still a limit');
    } finally {
      await _teardown(tester, scenario);
    }
  });

  testWidgets('an estimate that is not a limit wears no mark', (tester) async {
    final scenario = await _stage(
      tester,
      seed: (db) => _seedOutcome(db, timeEstimate: 45, timeboxed: false),
    );

    try {
      await _pumpCard(tester, scenario);

      // The estimate is still the chosen one...
      expect(
        tester.widget<ClarifyEstimateChip>(_chip('45m')).selected,
        isTrue,
        reason: 'the stored estimate is the chosen chip',
      );

      // ...but nothing says it is a limit, because it is not one.
      expect(find.byType(TimeboxedGlyph), findsNothing);
    } finally {
      await _teardown(tester, scenario);
    }
  });
}
