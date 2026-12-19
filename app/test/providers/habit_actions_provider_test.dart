import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/habit_dao.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/habit_commitment.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/habit_actions_provider.dart';
import 'package:jeeves/services/clarification_service.dart' show CaptureNotFoundError;

import '../test_helpers.dart';

void main() {
  setUpAll(configureSqliteForTests);

  test('saving one field leaves a field changed since an editor opened', () async {
    final db = GtdDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    final id = await db.habitDao.createHabit(
      userId: 'local',
      title: 'Read',
      today: habitDayKey(DateTime.now()),
      now: DateTime.now(),
      firstCommitment: defaultNewHabitCommitment,
    );
    final actions = container.read(habitActionsProvider);

    await actions.setTitle(id, 'Read daily');
    await actions.setNotes(id, 'Ten pages');
    // An editor opened before the title and notes were saved now saves only
    // the estimate and the energy level.
    await actions.setEstimate(id, 15);
    await actions.setEnergy(id, 'low');

    final habit = (await db.habitDao.habitById(id))!;
    expect(habit.title, 'Read daily');
    expect(habit.notes, 'Ten pages');
    expect(habit.timeEstimateMinutes, 15);
    expect(habit.energyLevel, 'low');
  });

  test('makes a Habit from a Capture and clarifies it', () async {
    final db = GtdDatabase(NativeDatabase.memory());
    final now = DateTime.utc(2026, 12, 17, 9, 30);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await db.captureDao.insertCapture(
      CapturesCompanion(
        id: const Value('c1'),
        title: const Value('Stretch'),
        captureSource: const Value('manual'),
        userId: const Value('local'),
        createdAt: Value(now),
        updatedAt: Value(now),
      ),
    );

    final habitId =
        await container.read(habitActionsProvider).makeFromCapture(
              captureId: 'c1',
              title: 'Stretch',
              notes: 'Ten minutes',
            );

    final habit = (await db.habitDao.habitById(habitId))!;
    expect(habit.title, 'Stretch');
    expect(habit.notes, 'Ten minutes');

    final capture = await db.captureDao.getCapture('c1');
    expect(capture, isNotNull);
    expect(capture!.clarifiedAt, isNotNull);
    expect(capture.clarifiedAt!.toUtc(), now);

    // The Habit's day is the day of the one clock reading.
    final commitments = await db.select(db.habitCommitments).get();
    expect(commitments.single.chosenOn, habitDayKey(now));
  });

  test('makes no Habit from a Capture that is gone', () async {
    final db = GtdDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });

    await expectLater(
      container.read(habitActionsProvider).makeFromCapture(
        captureId: 'missing',
        title: 'Stretch',
      ),
      throwsA(isA<CaptureNotFoundError>()),
    );
    expect(await db.select(db.habits).get(), isEmpty);
  });
}
