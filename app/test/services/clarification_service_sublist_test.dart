/// The clarification service's Sublist write (issue #1305).
///
/// A user who files an Outcome under a Sublist expects it to land there, in
/// the same transaction as the route that put it down. These tests pin the
/// service's database effects: a named choice links the Sublist, the default
/// list clears the link, and an omitted choice leaves it alone.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/tag_dao.dart' show sublistTagType;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/models/sublist_choice.dart';
import 'package:jeeves/services/clarification_service.dart';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

const _userId = 'test-user';

void main() {
  late GtdDatabase db;
  late ClarificationService service;

  setUp(() {
    db = _openInMemory();
    service = DaoClarificationService(db);
  });

  tearDown(() => db.close());

  Future<String> sublist(String id, String name) async {
    await db.tagDao.upsertTag(
      TagsCompanion(
        id: Value(id),
        name: Value(name),
        type: const Value(sublistTagType),
        userId: const Value(_userId),
      ),
    );
    return id;
  }

  Future<String?> sublistOf(String outcomeId) async {
    final links = await db.tagDao.sublistOfOutcomes({outcomeId});
    return links[outcomeId];
  }

  Future<void> insertOutcome(String id, {String intent = 'next'}) async {
    final now = DateTime.now();
    await db.into(db.todos).insert(
          TodosCompanion(
            id: Value(id),
            title: Value('Outcome $id'),
            intent: Value(intent),
            userId: const Value(_userId),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
  }

  Future<void> insertCapture(String id) async {
    final now = DateTime.now();
    await db.captureDao.insertCapture(
      CapturesCompanion(
        id: Value(id),
        title: Value('Capture $id'),
        captureSource: const Value('manual'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ),
    );
  }

  test('a Capture clarified into a named Sublist is linked to it', () async {
    await sublist('sub-books', 'Books to read');
    await insertCapture('c1');

    await service.clarifyCaptureToOutcome(
      'c1',
      to: RoutingKind.maybe,
      userId: _userId,
      title: 'Read a book',
      sublist: const SublistChoice.sublist('sub-books'),
      outcomeId: 'o1',
    );

    final outcome = await db.todoDao.getTodo('o1');
    expect(outcome!.intent, 'maybe');
    expect(await sublistOf('o1'), 'sub-books');
  });

  test('routing an Outcome into another Sublist replaces its link', () async {
    await sublist('sub-books', 'Books to read');
    await sublist('sub-trips', 'Trips to take');
    await insertOutcome('o1');
    await db.tagDao.setSublistOfOutcome('o1', _userId, 'sub-books');

    await service.clarifyToOutcome(
      'o1',
      to: RoutingKind.maybe,
      sublist: const SublistChoice.sublist('sub-trips'),
      userId: _userId,
    );

    expect(await sublistOf('o1'), 'sub-trips');
  });

  test('the default list clears the Sublist the Outcome was in', () async {
    await sublist('sub-books', 'Books to read');
    await insertOutcome('o1');
    await db.tagDao.setSublistOfOutcome('o1', _userId, 'sub-books');

    await service.clarifyToOutcome(
      'o1',
      to: RoutingKind.maybe,
      sublist: const SublistChoice.defaultList(),
      userId: _userId,
    );

    expect(await sublistOf('o1'), isNull);
  });

  test('routing into a Sublist that has gone still lands the Outcome',
      () async {
    await insertOutcome('o1');

    await service.clarifyToOutcome(
      'o1',
      to: RoutingKind.maybe,
      sublist: const SublistChoice.sublist('sub-gone'),
      userId: _userId,
    );

    final outcome = await db.todoDao.getTodo('o1');
    expect(outcome!.intent, 'maybe',
        reason: 'the route lands even though the Sublist is gone');
    expect(await sublistOf('o1'), isNull,
        reason: 'no link is written for a Sublist that is gone');
  });

  test('a Capture clarified into a Sublist that has gone still lands', () async {
    await insertCapture('c1');

    await service.clarifyCaptureToOutcome(
      'c1',
      to: RoutingKind.maybe,
      userId: _userId,
      title: 'Read a book',
      sublist: const SublistChoice.sublist('sub-gone'),
      outcomeId: 'o1',
    );

    final outcome = await db.todoDao.getTodo('o1');
    expect(outcome!.intent, 'maybe',
        reason: 'the route lands even though the Sublist is gone');
    expect(await sublistOf('o1'), isNull,
        reason: 'no link is written for a Sublist that is gone');
  });

  test('an omitted choice leaves the Outcome where it was filed', () async {
    await sublist('sub-books', 'Books to read');
    await insertOutcome('o1');
    await db.tagDao.setSublistOfOutcome('o1', _userId, 'sub-books');

    await service.clarifyToOutcome(
      'o1',
      to: RoutingKind.nextAction,
      userId: _userId,
    );

    expect(await sublistOf('o1'), 'sub-books');
  });

  test('routing into a Sublist that has gone clears the one it held',
      () async {
    await sublist('sub-books', 'Books to read');
    await insertOutcome('o1');
    await db.tagDao.setSublistOfOutcome('o1', _userId, 'sub-books');

    await service.clarifyToOutcome(
      'o1',
      to: RoutingKind.maybe,
      sublist: const SublistChoice.sublist('sub-gone'),
      userId: _userId,
    );

    expect(await sublistOf('o1'), isNull,
        reason: 'the Outcome is in the default list, not in the Sublist it '
            'was filed under before');
  });

  test('an Outcome carved out of a Capture is filed under the Sublist it names',
      () async {
    await sublist('sub-books', 'Books to read');
    await insertCapture('c1');

    final id = await service.carveOutcome(
      'c1',
      userId: _userId,
      title: 'Read a book',
      to: RoutingKind.maybe,
      sublist: const SublistChoice.sublist('sub-books'),
    );

    expect(await sublistOf(id), 'sub-books');
  });

  test('an Outcome carved into the default list holds no Sublist', () async {
    await insertCapture('c1');

    final id = await service.carveOutcome(
      'c1',
      userId: _userId,
      title: 'Read a book',
      to: RoutingKind.maybe,
      sublist: const SublistChoice.defaultList(),
    );

    expect(await sublistOf(id), isNull);
  });
}
