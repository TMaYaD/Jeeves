/// Removing a Person (issue #1184): the record stays, the open waits end.
///
/// Deleting a Person took their name off every Outcome that had ever waited
/// on them. Removing one keeps the row, its colour and every link on a done or
/// trashed Outcome, ends the open waits, and hides them from the lists that
/// offer People. Typing the same name again brings the same Person back.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/tag_dao.dart' show todoTagIdFor;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';
import 'package:jeeves/sync/ids.dart' show captureTagIdFor;

import '../test_helpers.dart';

const _userId = 'test-user';
final _now = DateTime.utc(2026, 12, 9, 9);

void main() {
  setUpAll(configureSqliteForTests);

  late RecordingDomainOpCapture capture;
  late GtdDatabase db;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    capture = RecordingDomainOpCapture();
    db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
  });
  tearDown(() => db.close());

  Future<void> person(String id, String name, {String? color}) =>
      db.tagDao.upsertTag(TagsCompanion(
        id: Value(id),
        name: Value(name),
        type: const Value('person'),
        color: Value(color),
        userId: const Value(_userId),
      ));

  Future<void> outcome(
    String id, {
    String intent = 'next',
    DateTime? doneAt,
    DateTime? lastClarifiedAt,
  }) =>
      db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(id),
        intent: Value(intent),
        doneAt: Value(doneAt?.toUtc().toIso8601String()),
        lastClarifiedAt: Value(lastClarifiedAt),
        userId: const Value(_userId),
        createdAt: Value(_now),
        updatedAt: Value(_now),
      ));

  Future<void> link(String todoId, String tagId) => db.into(db.todoTags).insert(
        TodoTagsCompanion(
          id: Value(todoTagIdFor(todoId, tagId)),
          todoId: Value(todoId),
          tagId: Value(tagId),
          userId: const Value(_userId),
        ),
      );

  Future<void> hint(String captureId, String tagId) =>
      db.into(db.captureTags).insert(CaptureTagsCompanion(
        id: Value(captureTagIdFor(captureId, tagId)),
        captureId: Value(captureId),
        tagId: Value(tagId),
        userId: const Value(_userId),
      ));

  Future<void> captureRow(String id, {DateTime? clarifiedAt}) =>
      db.into(db.captures).insert(CapturesCompanion(
        id: Value(id),
        title: Value(id),
        captureSource: const Value('manual'),
        clarifiedAt: Value(clarifiedAt),
        userId: const Value(_userId),
        createdAt: Value(_now),
      ));

  Future<Set<String>> todoTagsOf(String todoId) async {
    final rows = await (db.select(db.todoTags)
          ..where((tt) => tt.todoId.equals(todoId)))
        .get();
    return {for (final row in rows) row.tagId};
  }

  Future<Set<String>> captureTagsOf(String captureId) async {
    final rows = await (db.select(db.captureTags)
          ..where((ct) => ct.captureId.equals(captureId)))
        .get();
    return {for (final row in rows) row.tagId};
  }

  Future<Tag> tagRow(String id) =>
      (db.select(db.tags)..where((t) => t.id.equals(id))).getSingle();

  group('the removal flag on a Tag', () {
    test('a rename and a recolour keep a removed Person removed', () async {
      await person('alice', 'Alice', color: '#ff8800');
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('alice'),
        removedAt: Value(_now),
      ));
      expect((await tagRow('alice')).removedAt, isNotNull);

      await db.tagDao.rename('alice', 'Alicia');
      expect((await tagRow('alice')).removedAt, isNotNull,
          reason: 'a rename must not bring a removed Person back');

      await db.tagDao.updateColor('alice', '#00ff00');
      final row = await tagRow('alice');
      expect(row.removedAt, isNotNull);
      expect(row.name, 'Alicia');
      expect(row.color, '#00ff00');
    });
  });



}
