/// `TodoDao.watchOffUpNextPlanningCandidates` (#696): the Outcomes the plan
/// step's search offers below its Up Next matches.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/time_context.dart';
import '../test_helpers.dart';

const _userId = 'test-user';

/// The day every case is read on.
final _day = DateTime(2026, 12, 14);

Future<void> _insert(
  GtdDatabase db,
  String id, {
  String intent = 'next',
  bool withAction = false,
  bool personBlocked = false,
  String? doneAt,
  DateTime? followUpFrom,
}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Outcome $id'),
        intent: Value(intent),
        doneAt: Value(doneAt),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  if (withAction) {
    await seedCurrentAction(db,
        outcomeId: id, text: 'work on $id', userId: _userId);
    if (followUpFrom != null) {
      await db.actionDao.setTimeContext(
        'action-$id',
        TimeContext.create(fromDate: followUpFrom),
      );
    }
  }
  if (personBlocked) {
    await db.into(db.tags).insert(TagsCompanion(
          id: Value('ptag-$id'),
          name: Value('Trixy-$id'),
          type: const Value('person'),
          userId: const Value(_userId),
        ));
    await db.into(db.todoTags).insert(TodoTagsCompanion(
          id: Value('tt-$id'),
          todoId: Value(id),
          tagId: Value('ptag-$id'),
          userId: const Value(_userId),
        ));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  setUp(() => db = GtdDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<Set<String>> ids({DateTime? on}) async => (await db.todoDao
          .watchOffUpNextPlanningCandidates(followUpDay: on ?? _day)
          .first)
      .map((t) => t.id)
      .toSet();

  test('holds Someday and Waiting-For-only Outcomes, nothing else', () async {
    await _insert(db, 'next', withAction: true);
    await _insert(db, 'next-chase', withAction: true, personBlocked: true);
    await _insert(db, 'someday', intent: 'maybe');
    await _insert(db, 'waiting', personBlocked: true);
    await _insert(db, 'done', doneAt: DateTime.now().toIso8601String());
    await _insert(db, 'done-someday',
        intent: 'maybe', doneAt: DateTime.now().toIso8601String());
    await _insert(db, 'trash', intent: 'trash');
    // An Inbox Capture is not an Outcome, whatever its title says.
    await db.captureDao.insertCapture(CapturesCompanion(
      id: const Value('inbox-capture'),
      title: const Value('Inbox capture'),
      userId: const Value(_userId),
      createdAt: Value(DateTime.now()),
      updatedAt: Value(DateTime.now()),
    ));

    // 'next-chase' waits on a person and names no follow-up date, so it is
    // on Waiting For only — the pool the plan step's search offers.
    expect(await ids(), {'next-chase', 'someday', 'waiting'});
  });

  test('a wait leaves the pool once its Follow-up is due', () async {
    await _insert(db, 'wait', withAction: true, personBlocked: true,
        followUpFrom: DateTime(2026, 12, 14));

    expect(await ids(on: DateTime(2026, 12, 13)), {'wait'},
        reason: 'the day before, the wait is on Waiting For only');
    expect(await ids(on: DateTime(2026, 12, 14)), isEmpty,
        reason: 'on the day, the wait is on Next');
  });

  test('an Outcome leaves the set when its person tag is removed', () async {
    await _insert(db, 'waiting', personBlocked: true);
    expect(await ids(), {'waiting'});

    // Without the person tag an actionless Next Outcome is back on Next.
    await (db.delete(db.todoTags)..where((tt) => tt.todoId.equals('waiting')))
        .go();
    expect(await ids(), isEmpty);
  });
}
