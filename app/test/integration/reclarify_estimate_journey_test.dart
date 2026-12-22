/// Re-clarifying an Outcome shows its estimate and whether it is a limit
/// (GitHub #1504).
///
/// Over a real in-memory store and the real review screen: the Weekly
/// Review's Next step offers "Re-clarify…", which opens the clarify card on
/// an Outcome that already has a current Action. The card shows that
/// Action's estimate — 45m, say, which is not one of the clarify presets —
/// as the chosen estimate, and wears the Timeboxed mark, the same mark Task
/// detail and Peek put after an estimate. Choosing another estimate writes
/// through to the Outcome and to the Action, the Action stays a limit, and
/// the card says so on screen.
///
/// Harness rules this file obeys (docs/TESTING.md):
///
/// * **The store is built outside the fake zone.** A widget-test body runs
///   under `FakeAsync`, which cannot advance a real `NativeDatabase` round
///   trip, so a store built inside one never finishes its first write. The
///   staging runs through `tester.runAsync`.
/// * **The container is disposed in that same real zone**, so Drift's cleanup
///   timers can finish before Flutter checks for pending timers.
/// * **The synced preferences are built outside the fake zone too.** The
///   Weekly Review's snapshot loaders await them, and their migration cannot
///   run inside the fake zone.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/screens/periodic_review/periodic_review_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/clarify_card.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';
import 'package:jeeves/widgets/timeboxed_glyph.dart';

import '../helpers/clarify_card.dart' show clarifyCardList, pinAllOnOneScreen;
import '../helpers/fake_location_source.dart';
import '../helpers/periodic_review_test_helpers.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// The Outcome under test.
const _outcomeId = 'o1';

/// The current Action under test.
const _actionId = 'a1';

/// The Outcome's title, as the Next step shows it.
const _outcomeTitle = 'Write the brief';

/// Sunday 2026-11-29, noon.
final DateTime _now = DateTime(2026, 11, 29, 12);

/// The store and the container one scenario runs against.
class _Scenario {
  _Scenario(this.db, this.container, this.preferences);

  final GtdDatabase db;
  final ProviderContainer container;

  /// The listener that keeps the synced preferences alive.
  final ProviderSubscription<AsyncValue<SyncedPreferences>> preferences;

  /// Disposes the container and closes the store. Called in the real async
  /// zone: a Drift subscription's cleanup timers must be able to finish.
  Future<void> dispose() async {
    preferences.close();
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
      locationSourceProvider.overrideWithValue(FakeLocationSource()),
      notificationServiceProvider
          .overrideWithValue(StubPeriodicReviewNotificationService()),
      clockProvider.overrideWith((ref) => () => _now),
    ]);
    // The Weekly Review's snapshot loaders await the synced preferences, and
    // their migration cannot run inside the fake zone. Build the provider
    // here, in the real zone, and keep a listener so it stays alive for the
    // rest of the scenario (docs/TESTING.md).
    final preferences = container.listen(syncedPreferencesProvider, (_, _) {});
    await container.read(syncedPreferencesProvider.future);
    return _Scenario(db, container, preferences);
  });
  expect(scenario, isNotNull, reason: 'the store could not be staged');
  return scenario!;
}

/// Unmounts the screen and disposes the store, the disposal in the real async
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
/// carries both: the card reads the estimate through the Outcome — which
/// resolves to the current Action's own value — and the limit through the
/// Action, the way Task detail and Peek read them.
Future<void> _seedOutcome(
  GtdDatabase db, {
  required int timeEstimate,
  required bool timeboxed,
}) async {
  final created = DateTime.utc(2026, 11, 29, 9);
  await db.into(db.todos).insert(TodosCompanion(
        id: const Value(_outcomeId),
        title: const Value(_outcomeTitle),
        intent: const Value('next'),
        userId: const Value(_userId),
        createdAt: Value(created),
        updatedAt: Value(created),
      ));
  await db.into(db.actions).insert(ActionsCompanion(
        id: const Value(_actionId),
        outcomeId: const Value(_outcomeId),
        userId: const Value(_userId),
        actionText: const Value('Draft the outline'),
        role: const Value('current'),
        timeEstimate: Value(timeEstimate),
        timeboxed: Value(timeboxed),
        createdAt: Value(created),
        updatedAt: Value(created),
      ));
}

