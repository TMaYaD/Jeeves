/// Making a Habit from an Inbox capture (#999), on a real in-memory database.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/habit_dao.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/habit_commitment.dart';
import 'package:jeeves/services/clarification_service.dart';
import 'package:jeeves/services/habit_from_capture.dart';

import '../test_helpers.dart';

const _userId = 'local';

Future<void> _insertCapture(
  GtdDatabase db,
  String id,
  String title, {
  String? notes,
  DateTime? clarifiedAt,
}) {
  final now = DateTime.now();
  return db.captureDao.insertCapture(
    CapturesCompanion(
      id: Value(id),
      title: Value(title),
      notes: Value(notes),
      captureSource: const Value('manual'),
      userId: const Value(_userId),
      createdAt: Value(now),
      updatedAt: Value(now),
      clarifiedAt: Value(clarifiedAt),
    ),
  );
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  final today = habitDayKey(DateTime.now());

  setUp(() => db = GtdDatabase(NativeDatabase.memory()));
  tearDown(() async => db.close());

  Future<String> make(
    String captureId, {
    String title = 'Stretch',
    String? notes,
    HabitCommitmentDraft commitment = defaultNewHabitCommitment,
    HabitAnchorKind anchorKind = HabitAnchorKind.none,
    String? anchorPartOfDay,
    String? anchorClockTime,
    String? anchorHabitId,
  }) => makeHabitFromCapture(
    db,
    captureId: captureId,
    title: title,
    notes: notes,
    userId: _userId,
    today: today,
    commitment: commitment,
    anchorKind: anchorKind,
    anchorPartOfDay: anchorPartOfDay,
    anchorClockTime: anchorClockTime,
    anchorHabitId: anchorHabitId,
  );

  test('creates a Habit with the passed title and notes and the default '
      'commitment', () async {
    await _insertCapture(db, 'c1', 'Stretch');

    final habitId = await make('c1', title: '  Stretch daily ', notes: 'Hips');

    final habit = (await db.habitDao.habitById(habitId))!;
    expect(habit.title, 'Stretch daily');
    expect(habit.notes, 'Hips');
    final commitments = await db.select(db.habitCommitments).get();
    expect(commitments, hasLength(1));
    expect(
      commitments.single.repeatKind,
      defaultNewHabitCommitment.repeatKind.storedValue,
    );
  });

  test('blank notes are not carried', () async {
    await _insertCapture(db, 'c1', 'Stretch');
    final habitId = await make('c1', notes: '   ');
    expect((await db.habitDao.habitById(habitId))!.notes, isNull);
  });

  test(
    'carries the Area and the Labels, and not the Project or Person',
    () async {
      await _insertCapture(db, 'c1', 'Stretch');
      final area = await db.tagDao.findOrCreateTag('Health', 'area', _userId);
      final ctx = await db.tagDao.findOrCreateTag('home', 'context', _userId);
      final label = await db.tagDao.findOrCreateTag('daily', 'label', _userId);
      final project = await db.tagDao.findOrCreateTag(
        'Fit',
        'project',
        _userId,
      );
      final person = await db.tagDao.findOrCreateTag('Bob', 'person', _userId);
      for (final t in [area, ctx, label, project, person]) {
        await db.captureDao.assignTagHint('c1', t, _userId);
      }

      final habitId = await make('c1');

      final tags = await db.habitDao.tagsFor(habitId);
      expect(tags.map((t) => t.id).toSet(), {area, ctx, label});
      // The hints stay on the Capture as its record.
      expect(await db.captureDao.tagHintsForCapture('c1'), hasLength(5));
    },
  );

  test('two Area hints give the Habit the first by name', () async {
    await _insertCapture(db, 'c1', 'Stretch');
    final b = await db.tagDao.findOrCreateTag('Body', 'area', _userId);
    final a = await db.tagDao.findOrCreateTag('Absolutely', 'area', _userId);
    await db.captureDao.assignTagHint('c1', b, _userId);
    await db.captureDao.assignTagHint('c1', a, _userId);

    final habitId = await make('c1');

    expect((await db.habitDao.tagsFor(habitId)).map((t) => t.id), [a]);
  });

  test(
    'stamps the Capture clarified, leaves the Inbox, makes no Outcome',
    () async {
      await _insertCapture(db, 'c1', 'Stretch');

      await make('c1');

      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);
      expect(await db.captureDao.watchInbox().first, isEmpty);
      expect(await db.select(db.todos).get(), isEmpty);
    },
  );

  test('an already clarified Capture and a missing one throw and write '
      'nothing', () async {
    await _insertCapture(db, 'done', 'Old', clarifiedAt: DateTime.now());

    await expectLater(make('done'), throwsA(isA<CaptureNotFoundError>()));
    await expectLater(make('nope'), throwsA(isA<CaptureNotFoundError>()));
    expect(await db.select(db.habits).get(), isEmpty);
  });

  test('a blank title is refused and writes nothing', () async {
    await _insertCapture(db, 'c1', 'Stretch');

    await expectLater(make('c1', title: '   '), throwsA(isA<ArgumentError>()));

    expect(await db.select(db.habits).get(), isEmpty);
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
  });

  test('a chosen repeat rule is stored as the single commitment', () async {
    await _insertCapture(db, 'c1', 'Stretch');

    final habitId = await make(
      'c1',
      commitment: const HabitCommitmentDraft(
        repeatKind: HabitRepeatKind.chosenWeekdays,
        chosenWeekdays: [1, 3, 5],
      ),
    );

    final commitments = await db.select(db.habitCommitments).get();
    expect(commitments, hasLength(1));
    expect(commitments.single.habitId, habitId);
    expect(
      commitments.single.repeatKind,
      HabitRepeatKind.chosenWeekdays.storedValue,
    );
    expect(commitments.single.chosenWeekdays, '[1,3,5]');
  });

  test('a measurable target is stored', () async {
    await _insertCapture(db, 'c1', 'Stretch');

    final habitId = await make(
      'c1',
      commitment: const HabitCommitmentDraft(
        repeatKind: HabitRepeatKind.everyDay,
        unitLabel: 'pages',
        dailyTargetAmount: 20,
      ),
    );

    final commitment = (await db.select(db.habitCommitments).get()).single;
    expect(commitment.habitId, habitId);
    expect(commitment.unitLabel, 'pages');
    expect(commitment.dailyTargetAmount, 20);
  });

  test('a part-of-day anchor is stored on the Habit', () async {
    await _insertCapture(db, 'c1', 'Stretch');

    final habitId = await make(
      'c1',
      anchorKind: HabitAnchorKind.partOfDay,
      anchorPartOfDay: 'morning',
    );

    final habit = (await db.habitDao.habitById(habitId))!;
    expect(habit.anchorKind, HabitAnchorKind.partOfDay.storedValue);
    expect(habit.anchorPartOfDay, 'morning');
    expect(habit.anchorHabitId, isNull);
  });

  test('an after-Habit anchor pointing at an existing Habit is stored',
      () async {
    await _insertCapture(db, 'c1', 'Stretch');
    final other = await db.habitDao.createHabit(
      userId: _userId,
      title: 'Coffee',
      today: today,
      now: DateTime.now(),
      firstCommitment: defaultNewHabitCommitment,
    );

    final habitId = await make(
      'c1',
      anchorKind: HabitAnchorKind.afterHabit,
      anchorHabitId: other,
    );

    final habit = (await db.habitDao.habitById(habitId))!;
    expect(habit.anchorKind, HabitAnchorKind.afterHabit.storedValue);
    expect(habit.anchorHabitId, other);
  });

  test('an anchor on a Habit that does not exist throws and writes nothing',
      () async {
    await _insertCapture(db, 'c1', 'Stretch');

    await expectLater(
      make(
        'c1',
        anchorKind: HabitAnchorKind.afterHabit,
        anchorHabitId: 'nope',
      ),
      throwsA(isA<ArgumentError>()),
    );

    expect(await db.select(db.habits).get(), isEmpty);
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
  });

  test('a failure after the Habit, commitment and tag writes rolls them all '
      'back', () async {
    await _insertCapture(db, 'c1', 'Stretch', notes: 'daily');
    final ctx = await db.tagDao.findOrCreateTag('home', 'context', _userId);
    await db.captureDao.assignTagHint('c1', ctx, _userId);
    final pendingBefore = (await db.select(db.pendingChanges).get()).length;
    // The stamp is the last write; make the database refuse it.
    await db.customStatement(
      'CREATE TRIGGER refuse_stamp BEFORE UPDATE ON captures '
      "WHEN NEW.clarified_at IS NOT NULL "
      "BEGIN SELECT RAISE(ABORT, 'refused'); END",
    );

    await expectLater(make('c1', notes: 'daily'), throwsA(anything));

    expect(await db.select(db.habits).get(), isEmpty);
    expect(await db.select(db.habitCommitments).get(), isEmpty);
    expect(await db.select(db.habitTags).get(), isEmpty);
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
    expect((await db.select(db.pendingChanges).get()).length, pendingBefore);
  });
}
