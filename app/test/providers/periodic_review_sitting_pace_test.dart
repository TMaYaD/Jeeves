/// Tests for the Weekly Review's record of what a sitting cost the user.
///
/// A completed sitting records how long it spent on Captures and on
/// Outcomes, and how many of each it handled. Only time the review was on
/// screen counts, and an abandoned sitting records nothing.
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
import 'package:jeeves/providers/periodic_review_provider.dart';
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

  /// The sitting's recorded pace, or null when nothing was recorded.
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

  /// Walks the wizard to the summary, whichever steps it holds.
  Future<void> reachSummary(PeriodicReviewNotifier notifier) async {
    for (var guard = 0; guard < 10; guard++) {
      if (container.read(periodicReviewProvider).currentStep ==
          PeriodicReviewNotifier.kStepSummary) {
        return;
      }
      await notifier.advanceStep();
    }
  }

  test('a completed sitting records its time by item kind', () async {
    for (var index = 0; index < 3; index++) {
      await insertCapture('c$index');
    }
    for (var index = 0; index < 6; index++) {
      await insertOutcome('o$index');
    }
    final notifier = container.read(periodicReviewProvider.notifier);
    notifier.onReviewScreenMounted();
    await notifier.loadAllSnapshots();
    await notifier.startSession();

    // Three Captures, a minute each.
    for (var index = 0; index < 3; index++) {
      now = now.add(const Duration(minutes: 1));
      notifier.advanceInbox();
    }
    await notifier.advanceStep();

    // Six Outcomes, five seconds each.
    for (var index = 0; index < 6; index++) {
      now = now.add(const Duration(seconds: 5));
      notifier.advanceNext();
    }
    await reachSummary(notifier);
    await settle();

    final pace = recordedPace();
    expect(pace, isNotNull);
    expect(pace!.captureCount, 3);
    expect(pace.captureForegroundMs, 3 * 60 * 1000);
    expect(pace.outcomeCount, 6);
    expect(pace.outcomeForegroundMs, 6 * 5000);
    expect(pace.ceremony, CeremonyKind.weeklyReview);
  });

  test('time with the app hidden does not count', () async {
    await insertOutcome('o0');
    final notifier = container.read(periodicReviewProvider.notifier);
    notifier.onReviewScreenMounted();
    await notifier.loadAllSnapshots();
    await notifier.startSession();

    // Walk to the step that shows Outcomes, so the hidden time would land
    // in the Outcome bucket if it were counted at all.
    while (container.read(periodicReviewProvider).currentStep <
        PeriodicReviewNotifier.kStepNext) {
      await notifier.advanceStep();
    }

    now = now.add(const Duration(seconds: 30));
    notifier.onAppHidden();
    now = now.add(const Duration(minutes: 10));
    notifier.onAppShown();
    now = now.add(const Duration(seconds: 30));

    await reachSummary(notifier);
    await settle();

    final pace = recordedPace();
    // Only the two half-minute stretches on screen count; the ten minutes
    // with the app hidden do not.
    expect(pace!.outcomeForegroundMs, 60 * 1000);
    expect(pace.outcomeCount, 1);
  });

  test('a sitting abandoned before the summary records nothing', () async {
    await insertOutcome('o0');
    final notifier = container.read(periodicReviewProvider.notifier);
    notifier.onReviewScreenMounted();
    await notifier.loadAllSnapshots();
    await notifier.startSession();

    now = now.add(const Duration(minutes: 5));
    await notifier.finishSession();
    await settle();

    expect(recordedPace(), isNull);
  });

  test('Captures the Skip sets aside are not handled', () async {
    for (var index = 0; index < 5; index++) {
      await insertCapture('c$index');
    }
    final notifier = container.read(periodicReviewProvider.notifier);
    notifier.onReviewScreenMounted();
    await notifier.loadAllSnapshots();
    await notifier.startSession();

    now = now.add(const Duration(minutes: 1));
    notifier.advanceInbox();
    now = now.add(const Duration(minutes: 1));
    notifier.advanceInbox();
    notifier.skipInbox();
    await reachSummary(notifier);
    await settle();

    expect(recordedPace()!.captureCount, 2);
  });

  test('Captures walked before going Back and skipping are still handled',
      () async {
    for (var index = 0; index < 5; index++) {
      await insertCapture('c$index');
    }
    final notifier = container.read(periodicReviewProvider.notifier);
    notifier.onReviewScreenMounted();
    await notifier.loadAllSnapshots();
    await notifier.startSession();

    for (var index = 0; index < 5; index++) {
      now = now.add(const Duration(minutes: 1));
      notifier.advanceInbox();
    }

    // The user goes Back from the end of the walk and then skips the rest.
    // The five Captures they walked were handled, whatever the cursor says
    // afterwards.
    notifier.previousInbox();
    notifier.skipInbox();
    await reachSummary(notifier);
    await settle();

    expect(recordedPace()!.captureCount, 5);
  });

  test('Skipping twice keeps the count at the Captures walked', () async {
    for (var index = 0; index < 5; index++) {
      await insertCapture('c$index');
    }
    final notifier = container.read(periodicReviewProvider.notifier);
    notifier.onReviewScreenMounted();
    await notifier.loadAllSnapshots();
    await notifier.startSession();

    now = now.add(const Duration(minutes: 1));
    notifier.advanceInbox();
    now = now.add(const Duration(minutes: 1));
    notifier.advanceInbox();
    // The first Skip sets the remaining three Captures aside.
    notifier.skipInbox();
    // A second Skip sets nothing aside: the Captures the first Skip set
    // aside were not walked, so they are not handled.
    notifier.skipInbox();
    await reachSummary(notifier);
    await settle();

    expect(recordedPace()!.captureCount, 2);
  });

  test('walking past the end of the inbox does not count a Capture',
      () async {
    for (var index = 0; index < 5; index++) {
      await insertCapture('c$index');
    }
    final notifier = container.read(periodicReviewProvider.notifier);
    notifier.onReviewScreenMounted();
    await notifier.loadAllSnapshots();
    await notifier.startSession();

    for (var index = 0; index < 5; index++) {
      now = now.add(const Duration(minutes: 1));
      notifier.advanceInbox();
    }
    // The walk is over; one more call must not record a sixth Capture.
    notifier.advanceInbox();
    await reachSummary(notifier);
    await settle();

    expect(recordedPace()!.captureCount, 5);
  });
}
