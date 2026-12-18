// bundle: alone — a dismissal the phone refused is remembered for the life of the process.
/// The Estimate note's provider: the condition read from the store, and the
/// device-local record of the user dismissing it (issue #1361).
///
/// The store is a real in-memory database; the clock is fixed, so the window
/// does not move under the test.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/estimate_note.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/estimate_note_provider.dart';

import '../helpers/fake_preferences_store.dart';
import '../test_helpers.dart';

const _userId = 'test-user';

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late DateTime now;
  late ProviderContainer container;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    now = DateTime.utc(2026, 12, 12, 9);
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
      ],
    );
    addTearDown(container.dispose);
  });
  tearDown(() async => db.close());

  /// A Done Outcome with an estimate and a stint against it.
  Future<void> seedCounted(
    String id, {
    required DateTime doneAt,
    int estimateMinutes = 30,
    int loggedMinutes = 45,
  }) async {
    await db.into(db.todos).insert(TodosCompanion(
          id: Value(id),
          title: Value('outcome $id'),
          userId: const Value(_userId),
          timeEstimate: Value(estimateMinutes),
          doneAt: Value(doneAt.toUtc().toIso8601String()),
          createdAt: Value(doneAt),
          updatedAt: Value(doneAt),
        ));
    final started = doneAt.toUtc();
    await db.into(db.timeLogs).insert(TimeLogsCompanion(
          id: Value('log-$id'),
          userId: const Value(_userId),
          taskId: Value(id),
          startedAt: Value(started.toIso8601String()),
          endedAt: Value(
            started.add(Duration(minutes: loggedMinutes)).toIso8601String(),
          ),
        ));
  }

  /// Three counted Outcomes in the last week, 30 minutes estimated and 39
  /// logged against each: a week that ran 30 % over its estimates.
  Future<void> seedRunningShortWeek() async {
    for (final id in ['a', 'b', 'c']) {
      await seedCounted(
        id,
        doneAt: now.subtract(Duration(days: 1)),
        estimateMinutes: 30,
        loggedMinutes: 39,
      );
    }
  }

  /// The reading, with the provider kept alive by an open listener.
  Future<EstimateNoteReading?> reading() async {
    container.listen(
      estimateNoteProvider,
      (_, _) {},
      fireImmediately: true,
    );
    return container.read(estimateNoteProvider.future);
  }

  test('a week that ran over its estimates reads as running short', () async {
    await seedRunningShortWeek();

    final note = await reading();

    expect(note, isNotNull);
    expect(note!.direction, EstimateNoteDirection.runningShort);
    expect(note.figure.outcomeCount, 3);
    expect(note.figure.estimateMinutesTotal, 90);
    expect(note.figure.loggedMinutesTotal, 117);
  });

  test('a week inside the bounds reads as no note', () async {
    for (final id in ['a', 'b', 'c']) {
      await seedCounted(
        id,
        doneAt: now.subtract(Duration(days: 1)),
        estimateMinutes: 30,
        loggedMinutes: 33,
      );
    }

    expect(await reading(), isNull);
  });

  test('a dismissal on today hides the note', () async {
    SharedPreferences.setMockInitialValues({
      estimateNoteDismissedOnKey: estimateNoteDayKey(now),
    });
    await seedRunningShortWeek();

    expect(await reading(), isNull);
  });

  test('a dismissal on yesterday does not hide the note', () async {
    SharedPreferences.setMockInitialValues({
      estimateNoteDismissedOnKey: estimateNoteDayKey(
        now.subtract(const Duration(days: 1)),
      ),
    });
    await seedRunningShortWeek();

    final note = await reading();

    expect(note, isNotNull);
    expect(note!.direction, EstimateNoteDirection.runningShort);
  });

  test('dismissing writes today\'s day key to the device', () async {
    expect(await dismissEstimateNoteToday(now), isTrue);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(estimateNoteDismissedOnKey), '2026-12-12');
  });

  test('a dismissal the phone refuses is not kept, and is written again '
      'when the phone agrees', () async {
    final store = RefusingPreferencesStore(
      refusedKeySuffix: estimateNoteDismissedOnKey,
    );
    SharedPreferencesStorePlatform.instance = store;
    await seedRunningShortWeek();

    // The phone refuses the write: the dismissal is not kept.
    expect(await dismissEstimateNoteToday(now), isFalse);
    expect(
      await store.getAll(),
      isNot(contains('flutter.$estimateNoteDismissedOnKey')),
    );

    // The note stays away for the rest of the day.
    expect(await reading(), isNull);

    // The phone takes the next write: the dismissal is written again, so a
    // cold start does not bring the note back.
    store.refusing = false;
    final again = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => now),
    ]);
    addTearDown(again.dispose);
    again.listen(estimateNoteProvider, (_, _) {}, fireImmediately: true);
    expect(await again.read(estimateNoteProvider.future), isNull);
    expect(
      await store.getAll(),
      contains('flutter.$estimateNoteDismissedOnKey'),
    );
  });

  test('a dismissal the phone throws is not kept, and is written again '
      'when the phone agrees', () async {
    final store = RefusingPreferencesStore(
      refusedKeySuffix: estimateNoteDismissedOnKey,
    )..throwing = true;
    SharedPreferencesStorePlatform.instance = store;
    await seedRunningShortWeek();

    // The phone's storage fails outright rather than saying no: the
    // dismissal is not kept, and nothing is raised.
    expect(await dismissEstimateNoteToday(now), isFalse);

    // The phone takes the next write: the dismissal is written again.
    store.throwing = false;
    store.refusing = false;
    final again = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => now),
    ]);
    addTearDown(again.dispose);
    again.listen(estimateNoteProvider, (_, _) {}, fireImmediately: true);
    expect(await again.read(estimateNoteProvider.future), isNull);
    expect(
      await store.getAll(),
      contains('flutter.$estimateNoteDismissedOnKey'),
    );
  });
}
