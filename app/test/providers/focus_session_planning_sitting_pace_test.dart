/// Tests for the Daily Planning record of what a performance cost the user.
///
/// A completed performance records how long it spent on Captures and on
/// Outcomes, and how many of each it handled. Only time the screen was on
/// screen counts, and an abandoned performance records nothing.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/ceremony_sitting_pace.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';

import '../test_helpers.dart';

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;
  late DateTime now;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    now = DateTime.utc(2026, 6, 29, 9);
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
      ],
    );
    await container.read(syncedPreferencesProvider.future);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> insertCapture(String id) async {
    await db.captureDao.insertCapture(CapturesCompanion(
      id: Value(id),
      title: Value('Capture $id'),
      userId: const Value('local'),
      createdAt: Value(now),
      updatedAt: Value(now),
    ));
  }

  Future<void> insertOutcome(String id) async {
    await db.into(db.todos).insert(TodosCompanion(
      id: Value(id),
      title: Value('Outcome $id'),
      userId: const Value('local'),
      intent: const Value('next'),
      createdAt: Value(now),
      updatedAt: Value(now),
    ));
  }

  /// The performance's recorded pace, or null when nothing was recorded.
  CeremonySittingPace? recordedPace() {
    final prefs = container.read(syncedPreferencesProvider).asData!.value;
    for (final entry in prefs.entries) {
      if (!entry.key.startsWith(ceremonySittingPaceKeyPrefix)) continue;
      return CeremonySittingPace.fromStored(
        entry.key.substring(ceremonySittingPaceKeyPrefix.length),
        entry.value,
      );
    }
    return null;
  }

  /// Waits for the sitting's record to be written.
  ///
  /// The write is real, asynchronous work, so it is polled for rather than
  /// waited out with a fixed sleep. The bound keeps a missing record a
  /// failure instead of a hang.
  Future<void> settle() async {
    await container.read(syncedPreferencesProvider.future);
    for (var attempt = 0; attempt < 100 && recordedPace() == null; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('a completed performance records its time by item kind', () async {
    for (var index = 0; index < 2; index++) {
      await insertCapture('c$index');
    }
    for (var index = 0; index < 5; index++) {
      await insertOutcome('o$index');
    }
    final notifier = container.read(focusSessionPlanningProvider.notifier);
    notifier.onPlanningScreenMounted();
    await notifier.loadInboxSnapshot();

    // Step 1: the inbox — two Captures, 90 seconds each.
    notifier.goToStep(1);
    for (var index = 0; index < 2; index++) {
      now = now.add(const Duration(seconds: 90));
      notifier.nextInboxItem();
    }

    // Step 2: the review — five Outcomes, 10 seconds each.
    await notifier.advanceStep();
    for (var index = 0; index < 5; index++) {
      now = now.add(const Duration(seconds: 10));
      notifier.skipReviewItem();
    }

    await notifier.startDay();
    await settle();

    final pace = recordedPace();
    expect(pace, isNotNull);
    expect(pace!.captureCount, 2);
    expect(pace.captureForegroundMs, 2 * 90 * 1000);
    expect(pace.outcomeCount, 5);
    expect(pace.outcomeForegroundMs, 5 * 10 * 1000);
    expect(pace.ceremony, CeremonyKind.dailyPlanning);
  });

  test('time with the app hidden does not count', () async {
    await insertCapture('c0');
    final notifier = container.read(focusSessionPlanningProvider.notifier);
    notifier.onPlanningScreenMounted();
    await notifier.loadInboxSnapshot();

    notifier.goToStep(1);
    notifier.onAppHidden();
    now = now.add(const Duration(minutes: 10));
    notifier.onAppShown();
    now = now.add(const Duration(seconds: 30));
    notifier.nextInboxItem();

    await notifier.startDay();
    await settle();

    final pace = recordedPace();
    expect(pace!.captureForegroundMs, 30 * 1000);
  });

  test('walking the Outcomes again after going back counts both walks',
      () async {
    for (var index = 0; index < 5; index++) {
      await insertOutcome('o$index');
    }
    final notifier = container.read(focusSessionPlanningProvider.notifier);
    notifier.onPlanningScreenMounted();
    await notifier.loadInboxSnapshot();

    notifier.goToStep(1);
    await notifier.advanceStep();
    for (var index = 0; index < 5; index++) {
      now = now.add(const Duration(seconds: 10));
      notifier.skipReviewItem();
    }

    // Back to the inbox and forward again: the review snapshot is loaded
    // again, so the walk of the Outcomes starts over.
    notifier.goToStep(1);
    await notifier.advanceStep();
    for (var index = 0; index < 5; index++) {
      now = now.add(const Duration(seconds: 10));
      notifier.skipReviewItem();
    }

    await notifier.startDay();
    await settle();

    // The record counts every Outcome the user walked and the time they
    // spent on them, so the cost per Outcome is the user's own pace: ten
    // seconds each, not twenty.
    final pace = recordedPace();
    expect(pace!.outcomeCount, 10);
    expect(pace.outcomeForegroundMs, 100 * 1000);
  });

  test('a performance abandoned before Start Day records nothing', () async {
    await insertCapture('c0');
    final notifier = container.read(focusSessionPlanningProvider.notifier);
    notifier.onPlanningScreenMounted();
    await notifier.loadInboxSnapshot();

    notifier.goToStep(1);
    now = now.add(const Duration(minutes: 5));
    await notifier.reEnterPlanning();
    await settle();

    expect(recordedPace(), isNull);
  });

  test('a draft continued after the screen comes back records both visits',
      () async {
    await insertCapture('c0');
    final notifier = container.read(focusSessionPlanningProvider.notifier);
    notifier.onPlanningScreenMounted();
    await notifier.loadInboxSnapshot();

    notifier.goToStep(1);
    now = now.add(const Duration(seconds: 40));

    // The screen goes away and comes back: the clock stops and starts.
    notifier.onPlanningScreenUnmounted();
    now = now.add(const Duration(minutes: 10));
    notifier.onPlanningScreenMounted();
    now = now.add(const Duration(seconds: 20));

    await notifier.startDay();
    await settle();

    expect(recordedPace()!.captureForegroundMs, 60 * 1000);
  });
}
