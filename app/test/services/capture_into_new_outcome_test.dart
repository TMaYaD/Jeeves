/// Tests for [ClarificationService.captureIntoNewOutcome] — a title the user
/// typed becomes an Outcome, through a Capture (issue #1350).
///
/// The Capture is the record of what was written, and the Outcome it clarifies
/// into carries that provenance like any other clarified Capture.
library;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/services/clarification_service.dart';

import '../test_helpers.dart';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

const _userId = 'local';

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ClarificationService service;

  setUp(() {
    db = _openInMemory();
    service = DaoClarificationService(db);
  });
  tearDown(() => db.close());

  Future<void> typeTitle({
    String captureId = 'c1',
    String outcomeId = 'o1',
    String title = 'Fix the bike',
  }) =>
      service.captureIntoNewOutcome(
        captureId: captureId,
        outcomeId: outcomeId,
        title: title,
        userId: _userId,
      );

  test('the typed title becomes an Outcome on Next, with the title as its '
      'Action', () async {
    await typeTitle();

    final outcome = await db.todoDao.getTodo('o1');
    expect(outcome, isNotNull);
    expect(outcome!.title, 'Fix the bike');
    expect(outcome.intent, 'next');
    expect((await db.actionDao.getCurrentAction('o1'))?.actionText,
        'Fix the bike',
        reason: 'the Action the work rode on is the thing they did');
  });

  test('the Capture is the record of it, and the Outcome carries its '
      'provenance', () async {
    await typeTitle();

    final capture = await db.captureDao.getCapture('c1');
    expect(capture, isNotNull);
    expect(capture!.title, 'Fix the bike');
    expect(capture.captureSource, 'manual');
    expect(capture.clarifiedAt, isNotNull,
        reason: 'the Capture leaves the Inbox');
    expect(await db.captureDao.watchInbox().first, isEmpty);
    expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
  });

  test('a second attempt writes nothing new', () async {
    await typeTitle();
    await typeTitle();

    expect(await db.select(db.todos).get(), hasLength(1));
    expect(await db.select(db.captures).get(), hasLength(1));
    expect(await db.select(db.actions).get(), hasLength(1),
        reason: 'one piece of work, one Action');
  });

  test('two titles are two Outcomes', () async {
    await typeTitle(captureId: 'c1', outcomeId: 'o1', title: 'Fix the bike');
    await typeTitle(captureId: 'c2', outcomeId: 'o2', title: 'Fix the shed');

    final outcomes = await db.select(db.todos).get();
    expect(outcomes.map((o) => o.id).toSet(), {'o1', 'o2'});
    expect(await db.captureDao.outcomeIdsForCapture('c2'), ['o2']);
  });
}