/// Opens the Weekly Review, goes to its Next step and opens the re-clarify
/// card on the Outcome — the route the user takes.
Future<void> _openReclarify(WidgetTester tester, _Scenario scenario) async {
  await tester.pumpWidget(UncontrolledProviderScope(
    container: scenario.container,
    child: const MaterialApp(home: PeriodicReviewScreen()),
  ));
  await settleWithRealAsync(tester);

  await tester.runAsync(() async {
    await scenario.container
        .read(periodicReviewProvider.notifier)
        .goToStep(PeriodicReviewNotifier.kStepNext);
  });
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));

  // The Next step shows the Outcome, and offers the Re-clarify…
  // sub-flow.
  await pumpUntilFound(tester, find.text(_outcomeTitle));
  expect(find.text(_outcomeTitle), findsOneWidget);
  expect(find.text('Re-clarify…'), findsOneWidget);
  await tester.tap(find.text('Re-clarify…'));
  await settleWithRealAsync(tester);

  // The card on the Outcome is up.
  await pumpUntilFound(tester, find.byType(ClarifyCard));
  expect(find.byType(ClarifyCard), findsOneWidget);
}

/// Every estimate chip the card shows.
Finder _chips() => find.descendant(
      of: find.byType(ClarifyCard),
      matching: find.byType(ClarifyEstimateChip),
    );

/// The estimate chip the card shows for [label].
Finder _chip(String label) => find.descendant(
      of: find.byType(ClarifyCard),
      matching: find.widgetWithText(ClarifyEstimateChip, label),
    );

/// The scrollable that owns the clarify card's list.
Finder _cardScrollable() => find
    .descendant(of: clarifyCardList(), matching: find.byType(Scrollable))
    .first;

/// Whether [chip] is built and lies wholly inside the card's list.
bool _insideTheList(WidgetTester tester, Finder chip) {
  if (chip.evaluate().isEmpty) return false;
  final chipRect = tester.getRect(chip);
  final listRect = tester.getRect(clarifyCardList());
  return chipRect.top >= listRect.top && chipRect.bottom <= listRect.bottom;
}

/// Scrolls the clarify card's list until the chip labelled [label] is built
/// and lies wholly inside the list.
///
/// The card is a long lazy list: the estimate row sits below the fold on the
/// test surface, and the list builds only what is near the viewport — so a
/// chip that is not built cannot be tapped or read. The list is moved by
/// jumping its scroll position, not by dragging it: a drag that began on one
/// of the card's text fields would move the caret instead of the list.
Future<void> _scrollToChip(WidgetTester tester, String label) async {
  final chip = _chip(label);
  for (var attempt = 0; attempt < 20; attempt++) {
    if (_insideTheList(tester, chip)) break;
    final position = tester.state<ScrollableState>(_cardScrollable()).position;
    final above = chip.evaluate().isNotEmpty &&
        tester.getRect(chip).top < tester.getRect(clarifyCardList()).top;
    final target = (above ? position.pixels - 200 : position.pixels + 200)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    position.jumpTo(target);
    await tester.pump();
  }
  expect(chip, findsOneWidget,
      reason: 'the $label chip never came into view');
}

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a limit shows as the chosen estimate and wears the mark',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final scenario = await _stage(
      tester,
      seed: (db) => _seedOutcome(db, timeEstimate: 45, timeboxed: true),
    );

    try {
      await _openReclarify(tester, scenario);
      await _scrollToChip(tester, '45m');

      // The estimate the Outcome carries is the chosen one, even though 45m
      // is not one of the clarify presets.
      expect(
        tester.widget<ClarifyEstimateChip>(_chip('45m')).selected,
        isTrue,
        reason: 'the stored estimate is the chosen chip',
      );

      // And no other chip is chosen: the row reads one estimate, not two.
      expect(
        tester
            .widgetList<ClarifyEstimateChip>(_chips())
            .where((chip) => chip.selected)
            .map((chip) => chip.label)
            .toList(),
        ['45m'],
        reason: 'the stored estimate is the only chosen chip',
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
    await tester.binding.setSurfaceSize(const Size(900, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final scenario = await _stage(
      tester,
      seed: (db) => _seedOutcome(db, timeEstimate: 45, timeboxed: true),
    );

    try {
      await _openReclarify(tester, scenario);
      await _scrollToChip(tester, '30m');

      // Pick another estimate on the card.
      await tester.tap(_chip('30m'));
      await drainRealAsync(tester);

      // The card says so: the estimate that was replaced is gone, the one
      // that was picked is the chosen chip, and it still wears the mark,
      // because the Action is still a limit.
      expect(
        _chip('45m'),
        findsNothing,
        reason: 'the estimate that was replaced is no longer on the card',
      );
      expect(
        tester.widget<ClarifyEstimateChip>(_chip('30m')).selected,
        isTrue,
        reason: 'the estimate that was picked is the chosen chip',
      );
      expect(
        find.descendant(of: _chip('30m'), matching: find.byType(TimeboxedGlyph)),
        findsOneWidget,
        reason: 'the chosen estimate still wears the mark',
      );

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
    await tester.binding.setSurfaceSize(const Size(900, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final scenario = await _stage(
      tester,
      seed: (db) => _seedOutcome(db, timeEstimate: 45, timeboxed: false),
    );

    try {
      await _openReclarify(tester, scenario);
      await _scrollToChip(tester, '45m');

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
