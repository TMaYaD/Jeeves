/// A Capture's project hint names a Folder that exists (issue #1418).
///
/// A Folder can be deleted while the picker is open — a sync from another
/// Device does it. The hint then writes nothing, and the Capture keeps the
/// Folder it had, so the card has something truthful to show.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/organising_outcome.dart';

import '../test_helpers.dart';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

const _userId = 'test-user';

Future<void> _insertCapture(GtdDatabase db, String id) async {
  final now = DateTime.now();
  await db.captureDao.insertCapture(CapturesCompanion(
    id: Value(id),
    title: const Value('Buy milk'),
    userId: const Value(_userId),
    createdAt: Value(now),
    updatedAt: Value(now),
  ));
}

Future<String> _insertFolder(GtdDatabase db, String name) =>
    db.tagDao.findOrCreateTag(name, 'project', _userId);

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() => db = _openInMemory());
  tearDown(() => db.close());

  test('a project hint is the one Folder the Capture names', () async {
    await _insertCapture(db, 'c1');
    final alpha = await _insertFolder(db, 'Alpha');

    expect(
      await db.captureDao.assignProjectHint('c1', alpha, _userId),
      OrganisingOutcome.organised,
    );
    expect(await db.captureDao.tagHintIdsForCapture('c1'), {alpha});
  });

  test('a new Folder replaces the one the Capture had', () async {
    await _insertCapture(db, 'c1');
    final alpha = await _insertFolder(db, 'Alpha');
    final beta = await _insertFolder(db, 'Beta');
    await db.captureDao.assignProjectHint('c1', alpha, _userId);

    await db.captureDao.assignProjectHint('c1', beta, _userId);

    expect(await db.captureDao.tagHintIdsForCapture('c1'), {beta});
  });

  test('a Folder that has gone writes nothing and keeps the old hint',
      () async {
    await _insertCapture(db, 'c1');
    final alpha = await _insertFolder(db, 'Alpha');
    await db.captureDao.assignProjectHint('c1', alpha, _userId);

    expect(
      await db.captureDao.assignProjectHint('c1', 'gone-folder', _userId),
      OrganisingOutcome.destinationGone,
      reason: 'the write says the Folder has gone',
    );
    expect(
      await db.captureDao.tagHintIdsForCapture('c1'),
      {alpha},
      reason: 'the Capture keeps the Folder it had',
    );
  });

  test('a Folder that has gone leaves a Capture with no hint with none',
      () async {
    await _insertCapture(db, 'c1');

    expect(
      await db.captureDao.assignProjectHint('c1', 'gone-folder', _userId),
      OrganisingOutcome.destinationGone,
    );
    expect(await db.captureDao.tagHintIdsForCapture('c1'), isEmpty);
  });

  test('a Capture that has gone says so and writes no hint', () async {
    await _insertCapture(db, 'c1');
    final alpha = await _insertFolder(db, 'Alpha');
    await (db.delete(db.captures)..where((c) => c.id.equals('c1'))).go();

    expect(
      await db.captureDao.assignProjectHint('c1', alpha, _userId),
      OrganisingOutcome.subjectGone,
      reason: 'a Capture that is gone is not a missing Folder',
    );
    expect(await db.captureDao.tagHintIdsForCapture('c1'), isEmpty);
  });
}
