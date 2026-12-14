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

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/estimate_note.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/estimate_note_provider.dart';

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
    await dismissEstimateNoteToday(now);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(estimateNoteDismissedOnKey), '2026-12-12');
  });
}
