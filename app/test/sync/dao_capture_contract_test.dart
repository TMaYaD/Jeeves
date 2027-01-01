/// The capture contract every DAO write path owes the op log.
///
/// This is the contract #553's flip relies on: at the flip the seam stops being
/// a no-op, and any write path that never described its effect becomes a write
/// that silently does not sync. So the assertion here is per write path, driven
/// through the **real DAOs** on a real store, against a recording seam — no
/// mocks, and no way for a path to pass by not being exercised.
///
/// It also pins where the log is deliberately *wider* than the local write:
/// `deleteOutcome`'s enumerated cascade set (§ 2.4).
@TestOn('!browser')
library;

import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/capture_dao.dart'
    show captureOutcomeIdFor, captureTagIdFor;
import 'package:jeeves/database/daos/focus_session_dao.dart'
    show focusSessionDispositionIdFor;
import 'package:jeeves/database/daos/tag_dao.dart' show todoTagIdFor;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/intent.dart';
import 'package:jeeves/models/organising_outcome.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/models/place_area.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/models/time_choice.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/models/time_window_hours.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';
import 'package:jeeves/sync/ids.dart'
    show
        focusSessionTaskIdFor,
        preferenceEntityId,
        startsAfterIdFor,
        userPreferencesWorkspaceId;

import '../test_helpers.dart';

const _userId = 'test-user';
final _ts = DateTime.utc(2026, 7, 28, 9);

void main() {
  setUpAll(configureSqliteForTests);

  late RecordingDomainOpCapture capture;
  late GtdDatabase db;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    capture = RecordingDomainOpCapture();
    db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
  });
  tearDown(() async => db.close());

  Future<String> seedOutcome({String id = 'outcome-1', String title = 'Ship it'}) async {
    await db.todoDao.insertOutcome(
      id: id,
      title: title,
      userId: _userId,
      now: _ts,
    );
    capture.clear();
    return id;
  }

  /// A Starts after link, written whole: the row and the op that says so.
  Future<String> seedLink(String laterId, String earlierId) async {
    final id = startsAfterIdFor(laterId, earlierId);
    final linkedAt = encodeInstant(_ts)!;
    await db.capturing(() async {
      await db
          .into(db.outcomeStartsAfter)
          .insert(
            OutcomeStartsAfterCompanion(
              id: Value(id),
              outcomeId: Value(laterId),
              startsAfterOutcomeId: Value(earlierId),
              linkedAt: Value(linkedAt),
              userId: const Value(_userId),
            ),
          );
      db.opCapture.write(
        collection: outcomeStartsAfterCollection,
        entityId: id,
        fields: {
          'outcome_id': laterId,
          'starts_after_outcome_id': earlierId,
          'linked_at': linkedAt,
          'user_id': _userId,
        },
      );
    });
    capture.clear();
    return id;
  }

  Future<void> seedCapture() async {
    await db.captureDao.insertCapture(CapturesCompanion(
      id: const Value('c1'),
      title: const Value('a thought'),
      userId: const Value(_userId),
      createdAt: Value(_ts),
    ));
  }

  CapturedOp only(String collection) {
    final ops = capture.forCollection(collection);
    expect(ops, hasLength(1), reason: 'expected exactly one $collection op');
    return ops.single;
  }

  group('todo_dao', () {
    test('insertOutcome asserts the whole row', () async {
      await db.todoDao
          .insertOutcome(id: 'o1', title: 'Ship it', userId: _userId, now: _ts);
      final op = only(todosCollection);
      expect(op.entityId, 'o1');
      expect(op.tombstone, isFalse);
      expect(op.fields['title'], 'Ship it');
      expect(op.fields['user_id'], _userId);
      expect(op.fields['created_at'], '2026-07-28T09:00:00.000Z');
      expect(op.fields['intent'], 'next');
      expect(op.fields.containsKey('clarified'), isFalse);
      // Exactly the synced columns — no more, no less — so a peer can build the
      // row and nothing off-contract slips onto the wire.
      final expected = collectionCodecs[todosCollection]!.columns.keys.toSet();
      expect(op.fields.keys.toSet(), expected);
    });

    test('updateFields captures only the columns the edit touched', () async {
      final id = await seedOutcome();
      await db.todoDao.updateFields(id, notes: 'context');
      final op = only(todosCollection);
      expect(op.fields.keys, containsAll(['notes', 'updated_at', 'last_clarified_at']));
      expect(op.fields.containsKey('title'), isFalse);
    });

    test('setting a Priority captures its rank', () async {
      final id = await seedOutcome();
      await db.todoDao.updateFields(id, priority: OutcomePriority.high);
      final op = only(todosCollection);
      expect(op.fields['priority'], 1);
    });

    test('clearing a Priority captures an explicit null', () async {
      // The key has to be *present* with a null value: omitting it would leave
      // the other Device holding the level the user just took away.
      final id = await seedOutcome();
      await db.todoDao.updateFields(id, priority: OutcomePriority.low);
      capture.clear();
      await db.todoDao.updateFields(id, clearPriority: true);
      final op = only(todosCollection);
      expect(op.fields.containsKey('priority'), isTrue);
      expect(op.fields['priority'], isNull);
    });

    test('a Priority write touches no Action', () async {
      // Priority is Outcome-grain: it says how much the Outcome matters, not
      // how much effort the next step takes, so it is never mirrored onto the
      // current Action.
      final id = await seedOutcome();
      await db.todoDao.setCurrentActionText(id, 'Draft the memo', now: _ts);
      capture.clear();

      await db.todoDao.updateFields(id, priority: OutcomePriority.high);

      expect(only(todosCollection).fields['priority'], 1);
      expect(capture.forCollection(actionsCollection), isEmpty);
    });

    test('setIntent(trash) is a field write on a live entity, not a delete', () async {
      final id = await seedOutcome();
      await db.todoDao.setIntent(id, Intent.trash, now: _ts);
      final op = only(todosCollection);
      expect(op.tombstone, isFalse);
      expect(op.fields['intent'], 'trash');
    });

    test('markDone writes no clarified field', () async {
      final id = await seedOutcome();
      capture.clear();
      await db.todoDao.markDone(id);
      for (final op in capture.forCollection(todosCollection)) {
        expect(op.fields.containsKey('clarified'), isFalse);
      }
    });

    for (final kind in RoutingKind.values) {
      test('applyRouting(${kind.name}) writes no clarified field', () async {
        final id = await seedOutcome();
        capture.clear();
        await db.todoDao.applyRouting(id, to: kind, now: _ts);
        final ops = capture.forCollection(todosCollection);
        expect(ops, isNotEmpty);
        for (final op in ops) {
          expect(op.fields.containsKey('clarified'), isFalse);
        }
      });
    }

    test('applyRouting restores out of Trash on the same seam', () async {
      final id = await seedOutcome();
      await db.todoDao.setIntent(id, Intent.trash, now: _ts);
      capture.clear();
      await db.todoDao.applyRouting(id, to: RoutingKind.nextAction, now: _ts);
      final op = only(todosCollection);
      expect(op.fields['intent'], 'next');
      expect(op.fields['done_at'], isNull);
    });

    // A move must not undo a completion this device has not received yet. The
    // wire is per field and last-write-wins on the HLC, so a route that
    // asserts `done_at: null` for an Outcome that is not done is a later write
    // that erases a completion another Device authored while this one was
    // offline. Only a route that really reopens a done Outcome may say so;
    // every other move says nothing about `done_at`. `containsKey`, because a
    // missing key reads as null.
    for (final kind in [
      RoutingKind.nextAction,
      RoutingKind.waitingFor,
      RoutingKind.maybe,
    ]) {
      test('applyRouting(${kind.name}) on an Outcome that is not done sends '
          'no done_at', () async {
        final id = await seedOutcome();
        capture.clear();

        await db.todoDao.applyRouting(id, to: kind, now: _ts);

        final op = only(todosCollection);
        expect(op.fields.containsKey('done_at'), isFalse,
            reason: 'a move that reopens nothing must not assert a completion '
                'this device never saw');
      });

      test('applyRouting(${kind.name}) on a done Outcome sends done_at: null',
          () async {
        final id = await seedOutcome();
        await db.todoDao.markDone(id, now: _ts);
        capture.clear();

        await db.todoDao.applyRouting(id, to: kind, now: _ts);

        final op = only(todosCollection);
        expect(op.fields.containsKey('done_at'), isTrue);
        expect(op.fields['done_at'], isNull,
            reason: 'reopening a done Outcome is a real change a peer has to '
                'learn about');
      });
    }

    test('markDone captures done_at and the Action completion', () async {
      final id = await seedOutcome();
      await db.todoDao.setCurrentActionText(id, 'Draft the memo', now: _ts);
      capture.clear();
      await db.todoDao.markDone(id, now: _ts);
      expect(only(todosCollection).fields['done_at'], isNotNull);
      expect(only(actionsCollection).fields['role'], 'done');
    });

    test('rescheduleTask and stampLastClarifiedAt each capture', () async {
      final id = await seedOutcome();
      await db.todoDao.rescheduleTask(id, DateTime.utc(2026, 8, 1), now: _ts);
      expect(only(todosCollection).fields['due_date'], '2026-08-01T00:00:00.000Z');
      capture.clear();
      await db.todoDao.stampLastClarifiedAt(id, now: _ts);
      expect(only(todosCollection).fields.keys,
          containsAll(['last_clarified_at', 'updated_at']));
    });

    test('setPersonTagsForTodo asserts adds and tombstones removals', () async {
      final id = await seedOutcome();
      final alice = await db.tagDao.createPersonTag('Alice', _userId);
      final bob = await db.tagDao.createPersonTag('Bob', _userId);
      await db.todoDao.setPersonTagsForTodo(id, {alice}, _userId);
      capture.clear();
      await db.todoDao.setPersonTagsAndStamp(id, {bob}, _userId, now: _ts);
      final junctions = {
        for (final op in capture.forCollection(todoTagsCollection))
          op.entityId: op.tombstone,
      };
      expect(junctions[todoTagIdFor(id, alice)], isTrue);
      expect(junctions[todoTagIdFor(id, bob)], isFalse);
    });

    test('setCurrentActionText stamps the Outcome and writes the Action', () async {
      final id = await seedOutcome();
      await db.todoDao.setCurrentActionText(id, 'Draft the memo', now: _ts);
      expect(only(todosCollection).fields.containsKey('last_clarified_at'), isTrue);
      expect(only(actionsCollection).fields['text'], 'Draft the memo');
    });

    test('deleteOutcome enumerates the cascade the server used to run', () async {
      final id = await seedOutcome();
      final tag = await db.tagDao.findOrCreateTag('errand', 'context', _userId);
      await db.tagDao.assignTag(id, tag, _userId);
      await db.captureDao.insertCapture(CapturesCompanion(
        id: const Value('c1'),
        title: const Value('a thought'),
        userId: const Value(_userId),
        createdAt: Value(_ts),
      ));
      await db.captureDao.linkOutcome('c1', id, _userId, at: _ts);
      await db.todoDao.setCurrentActionText(id, 'Draft the memo', now: _ts);
      await db.timeLogDao.openLog(taskId: id, userId: _userId, now: _ts);
      final logId = (await db.select(db.timeLogs).getSingle()).id;
      final actionId = (await db.select(db.actions).getSingle()).id;
      // A Starts after link at each end: this Outcome is the earlier one of
      // one and the later one of the other. A third joins two Outcomes that
      // survive, which this delete has no business touching.
      final keys = await seedOutcome(
        id: 'outcome-keys',
        title: 'Hand over the keys',
      );
      final van = await seedOutcome(id: 'outcome-van', title: 'Book the van');
      await seedLink(keys, id);
      await seedLink(id, van);
      await seedLink(van, keys);
      capture.clear();

      await db.todoDao.deleteOutcome(id);

      final byKey = {for (final op in capture.recorded) '${op.collection}/${op.entityId}': op};
      // Everything the server's ON DELETE CASCADE / SET NULL used to do, now
      // enumerated at authoring time.
      expect(byKey['$todosCollection/$id']!.tombstone, isTrue);
      expect(byKey['$actionsCollection/$actionId']!.tombstone, isTrue);
      expect(byKey['$todoTagsCollection/${todoTagIdFor(id, tag)}']!.tombstone, isTrue);
      expect(
        byKey['$captureOutcomesCollection/${captureOutcomeIdFor('c1', id)}']!.tombstone,
        isTrue,
      );
      // Both ends of a link go with the Outcome, or a peer keeps a row that
      // points at an Outcome that is gone for good.
      expect(
        byKey['$outcomeStartsAfterCollection/${startsAfterIdFor(keys, id)}']!
            .tombstone,
        isTrue,
      );
      expect(
        byKey['$outcomeStartsAfterCollection/${startsAfterIdFor(id, van)}']!
            .tombstone,
        isTrue,
      );
      expect(
        byKey.containsKey(
          '$outcomeStartsAfterCollection/${startsAfterIdFor(van, keys)}',
        ),
        isFalse,
        reason: 'a link between two surviving Outcomes is left alone',
      );
      // SET NULL, never a delete: time data survives its Outcome.
      final logOp = byKey['$timeLogsCollection/$logId']!;
      expect(logOp.tombstone, isFalse);
      expect(logOp.fields, {'action_id': null});
    });

    test('deleteOutcome leaves no Starts after link at either end', () async {
      final pack = await seedOutcome(id: 'outcome-pack', title: 'Pack');
      final keys = await seedOutcome(
        id: 'outcome-keys',
        title: 'Hand over the keys',
      );
      final van = await seedOutcome(id: 'outcome-van', title: 'Book the van');
      await seedLink(keys, pack);
      await seedLink(van, keys);
      await seedLink(van, pack);
      expect(await db.select(db.outcomeStartsAfter).get(), hasLength(3));

      await db.todoDao.deleteOutcome(keys);

      final left = await db.select(db.outcomeStartsAfter).get();
      expect(
        [for (final row in left) row.id],
        [startsAfterIdFor(van, pack)],
        reason: 'only the link between the two survivors is left',
      );
    });

    test('deleteOutcome authors nothing when the Outcome is already gone',
        () async {
      // The contract the method's docstring states — "0 if [id] was already
      // gone" — is a claim about the log too, not only the return value. A
      // snapshot callsite can hold an id this store never had (issue #600); a
      // tombstone authored for it is a delete a peer that *does* hold the
      // Outcome would apply.
      final removed = await db.todoDao.deleteOutcome('never-existed');

      expect(removed, 0);
      expect(capture.recorded, isEmpty,
          reason: 'a delete that removed nothing must assert nothing');
    });

    test('deleteOutcome leaves a dangling junction alone', () async {
      // Reachable without a typo: the projector never enforces referential
      // existence, so a pulled `deleteOutcome` can take the `todos` row while a
      // `todo_tags` row for the same id is still on its way. The cascade
      // enumerates by `todo_id`, so an ungated one tombstones junctions it never
      // established — and `capture_outcomes` links the *surviving* Capture holds.
      final id = await seedOutcome();
      final tag = await db.tagDao.findOrCreateTag('errand', 'context', _userId);
      await db.tagDao.assignTag(id, tag, _userId);
      await db.customStatement('DELETE FROM todos WHERE id = ?', [id]);
      final danglingBefore = await (db.select(db.todoTags)
            ..where((row) => row.todoId.equals(id)))
          .get();
      expect(danglingBefore, hasLength(1),
          reason: 'the raw parent delete must leave the junction dangling — '
              'otherwise this is the already-gone case, not the regression');
      capture.clear();

      final removed = await db.todoDao.deleteOutcome(id);

      expect(removed, 0);
      expect(capture.recorded, isEmpty,
          reason: 'the junction is not this absent Outcome\'s to tombstone');
      final danglingAfter = await (db.select(db.todoTags)
            ..where((row) => row.todoId.equals(id)))
          .get();
      expect(danglingAfter, hasLength(1),
          reason: 'the surviving junction is left untouched');
    });

    test('deleteOutcome tombstones the Outcome\'s pin and not a named Place',
        () async {
      // The pin goes with the Outcome, and the log has to say so or a peer
      // keeps a row nothing points at. A named Place belongs to the user's
      // list: the log must not mention it at all.
      final pinned = await seedOutcome(id: 'outcome-pinned');
      await db.todoDao.setCurrentActionText(pinned, 'Draft the memo', now: _ts);
      final pinnedActionId = (await db.actionDao.getCurrentAction(pinned))!.id;
      final pinId = await db.actionDao.setPin(
        pinnedActionId,
        PlaceArea.create(latitudeDegrees: 51.5, longitudeDegrees: -0.12)!,
        now: _ts,
      );

      final named = await seedOutcome(id: 'outcome-named');
      await db.todoDao.setCurrentActionText(named, 'Buy a hammer', now: _ts);
      final namedActionId = (await db.actionDao.getCurrentAction(named))!.id;
      final placeId = await db.placeDao.createNamedPlace(
        name: 'Hardware store',
        latitudeDegrees: 52.3702,
        longitudeDegrees: 4.8952,
        userId: _userId,
        now: _ts,
      );
      await db.actionDao.setNamedPlace(namedActionId, placeId, now: _ts);
      capture.clear();

      await db.todoDao.deleteOutcome(pinned);

      final placeOps = capture.forCollection(placesCollection);
      expect(placeOps, hasLength(1),
          reason: 'exactly the pin is asserted, and nothing else');
      expect(placeOps.single.entityId, pinId);
      expect(placeOps.single.tombstone, isTrue);

      // A delete that rolls back authors nothing: the pin tombstone must not
      // reach the log when the `todos` delete fails.
      final second = await seedOutcome(id: 'outcome-pinned-2');
      await db.todoDao.setCurrentActionText(second, 'Draft the memo', now: _ts);
      final secondActionId = (await db.actionDao.getCurrentAction(second))!.id;
      await db.actionDao.setPin(
        secondActionId,
        PlaceArea.create(latitudeDegrees: 51.5, longitudeDegrees: -0.12)!,
        now: _ts,
      );
      capture.clear();
      await db.customStatement(
          'CREATE TRIGGER todos_delete_fails BEFORE DELETE ON todos '
          "BEGIN SELECT RAISE(ABORT, 'todos is undeletable'); END");

      await expectLater(db.todoDao.deleteOutcome(second), throwsA(anything));

      expect(capture.forCollection(placesCollection), isEmpty,
          reason: 'a rolled-back scope authors no places op');
    });

    test('removePlannedAction tombstones its pin and not a named Place',
        () async {
      // The pin goes with the removed planned Action, and the log has to say
      // so or a peer keeps a row nothing points at. A named Place belongs to
      // the user's list: the log must not mention it at all.
      final pinned = await seedOutcome(id: 'outcome-planned-pinned');
      await db.todoDao.setCurrentActionText(pinned, 'Draft the memo', now: _ts);
      final pinnedActionId = (await db.actionDao.getCurrentAction(pinned))!.id;
      final pinId = await db.actionDao.setPin(
        pinnedActionId,
        PlaceArea.create(latitudeDegrees: 51.5, longitudeDegrees: -0.12)!,
        now: _ts,
      );
      await db.actionDao.demoteCurrentAction(pinnedActionId, now: _ts);

      final named = await seedOutcome(id: 'outcome-planned-named');
      await db.todoDao.setCurrentActionText(named, 'Buy a hammer', now: _ts);
      final namedActionId = (await db.actionDao.getCurrentAction(named))!.id;
      final placeId = await db.placeDao.createNamedPlace(
        name: 'Hardware store',
        latitudeDegrees: 52.3702,
        longitudeDegrees: 4.8952,
        userId: _userId,
        now: _ts,
      );
      await db.actionDao.setNamedPlace(namedActionId, placeId, now: _ts);
      await db.actionDao.demoteCurrentAction(namedActionId, now: _ts);
      capture.clear();

      await db.actionDao.removePlannedAction(pinnedActionId, now: _ts);

      final placeOps = capture.forCollection(placesCollection);
      expect(placeOps, hasLength(1),
          reason: 'exactly the pin is asserted, and nothing else');
      expect(placeOps.single.entityId, pinId);
      expect(placeOps.single.tombstone, isTrue);

      // A named Place is never tombstoned.
      capture.clear();
      await db.actionDao.removePlannedAction(namedActionId, now: _ts);
      expect(capture.forCollection(placesCollection), isEmpty,
          reason: 'a named Place is never tombstoned');

      // A removal that rolls back authors nothing: the pin tombstone must
      // not reach the log when the Outcome stamp fails.
      final second = await seedOutcome(id: 'outcome-planned-pinned-2');
      await db.todoDao.setCurrentActionText(second, 'Draft the memo', now: _ts);
      final secondActionId = (await db.actionDao.getCurrentAction(second))!.id;
      await db.actionDao.setPin(
        secondActionId,
        PlaceArea.create(latitudeDegrees: 51.5, longitudeDegrees: -0.12)!,
        now: _ts,
      );
      await db.actionDao.demoteCurrentAction(secondActionId, now: _ts);
      capture.clear();
      await db.customStatement(
          'CREATE TRIGGER todos_update_fails BEFORE UPDATE ON todos '
          "BEGIN SELECT RAISE(ABORT, 'todos is frozen'); END");

      await expectLater(
          db.actionDao.removePlannedAction(secondActionId, now: _ts),
          throwsA(anything));

      expect(capture.forCollection(placesCollection), isEmpty,
          reason: 'a rolled-back scope authors no places op');
    });

    test('upsertOutcome asserts the whole row when it creates one', () async {
      await db.todoDao.upsertOutcome(
        id: 'imported-1',
        createColumns: TodosCompanion(
          title: const Value('Ship the thing'),
          userId: const Value(_userId),
          createdAt: Value(_ts),
          updatedAt: Value(_ts),
          intent: const Value('next'),
          captureSource: const Value('nirvana_import'),
        ),
        updateColumns: const TodosCompanion(title: Value('Ship the thing')),
      );
      final op = only(todosCollection);
      expect(op.entityId, 'imported-1');
      expect(op.tombstone, isFalse);
      expect(op.fields['intent'], 'next');
      expect(op.fields['capture_source'], 'nirvana_import');
      expect(op.fields['created_at'], '2026-07-28T09:00:00.000Z');
      // Exactly the synced columns — no more, no less — so a peer can build the
      // row and nothing off-contract slips onto the wire.
      expect(op.fields.keys.toSet(),
          collectionCodecs[todosCollection]!.columns.keys.toSet());
    });
    test('applyRouting with a queue promote authors ops only when it lands (#788)',
        () async {
      final id = await seedOutcome();
      await db.todoDao.setIntent(id, Intent.maybe, now: _ts);
      await seedPlannedAction(db,
          outcomeId: id,
          text: 'Step one',
          userId: _userId,
          id: 'p1',
          position: 0);
      capture.clear();

      await db.customStatement(
          'CREATE TRIGGER todos_route_fails BEFORE UPDATE OF intent ON todos '
          "BEGIN SELECT RAISE(ABORT, 'route is unwritable'); END");
      await expectLater(
        db.todoDao.applyRouting(id,
            to: RoutingKind.nextAction, promotePlannedActionId: 'p1', now: _ts),
        throwsA(anything),
      );
      expect(capture.forCollection(todosCollection), isEmpty);
      expect(capture.forCollection(actionsCollection), isEmpty,
          reason: 'a rolled-back promote authors no op');

      await db.customStatement('DROP TRIGGER todos_route_fails');
      await db.todoDao.applyRouting(id,
          to: RoutingKind.nextAction, promotePlannedActionId: 'p1', now: _ts);
      final op = only(todosCollection);
      expect(op.fields['intent'], 'next');
      expect(op.fields['last_clarified_at'], isNotNull);
      expect(
          capture
              .forCollection(actionsCollection)
              .firstWhere((o) => o.entityId == 'p1')
              .fields['role'],
          'current');
    });


    test('a routing write that puts a Time context on the next Action carries '
        'it on the Action op (#1234)', () async {
      final id = await seedOutcome();
      final context = TimeContext.create(days: {4})!;
      capture.clear();

      await db.todoDao.applyRouting(
        id,
        to: RoutingKind.nextAction,
        actionText: 'Draft',
        time: OneTimeDraft(context),
        now: _ts,
      );

      final op = only(actionsCollection);
      expect(op.fields['time_context'], context.encode());
    });

    test('upsertOutcome asserts only the present fields when it updates',
        () async {
      final id = await seedOutcome();
      await db.todoDao.upsertOutcome(
        id: id,
        // Deliberately different from `updateColumns`: an existing row must be
        // driven by the update companion alone, or a re-import would restate the
        // birth facts and clobber the user's own later edits (issue #641).
        createColumns: TodosCompanion(
          title: const Value('should not be used'),
          userId: const Value(_userId),
          createdAt: Value(_ts),
          intent: const Value('maybe'),
        ),
        updateColumns: TodosCompanion(
          title: const Value('Ship it, refreshed'),
          updatedAt: Value(_ts),
        ),
      );
      final op = only(todosCollection);
      expect(op.fields.keys.toSet(), {'title', 'updated_at'});
      expect(op.fields['title'], 'Ship it, refreshed');
      // The row followed the same companion: no `intent` re-default.
      final row =
          await (db.select(db.todos)..where((t) => t.id.equals(id))).getSingle();
      expect(row.intent, 'next');
      expect(row.title, 'Ship it, refreshed');
    });
  });

  group('restoring a done Outcome', () {
    test('captures the reopened Outcome and the reopened Action', () async {
      final id = await seedOutcome();
      await db.todoDao.setCurrentActionText(id, 'Draft the memo', now: _ts);
      await db.todoDao.applyRouting(id, to: RoutingKind.done, now: _ts);
      capture.clear();

      await db.todoDao.applyRouting(id,
          to: RoutingKind.nextAction, reopenActionClosedByDone: true);

      final outcome = only(todosCollection);
      expect(outcome.fields.containsKey('done_at'), isTrue);
      expect(outcome.fields['done_at'], isNull);
      final action = only(actionsCollection);
      expect(action.fields['role'], 'current');
      expect(action.fields.containsKey('done_at'), isTrue);
      expect(action.fields['done_at'], isNull);
      expect(action.fields['updated_at'], isNotNull);
    });
  });

  group('action_dao', () {
    test('every planned-queue primitive captures', () async {
      final id = await seedOutcome();
      await db.actionDao.addPlannedAction(id, 'first', now: _ts);
      final planned = only(actionsCollection);
      expect(planned.fields['role'], 'planned');
      expect(planned.fields['position'], 0);
      final firstId = planned.entityId;
      capture.clear();

      await db.actionDao.addPlannedAction(id, 'second', now: _ts);
      final secondId = capture
          .forCollection(actionsCollection)
          .firstWhere((op) => op.fields['text'] == 'second')
          .entityId;
      capture.clear();

      await db.actionDao.reorderPlannedActions(id, [secondId, firstId], now: _ts);
      expect(
        {for (final op in capture.forCollection(actionsCollection)) op.entityId},
        {firstId, secondId},
      );
      capture.clear();

      await db.actionDao.promotePlannedAction(secondId, now: _ts);
      expect(
        capture
            .forCollection(actionsCollection)
            .firstWhere((op) => op.entityId == secondId)
            .fields['role'],
        'current',
      );
      capture.clear();

      await db.actionDao.supersedeAndPromote(firstId, now: _ts);
      final roles = {
        for (final op in capture.forCollection(actionsCollection))
          op.entityId: op.fields['role'],
      };
      expect(roles[secondId], 'superseded');
      expect(roles[firstId], 'current');
      capture.clear();

      await db.actionDao.demoteCurrentAction(firstId, now: _ts);
      expect(only(actionsCollection).fields['role'], 'planned');
      capture.clear();

      await db.actionDao.removePlannedAction(firstId, now: _ts);
      // A hard delete on the log is a tombstone, never row absence.
      expect(
        capture
            .forCollection(actionsCollection)
            .firstWhere((op) => op.entityId == firstId)
            .tombstone,
        isTrue,
      );
    });

    test('stopping an Action at its limit captures the mark', () async {
      final id = await seedOutcome();
      await db.actionDao.setCurrentAction(id, 'Draft', now: _ts);
      final actionId = (await db.actionDao.getCurrentAction(id))!.id;
      capture.clear();

      await db.actionDao.stopCurrentActionAtLimit(
        id,
        expectedActionId: actionId,
        now: _ts,
      );

      // The mark travels with the role: a peer that has the mark but not yet
      // the role reads the Action as still live, so the two cannot be split.
      final op = only(actionsCollection);
      expect(op.entityId, actionId);
      expect(op.fields['role'], 'superseded');
      expect(op.fields['stopped_at_limit_at'], isNotNull);
      expect(op.fields['updated_at'], isNotNull);
    });

    test('editAction mirrors metadata onto the Outcome on the same seam', () async {
      final id = await seedOutcome();
      await db.actionDao.setCurrentAction(id, 'Draft', now: _ts);
      final actionId = only(actionsCollection).entityId;
      capture.clear();
      await db.actionDao.editAction(actionId, energyLevel: 'low', now: _ts);
      expect(only(actionsCollection).fields['energy_level'], 'low');
      expect(only(todosCollection).fields['energy_level'], 'low');
    });

    test('setTimeContext captures time_context and updated_at, nothing on the '
        'Outcome', () async {
      final id = await seedOutcome();
      await db.actionDao.setCurrentAction(id, 'Draft', now: _ts);
      final actionId = only(actionsCollection).entityId;
      capture.clear();
      final value = TimeContext.create(days: {1})!;
      await db.actionDao.setTimeContext(actionId, value, now: _ts);
      final op = only(actionsCollection);
      expect(op.fields['time_context'], value.encode());
      expect(op.fields.containsKey('updated_at'), isTrue);
      expect(capture.forCollection(todosCollection), isEmpty);
    });

    test('a pin write authors the places row and points the Action at it',
        () async {
      final id = await seedOutcome();
      await db.actionDao.setCurrentAction(id, 'Draft', now: _ts);
      final actionId = only(actionsCollection).entityId;
      capture.clear();

      final area =
          PlaceArea.create(latitudeDegrees: 51.5, longitudeDegrees: -0.12)!;
      final pinId =
          await db.actionDao.setPin(actionId, area, name: 'Corner shop', now: _ts);
      expect(pinId, isNotNull);

      // The pin is an entity of its own: one op, asserting the whole row, so
      // a peer that has never seen the pin can build it.
      final pin = only(placesCollection);
      expect(pin.entityId, pinId);
      expect(pin.fields['kind'], 'pin');
      expect(pin.fields['name'], 'Corner shop');
      expect(pin.fields['latitude_microdegrees'], area.latitudeMicrodegrees);
      expect(pin.fields['longitude_microdegrees'], area.longitudeMicrodegrees);
      expect(pin.fields['radius_meters'], area.radiusMeters);
      expect(pin.fields['created_at'], isNotNull);

      // The Action op points at the pin it now carries.
      expect(only(actionsCollection).fields['place_id'], pinId);
    });

    test('the estimate sheet\'s write captures the estimate and the Timeboxed '
        'switch on the actions op', () async {
      final id = await seedOutcome();
      await db.actionDao.setCurrentAction(id, 'Draft', now: _ts);
      capture.clear();
      // The path the app takes: the estimate sheet writes the estimate and the
      // switch together, in one row write with one timestamp.
      await db.todoDao.updateFields(
        id,
        timeEstimate: 30,
        timeboxed: true,
        now: _ts,
      );
      final op = only(actionsCollection);
      expect(op.fields['timeboxed'], isTrue);
      expect(op.fields['time_estimate'], 30);
      expect(op.fields.containsKey('updated_at'), isTrue);
      // The switch is Action metadata, but turning it is a clarifying act, so
      // the Outcome's timestamp moves with it — unlike an organising tag,
      // which leaves the Outcome alone.
      final outcomeOps = capture.forCollection(todosCollection);
      expect(
        outcomeOps.any((op) => op.fields.containsKey('last_clarified_at')),
        isTrue,
        reason: 'the Outcome is stamped as a clarifying act',
      );
      expect(outcomeOps.every((op) => op.entityId == id), isTrue);
    });

    test('a seeded promote captures the drafted effort on the actions op, not '
        'just the todos mirror', () async {
      final id = await seedOutcome();
      // A draft on the Actionless Outcome, then a planned row with no estimates.
      await db.todoDao.updateFields(id, energyLevel: 'low', timeEstimate: 5);
      await db.actionDao.addPlannedAction(id, 'no effort', now: _ts);
      final plannedId = only(actionsCollection).entityId;
      capture.clear();

      await db.actionDao.promotePlannedAction(plannedId, now: _ts);

      // The seed lands on the promoted Action, so the actions op must describe
      // it — a peer replaying only the todos mirror would leave the Action bare.
      final actionOp = capture
          .forCollection(actionsCollection)
          .firstWhere((op) => op.entityId == plannedId);
      expect(actionOp.fields['role'], 'current');
      expect(actionOp.fields['energy_level'], 'low');
      expect(actionOp.fields['time_estimate'], 5);
      final todoOp = capture
          .forCollection(todosCollection)
          .firstWhere((op) => op.entityId == id);
      expect(todoOp.fields['energy_level'], 'low');
      expect(todoOp.fields['time_estimate'], 5);
    });

    test('supersede closes the open log and reopens against the successor',
        () async {
      final id = await seedOutcome();
      await db.actionDao.setCurrentAction(id, 'Draft', now: _ts);
      await db.timeLogDao.openLog(taskId: id, userId: _userId, now: _ts);
      final openLogId = (await db.select(db.timeLogs).getSingle()).id;
      capture.clear();

      await db.actionDao
          .supersedeCurrentAction(id, newActionText: 'Rewrite', now: _ts);
      final logOps = {
        for (final op in capture.forCollection(timeLogsCollection)) op.entityId: op,
      };
      expect(logOps[openLogId]!.fields['ended_at'], isNotNull);
      final reopened = logOps.values.firstWhere((op) => op.entityId != openLogId);
      expect(reopened.fields['ended_at'], isNull);
      expect(reopened.fields['task_id'], id);
    });
  });

  group('place_dao', () {
    /// A named place, and the id it got.
    Future<String> seedPlace({String name = 'Hardware store'}) async {
      final id = await db.placeDao.createNamedPlace(
        name: name,
        latitudeDegrees: 52.3702,
        longitudeDegrees: 4.8952,
        userId: _userId,
        now: _ts,
      );
      return id!;
    }

    Future<String> seedWindow() async {
      final id = await db.timeWindowDao.createTimeWindow(
        name: 'Weekday hours',
        hours: {
          for (var day = 1; day <= 5; day++)
            day: (startMinute: 11 * 60, endMinute: 20 * 60),
        },
        userId: _userId,
        now: _ts,
      );
      return id!;
    }

    test('creation asserts the whole row, so a peer can build the place',
        () async {
      final id = await seedPlace();

      final op = only(placesCollection);
      expect(op.entityId, id);
      expect(op.tombstone, isFalse);
      expect(op.fields['user_id'], _userId);
      expect(op.fields['kind'], 'named');
      expect(op.fields['name'], 'Hardware store');
      expect(op.fields['latitude_microdegrees'], 52370200);
      expect(op.fields['longitude_microdegrees'], 4895200);
      expect(op.fields['radius_meters'], 150);
      expect(op.fields['created_at'], '2026-07-28T09:00:00.000Z');
    });

    test('setPlaceHours asserts all three fields in one op', () async {
      // Issue #1074: a place's hours travel as one write, so a peer never
      // sees a window and own hours side by side.
      final placeId = await seedPlace();
      final windowId = await seedWindow();
      capture.clear();

      final written = await db.placeDao.setPlaceHours(
        placeId: placeId,
        timeWindowId: windowId,
        timeZone: 'Europe/Berlin',
        now: _ts,
      );

      expect(written, isTrue);
      final op = only(placesCollection);
      expect(op.entityId, placeId);
      expect(op.tombstone, isFalse);
      expect(op.fields.keys.toSet(),
          {'time_window_id', 'hours', 'time_zone', 'updated_at'});
      expect(op.fields['time_window_id'], windowId);
      expect(op.fields['hours'], isNull);
      expect(op.fields['time_zone'], 'Europe/Berlin');
      expect(op.fields['updated_at'], '2026-07-28T09:00:00.000Z');
    });

    test('clearing the hours asserts the three fields as null', () async {
      final placeId = await seedPlace();
      final windowId = await seedWindow();
      await db.placeDao.setPlaceHours(
        placeId: placeId,
        timeWindowId: windowId,
        timeZone: 'Europe/Berlin',
        now: _ts,
      );
      capture.clear();

      await db.placeDao.setPlaceHours(placeId: placeId, now: _ts);

      final op = only(placesCollection);
      expect(op.fields['time_window_id'], isNull);
      expect(op.fields['hours'], isNull);
      expect(op.fields['time_zone'], isNull);
    });

    test('deleting a window detaches each place that uses it, then tombstones',
        () async {
      // Issue #1074: a peer must see every place lose its hours before it
      // sees the window go.
      final windowId = await seedWindow();
      final first = await seedPlace(name: 'Hardware store');
      final second = await seedPlace(name: 'Garden centre');
      for (final placeId in [first, second]) {
        await db.placeDao.setPlaceHours(
          placeId: placeId,
          timeWindowId: windowId,
          timeZone: 'Europe/Amsterdam',
          now: _ts,
        );
      }
      capture.clear();

      await db.timeWindowDao.deleteTimeWindow(windowId, now: _ts);

      final placeOps = capture.forCollection(placesCollection);
      expect(placeOps.map((op) => op.entityId), unorderedEquals([first, second]));
      for (final op in placeOps) {
        expect(op.tombstone, isFalse);
        expect(op.fields['time_window_id'], isNull);
        expect(op.fields['hours'], isNull);
        expect(op.fields['time_zone'], isNull);
      }
      final order = capture.recorded.map((op) => op.collection).toList();
      expect(order.lastIndexOf(placesCollection),
          lessThan(order.indexOf(timeWindowsCollection)));
      expect(only(timeWindowsCollection).tombstone, isTrue);
    });

    test('a refused write authors no op', () async {
      final placeId = await seedPlace();
      final windowId = await seedWindow();
      capture.clear();

      // A window that names no window, and both kinds of hours at once.
      expect(
        await db.placeDao.setPlaceHours(
          placeId: placeId,
          timeWindowId: 'no-such-window',
          now: _ts,
        ),
        isFalse,
      );
      expect(
        await db.placeDao.setPlaceHours(
          placeId: placeId,
          timeWindowId: windowId,
          hours: TimeWindowHours.create({
            1: (startMinute: 11 * 60, endMinute: 20 * 60),
          }),
          now: _ts,
        ),
        isFalse,
      );

      expect(capture.recorded, isEmpty);
    });
  });

  group('project_dao', () {
    test('each method captures only its own fields', () async {
      final id = await seedOutcome();

      await db.projectDao.putOutcomeInNewProject(
          outcomeId: id, name: 'Move house', userId: _userId, now: _ts);
      final created = only(projectsCollection);
      expect(created.fields.keys.toSet(),
          collectionCodecs[projectsCollection]!.columns.keys.toSet()
            ..remove('updated_at'));
      expect(only(todosCollection).fields.keys, ['project_id']);

      capture.clear();
      await db.projectDao.renameProject(
          projectId: created.entityId, name: 'Move flat', now: _ts);
      expect(only(projectsCollection).fields.keys, ['name', 'updated_at']);
      expect(capture.forCollection(todosCollection), isEmpty);

      capture.clear();
      await db.projectDao.takeOutcomeOut(outcomeId: id);
      expect(only(todosCollection).fields, {'project_id': null});
      expect(capture.forCollection(projectsCollection), isEmpty);
    });
  });

  group('tag_dao', () {
    test('upsertTag without an id asserts the whole row', () async {
      await db.tagDao.upsertTag(const TagsCompanion(
        name: Value('errand'),
        type: Value('context'),
        userId: Value(_userId),
      ));
      final stored = await db.select(db.tags).getSingle();
      final op = only(tagsCollection);
      expect(op.entityId, stored.id);
      expect(op.fields.keys.toSet(),
          collectionCodecs[tagsCollection]!.columns.keys.toSet());
    });

    test('a Folder authored through folderTagType travels as project', () async {
      // The constant names the stored `tags.type` of a Folder, and the stored
      // value has not changed: a row, an op and an export still carry the
      // literal 'project'.
      await db.tagDao.upsertTag(const TagsCompanion(
        name: Value('Home'),
        type: Value(folderTagType),
        userId: Value(_userId),
      ));
      final op = only(tagsCollection);
      expect(op.fields['type'], 'project');
    });

    test('creation asserts the row; a colour edit asserts only the colour',
        () async {
      final tagId = await db.tagDao.findOrCreateTag('errand', 'context', _userId);
      expect(only(tagsCollection).fields.keys.toSet(),
          collectionCodecs[tagsCollection]!.columns.keys.toSet());
      capture.clear();
      await db.tagDao.updateColor(tagId, '#123456');
      expect(only(tagsCollection).fields, {'color': '#123456'});
    });

    test('merge tombstones the source tag and every junction it held', () async {
      final outcome = await seedOutcome();
      final source = await db.tagDao.findOrCreateTag('a', 'context', _userId);
      final target = await db.tagDao.findOrCreateTag('b', 'context', _userId);
      await db.tagDao.assignTag(outcome, source, _userId);
      capture.clear();

      await db.tagDao.merge(source, target);
      final byKey = {
        for (final op in capture.recorded) '${op.collection}/${op.entityId}': op,
      };
      expect(byKey['$tagsCollection/$source']!.tombstone, isTrue);
      expect(byKey['$tagsCollection/$source']!.fields,
          {tagMergedIntoField: target});
      expect(
        byKey['$todoTagsCollection/${todoTagIdFor(outcome, source)}']!.tombstone,
        isTrue,
      );
      expect(
        byKey['$todoTagsCollection/${todoTagIdFor(outcome, target)}']!.tombstone,
        isFalse,
      );
    });

    test('merge also moves Capture hints and tombstones the source hint',
        () async {
      await seedCapture();
      final source = await db.tagDao.findOrCreateTag('a', 'context', _userId);
      final target = await db.tagDao.findOrCreateTag('b', 'context', _userId);
      await db.captureDao.assignTagHint('c1', source, _userId);
      capture.clear();

      await db.tagDao.merge(source, target);
      final byKey = {
        for (final op in capture.forCollection(captureTagsCollection))
          op.entityId: op.tombstone,
      };
      expect(byKey[captureTagIdFor('c1', source)], isTrue);
      expect(byKey[captureTagIdFor('c1', target)], isFalse);
    });

    test('deleteTag tombstones the tag and every junction of both kinds',
        () async {
      final outcome = await seedOutcome();
      await seedCapture();
      final tag = await db.tagDao.findOrCreateTag('a', 'person', _userId);
      await db.tagDao.assignTag(outcome, tag, _userId);
      await db.captureDao.assignTagHint('c1', tag, _userId);
      capture.clear();

      await db.tagDao.deleteTag(tag);
      final byKey = {
        for (final op in capture.recorded)
          '${op.collection}/${op.entityId}': op.tombstone,
      };
      expect(byKey['$tagsCollection/$tag'], isTrue);
      expect(
          capture.forCollection(tagsCollection).single.fields, isEmpty,
          reason: 'an outright delete names no surviving Tag');
      expect(byKey['$todoTagsCollection/${todoTagIdFor(outcome, tag)}'], isTrue);
      expect(
          byKey['$captureTagsCollection/${captureTagIdFor('c1', tag)}'], isTrue);
      expect(byKey, hasLength(3));
    });

    test('enforceSingleFolder tombstones the displaced project link', () async {
      final outcome = await seedOutcome();
      final first = await db.tagDao.findOrCreateTag('p1', 'project', _userId);
      final second = await db.tagDao.findOrCreateTag('p2', 'project', _userId);
      await db.tagDao.enforceSingleFolder(outcome, _userId, first);
      capture.clear();
      await db.tagDao.enforceSingleFolder(outcome, _userId, second);
      final byKey = {
        for (final op in capture.forCollection(todoTagsCollection))
          op.entityId: op.tombstone,
      };
      expect(byKey[todoTagIdFor(outcome, first)], isTrue);
      expect(byKey[todoTagIdFor(outcome, second)], isFalse);
    });

    test('the bulk Tag and Project batches author todo_tags ops only', () async {
      final a = await seedOutcome(id: 'a');
      final b = await seedOutcome(id: 'b');
      final tag = await db.tagDao.findOrCreateTag('home', 'context', _userId);
      final project = await db.tagDao.findOrCreateTag('P', 'project', _userId);
      capture.clear();

      await db.tagDao.assignTagToOutcomes({a, b}, tag, _userId);
      await db.tagDao.setFolderForOutcomes({a, b}, project, _userId);
      await db.tagDao.removeTagFromOutcomes({a, b}, tag);

      expect(capture.recorded.map((o) => o.collection).toSet(),
          {todoTagsCollection});
      expect(capture.forCollection(todoTagsCollection), hasLength(6));
    });
  });

  // The four removal paths on the task detail screen (#782). Each one drops a
  // link the user asked to drop, so each one has to *describe* the drop:
  // unassignment is a tombstone op, never row absence, or the removal never
  // leaves the device and the next pull restores the tag the user removed.
  group('the four removal paths', () {
    TaskDetailNotifier notifierFor(String todoId) =>
        TaskDetailNotifier(db: db, userId: _userId, todoId: todoId);

    test('removing a context tombstones the link', () async {
      final id = await seedOutcome();
      final context = await db.tagDao.findOrCreateTag('home', 'context', _userId);
      final notifier = notifierFor(id);
      await notifier.assignContextTag(context);
      capture.clear();

      expect(await notifier.removeContextTag(context), isTrue);

      final junction = only(todoTagsCollection);
      expect(junction.entityId, todoTagIdFor(id, context));
      expect(junction.tombstone, isTrue);
      expect(await db.select(db.todoTags).get(), isEmpty);
    });

    test('removing a person tombstones the link and stamps the Outcome',
        () async {
      final id = await seedOutcome();
      final person = await db.tagDao.createPersonTag('Alice', _userId);
      final notifier = notifierFor(id);
      await notifier.assignPersonTag(person);
      capture.clear();

      expect(await notifier.removePersonTag(person), isTrue);

      final junction = only(todoTagsCollection);
      expect(junction.entityId, todoTagIdFor(id, person));
      expect(junction.tombstone, isTrue);
      expect(only(todosCollection).fields.containsKey('last_clarified_at'),
          isTrue);
      expect(await db.select(db.todoTags).get(), isEmpty);
    });

    test('clearing every person tombstones each link it drops', () async {
      final id = await seedOutcome();
      final alice = await db.tagDao.createPersonTag('Alice', _userId);
      final bob = await db.tagDao.createPersonTag('Bob', _userId);
      final notifier = notifierFor(id);
      await notifier.setPersonTags({alice, bob});
      capture.clear();

      expect(await notifier.routeToNextAction(), isTrue);

      final junctions = capture.forCollection(todoTagsCollection);
      expect(junctions, hasLength(2));
      expect(junctions.map((op) => op.entityId).toSet(),
          {todoTagIdFor(id, alice), todoTagIdFor(id, bob)});
      expect(junctions.every((op) => op.tombstone), isTrue);
      expect(await db.select(db.todoTags).get(), isEmpty);
    });

    test('clearing the Project tombstones the link', () async {
      final id = await seedOutcome();
      final project =
          await db.tagDao.findOrCreateTag('Move house', 'project', _userId);
      final notifier = notifierFor(id);
      await notifier.assignFolder(project);
      capture.clear();

      expect(await notifier.clearFolder(), OrganisingOutcome.organised);

      final junction = only(todoTagsCollection);
      expect(junction.entityId, todoTagIdFor(id, project));
      expect(junction.tombstone, isTrue);
      expect(await db.select(db.todoTags).get(), isEmpty);
    });

    // A removal of a link this device never held describes no effect. A
    // tombstone for it would travel to the peers, and under last-writer-wins
    // it would drop an assignment a peer had just made — the removal would
    // take a link it never had. Every other removal path in the DAO
    // tombstones only the links it found; this one has to match them.
    test('removing a link the Outcome does not hold authors no op', () async {
      final id = await seedOutcome();
      final context = await db.tagDao.findOrCreateTag('home', 'context', _userId);
      final notifier = notifierFor(id);
      capture.clear();

      expect(await notifier.removeContextTag(context), isTrue);

      expect(capture.forCollection(todoTagsCollection), isEmpty,
          reason: 'there was no link to remove, so there is nothing to describe');
      expect(await db.select(db.todoTags).get(), isEmpty);
    });

    test('removing a person the Outcome does not hold authors no junction op',
        () async {
      final id = await seedOutcome();
      final person = await db.tagDao.createPersonTag('Alice', _userId);
      final notifier = notifierFor(id);
      capture.clear();

      expect(await notifier.removePersonTag(person), isTrue);

      expect(capture.forCollection(todoTagsCollection), isEmpty,
          reason: 'there was no link to remove, so there is nothing to describe');
    });

    // The removal and its tombstone are one transaction, so a rolled-back
    // removal leaves the link in place and authors nothing: there is no
    // halfway state in which the peer has dropped the tag and this device has
    // not.
    test('a rolled-back removal keeps the link and authors no op', () async {
      final id = await seedOutcome();
      final context = await db.tagDao.findOrCreateTag('home', 'context', _userId);
      final notifier = notifierFor(id);
      await notifier.assignContextTag(context);
      capture.clear();

      await expectLater(
        db.capturing(() async {
          await notifier.removeContextTag(context);
          throw StateError('rolled back after the removal');
        }),
        throwsStateError,
      );

      expect(await db.select(db.todoTags).get(), hasLength(1));
      expect(capture.recorded, isEmpty,
          reason: 'the tombstone cannot escape the removal\'s transaction');
    });

    test('a rolled-back clear keeps every person link and authors no op',
        () async {
      final id = await seedOutcome();
      final alice = await db.tagDao.createPersonTag('Alice', _userId);
      final bob = await db.tagDao.createPersonTag('Bob', _userId);
      final notifier = notifierFor(id);
      await notifier.setPersonTags({alice, bob});
      capture.clear();

      await expectLater(
        db.capturing(() async {
          await notifier.routeToNextAction();
          throw StateError('rolled back after the clear');
        }),
        throwsStateError,
      );

      expect(await db.select(db.todoTags).get(), hasLength(2));
      expect(capture.recorded, isEmpty,
          reason: 'the tombstones cannot escape the clear\'s transaction');
    });

    test('a failed link removal leaves the Outcome unrouted', () async {
      final id = await seedOutcome();
      final alice = await db.tagDao.createPersonTag('Alice', _userId);
      final notifier = notifierFor(id);
      await notifier.setPersonTags({alice});
      await notifier.routeTo(RoutingKind.maybe);
      capture.clear();
      await db.customStatement(
          'CREATE TRIGGER todo_tags_delete_fails BEFORE DELETE ON todo_tags '
          "BEGIN SELECT RAISE(ABORT, 'todo_tags is unwritable'); END");

      await expectLater(notifier.routeToNextAction(), throwsA(anything));

      expect((await db.todoDao.getTodo(id))!.intent, 'maybe');
      expect(await db.select(db.todoTags).get(), hasLength(1));
      expect(capture.recorded, isEmpty);
    });
  });

  group('bulk routing', () {
    test('applyRoutingToOutcomes authors one todos op per landed Outcome',
        () async {
      final a = await seedOutcome(id: 'a');
      final b = await seedOutcome(id: 'b');
      capture.clear();
      await db.todoDao.applyRoutingToOutcomes({a, b, 'gone'},
          to: RoutingKind.maybe, now: _ts);
      final ops = capture.forCollection(todosCollection);
      expect(ops, hasLength(2));
      expect(ops.map((o) => o.entityId).toSet(), {a, b});
    });
  });

  group('capture_dao', () {
    test('insertCapture asserts the whole row', () async {
      await seedCapture();
      expect(only(capturesCollection).fields.keys.toSet(),
          collectionCodecs[capturesCollection]!.columns.keys.toSet());
    });

    test('insertCapture without an id asserts the whole row', () async {
      await db.captureDao.insertCapture(CapturesCompanion(
        title: const Value('a thought'),
        userId: const Value(_userId),
        createdAt: Value(_ts),
      ));
      final stored = await db.select(db.captures).getSingle();
      final op = only(capturesCollection);
      expect(op.entityId, stored.id);
      expect(op.fields.keys.toSet(),
          collectionCodecs[capturesCollection]!.columns.keys.toSet());
    });

    test('insertPushedCapture without an id still reports the Capture',
        () async {
      await db.captureDao.insertPushedCapture(CapturesCompanion(
        title: const Value('a pushed thought'),
        captureSource: const Value('app_push'),
        userId: const Value(_userId),
        createdAt: Value(_ts),
      ));
      final stored = await db.select(db.captures).getSingle();
      final op = only(capturesCollection);
      expect(op.entityId, stored.id);
      expect(op.fields.keys.toSet(),
          collectionCodecs[capturesCollection]!.columns.keys.toSet()
            ..remove('clarified_at'));
    });

    test('a pushed Capture carries its app name, link and verified sender on '
        'the wire', () async {
      await db.captureDao.insertPushedCapture(CapturesCompanion(
        id: const Value('pushed-1'),
        title: const Value('Reply to Priya about the lease'),
        captureSource: const Value('app_push'),
        sourceAppName: const Value('Mail Watcher'),
        sourceLink: const Value('https://mail.example.com/m/123'),
        sourcePackage: const Value('com.example.mailwatcher'),
        sourcePackageLabel: const Value('Mail'),
        userId: const Value(_userId),
        createdAt: Value(_ts),
        updatedAt: Value(_ts),
      ));
      final op = only(capturesCollection);
      expect(op.fields['capture_source'], 'app_push');
      expect(op.fields['source_app_name'], 'Mail Watcher');
      expect(op.fields['source_link'], 'https://mail.example.com/m/123');
      // The package Android verified as the caller, and the name Android gave
      // it, travel with the Capture to the user's other Devices.
      expect(op.fields['source_package'], 'com.example.mailwatcher');
      expect(op.fields['source_package_label'], 'Mail');
      // A create asserts the whole synced row, minus `clarified_at`: a pushed
      // Capture has never been clarified, so it does not say so on the wire.
      expect(op.fields.keys.toSet(),
          collectionCodecs[capturesCollection]!.columns.keys.toSet()
            ..remove('clarified_at'));
    });

    test('an update asserts the new columns only when it carries them',
        () async {
      await seedCapture();
      capture.clear();
      await db.captureDao.upsertCapture(
        id: 'c1',
        createColumns: CapturesCompanion(
          title: const Value('should not be used'),
          userId: const Value(_userId),
          createdAt: Value(_ts),
        ),
        updateColumns: CapturesCompanion(
          sourceLink: const Value('https://mail.example.com/m/123'),
          updatedAt: Value(_ts),
        ),
      );
      expect(only(capturesCollection).fields.keys.toSet(),
          {'source_link', 'updated_at'});
    });

    test('stamp is idempotent on the wire; unstamp is a null field write',
        () async {
      await seedCapture();
      capture.clear();
      await db.captureDao.stampClarified('c1', at: _ts);
      expect(only(capturesCollection).fields['clarified_at'], isNotNull);
      capture.clear();
      // A second stamp moves nothing, so it authors nothing.
      await db.captureDao.stampClarified('c1', at: _ts.add(const Duration(hours: 1)));
      expect(capture.forCollection(capturesCollection), isEmpty);
      capture.clear();
      await db.captureDao.unstampClarified('c1');
      final op = only(capturesCollection);
      expect(op.tombstone, isFalse, reason: 'the Capture is alive, back in the Inbox');
      expect(op.fields['clarified_at'], isNull);
    });

    test('link/unlink and hints are junction writes and tombstones', () async {
      final outcome = await seedOutcome();
      await seedCapture();
      final tag = await db.tagDao.findOrCreateTag('errand', 'context', _userId);
      capture.clear();

      await db.captureDao.linkOutcome('c1', outcome, _userId, at: _ts);
      expect(only(captureOutcomesCollection).entityId,
          captureOutcomeIdFor('c1', outcome));
      capture.clear();

      await db.captureDao.unlinkOutcome('c1', outcome);
      expect(only(captureOutcomesCollection).tombstone, isTrue);
      capture.clear();

      await db.captureDao.assignTagHint('c1', tag, _userId);
      expect(only(captureTagsCollection).entityId, captureTagIdFor('c1', tag));
      capture.clear();

      await db.captureDao.removeTagHint('c1', tag);
      expect(only(captureTagsCollection).tombstone, isTrue);
      capture.clear();

      // A delete that matches nothing describes no effect: authoring the
      // tombstone anyway would let an idempotent call bury a link another
      // device created concurrently under the same deterministic id.
      await db.captureDao.removeTagHint('c1', tag);
      await db.captureDao.unlinkOutcome('c1', outcome);
      expect(capture.recorded, isEmpty);
    });

    test('upsertCapture asserts the whole row when it creates one', () async {
      await db.captureDao.upsertCapture(
        id: 'imported-1',
        createColumns: CapturesCompanion(
          title: const Value('Random thought'),
          userId: const Value(_userId),
          captureSource: const Value('nirvana_import'),
          createdAt: Value(_ts),
          updatedAt: Value(_ts),
        ),
        updateColumns: const CapturesCompanion(title: Value('Random thought')),
      );
      final op = only(capturesCollection);
      expect(op.entityId, 'imported-1');
      expect(op.tombstone, isFalse);
      expect(op.fields['capture_source'], 'nirvana_import');
      // A brand-new Capture lands in the Inbox, and says so on the wire.
      expect(op.fields['clarified_at'], isNull);
      expect(op.fields.keys.toSet(),
          collectionCodecs[capturesCollection]!.columns.keys.toSet());
    });

    test('upsertCapture updates without disturbing a clarified Capture',
        () async {
      await seedCapture();
      await db.captureDao.stampClarified('c1', at: _ts);
      capture.clear();

      await db.captureDao.upsertCapture(
        id: 'c1',
        createColumns: CapturesCompanion(
          title: const Value('should not be used'),
          userId: const Value(_userId),
          createdAt: Value(_ts),
        ),
        updateColumns: CapturesCompanion(
          title: const Value('a thought, reworded'),
          updatedAt: Value(_ts),
        ),
      );

      final op = only(capturesCollection);
      expect(op.fields.keys.toSet(), {'title', 'updated_at'});
      // The clarify act is the user's, not the source's: a re-run must not push a
      // clarified Capture back to the Inbox, on the row or on the log.
      expect(op.fields.containsKey('clarified_at'), isFalse);
      final row = await db.captureDao.getCapture('c1');
      expect(row!.clarifiedAt, _ts);
      expect(row.createdAt, _ts);
      expect(row.title, 'a thought, reworded');
    });
  });

  group('focus_session_dao', () {
    test('openSession captures the session and pair-derived Plan rows', () async {
      final outcome = await seedOutcome();
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: [outcome], now: _ts);
      expect(only(focusSessionsCollection).entityId, sessionId);
      final planOp = only(focusSessionTasksCollection);
      // The entity id is the pair derivation, not the random local `id`.
      expect(planOp.entityId, focusSessionTaskIdFor(sessionId, outcome));
      expect(planOp.fields['position'], 0);
      expect(planOp.fields.containsKey('added_during_execution_at'), isTrue);
      expect(planOp.fields['added_during_execution_at'], isNull);
    });

    test('addOutcomeToPlan captures one Plan entry carrying when it was added',
        () async {
      final planned = await seedOutcome(id: 'planned-1', title: 'Planned');
      final added = await seedOutcome(id: 'added-1', title: 'Added');
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: [planned], now: _ts);
      capture.clear();
      final changed = await db.focusSessionDao
          .addOutcomeToPlan(sessionId: sessionId, taskId: added, now: _ts);
      expect(changed, isTrue);
      final op = only(focusSessionTasksCollection);
      expect(op.entityId, focusSessionTaskIdFor(sessionId, added));
      expect(op.fields['position'], 1);
      expect(op.fields['added_during_execution_at'], isNotNull);
      // Every codec field is authored, as openSession does.
      expect(op.fields.keys.toSet(),
          containsAll(collectionCodecs[focusSessionTasksCollection]!.columns.keys));
    });

    test('addOutcomesToPlan captures one Plan entry per Outcome, in order',
        () async {
      final planned = await seedOutcome(id: 'planned-1', title: 'Planned');
      final first = await seedOutcome(id: 'first-1', title: 'First');
      final second = await seedOutcome(id: 'second-1', title: 'Second');
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: [planned], now: _ts);
      capture.clear();
      final added = await db.focusSessionDao.addOutcomesToPlan(
        sessionId: sessionId,
        taskIds: [first, second],
        now: _ts,
      );
      expect(added, 2);
      final ops = capture.forCollection(focusSessionTasksCollection);
      expect(ops, hasLength(2));
      expect(ops[0].entityId, focusSessionTaskIdFor(sessionId, first));
      expect(ops[0].fields['position'], 1);
      expect(ops[0].fields['added_during_execution_at'], isNotNull);
      expect(ops[1].entityId, focusSessionTaskIdFor(sessionId, second));
      expect(ops[1].fields['position'], 2);
      expect(ops[1].fields['added_during_execution_at'], isNotNull);
      // Every codec field is authored, as the one-at-a-time add does.
      for (final op in ops) {
        expect(op.fields.keys.toSet(),
            containsAll(collectionCodecs[focusSessionTasksCollection]!.columns.keys));
      }
    });

    test('openSession writes a time set during planning with the Plan row',
        () async {
      final pinned = await seedOutcome(id: 'pinned-1', title: 'Pinned');
      final free = await seedOutcome(id: 'free-1', title: 'Free');
      final pin = DateTime.utc(2026, 11, 16, 9, 30);
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: [pinned, free],
        pinnedStartByTaskId: {pinned: pin},
        now: _ts,
      );
      final byKey = {
        for (final op in capture.recorded) '${op.collection}/${op.entityId}': op,
      };
      final pinnedOp =
          byKey['$focusSessionTasksCollection/${focusSessionTaskIdFor(sessionId, pinned)}']!;
      final freeOp =
          byKey['$focusSessionTasksCollection/${focusSessionTaskIdFor(sessionId, free)}']!;
      expect(pinnedOp.fields['pinned_start_at'], '2026-11-16T09:30:00.000Z');
      expect(freeOp.fields['pinned_start_at'], isNull);
      expect(freeOp.fields.containsKey('pinned_start_at'), isTrue,
          reason: 'the row is authored whole, with the field null');
    });

    test('setPinnedStart authors one field op, and null clears it', () async {
      final outcome = await seedOutcome();
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: [outcome], now: _ts);
      capture.clear();
      await db.focusSessionDao.setPinnedStart(
        sessionId: sessionId,
        taskId: outcome,
        pinnedStartAt: DateTime.utc(2026, 11, 16, 14, 5, 0, 987, 654),
      );
      final setOp = only(focusSessionTasksCollection);
      expect(setOp.entityId, focusSessionTaskIdFor(sessionId, outcome));
      expect(setOp.fields, {'pinned_start_at': '2026-11-16T14:05:00.987Z'});

      capture.clear();
      await db.focusSessionDao.setPinnedStart(
        sessionId: sessionId,
        taskId: outcome,
        pinnedStartAt: null,
      );
      expect(only(focusSessionTasksCollection).fields,
          {'pinned_start_at': null});
    });

    test('setPinnedStart refuses an Outcome that is not in the Plan', () async {
      final planned = await seedOutcome(id: 'planned-1', title: 'Planned');
      final other = await seedOutcome(id: 'other-1', title: 'Other');
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: [planned], now: _ts);
      capture.clear();
      await expectLater(
        db.focusSessionDao.setPinnedStart(
          sessionId: sessionId,
          taskId: other,
          pinnedStartAt: DateTime.utc(2026, 11, 16, 9),
        ),
        throwsStateError,
      );
      expect(capture.recorded, isEmpty);
    });

    test('acceptBatch authors one field op per member, atomically', () async {
      final first = await seedOutcome(id: 'batch-1', title: 'First');
      final second = await seedOutcome(id: 'batch-2', title: 'Second');
      final sessionId = await db.focusSessionDao.openSession(
          userId: _userId, taskIds: [first, second], now: _ts);
      capture.clear();
      await db.focusSessionDao.acceptBatch(
        sessionId: sessionId,
        batchId: 'batch-x',
        startByTaskId: {
          first: DateTime.utc(2026, 11, 16, 10),
          second: DateTime.utc(2026, 11, 16, 10, 10),
        },
      );
      final ops = capture.forCollection(focusSessionTasksCollection);
      expect(ops, hasLength(2));
      final byEntity = {for (final op in ops) op.entityId: op};
      expect(byEntity[focusSessionTaskIdFor(sessionId, first)]!.fields, {
        'pinned_start_at': '2026-11-16T10:00:00.000Z',
        'batch_id': 'batch-x',
      });
      expect(byEntity[focusSessionTaskIdFor(sessionId, second)]!.fields, {
        'pinned_start_at': '2026-11-16T10:10:00.000Z',
        'batch_id': 'batch-x',
      });
    });

    test('acceptBatch refuses an Outcome outside the Plan and writes nothing',
        () async {
      final planned = await seedOutcome(id: 'planned-1', title: 'Planned');
      final other = await seedOutcome(id: 'other-1', title: 'Other');
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: [planned], now: _ts);
      capture.clear();
      await expectLater(
        db.focusSessionDao.acceptBatch(
          sessionId: sessionId,
          batchId: 'batch-x',
          startByTaskId: {
            planned: DateTime.utc(2026, 11, 16, 10),
            other: DateTime.utc(2026, 11, 16, 10, 10),
          },
        ),
        throwsStateError,
      );
      expect(capture.recorded, isEmpty);
      final row = await (db.select(db.focusSessionTasks)
            ..where((fst) => fst.taskId.equals(planned)))
          .getSingle();
      expect(row.batchId, isNull);
      expect(row.pinnedStartAt, isNull);
    });

    test('declineBatchSuggestion authors one field op per entry', () async {
      final first = await seedOutcome(id: 'dec-1', title: 'First');
      final second = await seedOutcome(id: 'dec-2', title: 'Second');
      final sessionId = await db.focusSessionDao.openSession(
          userId: _userId, taskIds: [first, second], now: _ts);
      capture.clear();
      await db.focusSessionDao.declineBatchSuggestion(
        sessionId: sessionId,
        taskIds: [first, second],
        declinedAt: DateTime.utc(2026, 11, 16, 9, 5, 0, 250),
      );
      final ops = capture.forCollection(focusSessionTasksCollection);
      expect(ops, hasLength(2));
      for (final op in ops) {
        expect(op.fields, {
          'batch_suggestion_declined_at': '2026-11-16T09:05:00.250Z',
        });
      }
    });

    test('setPinnedStart on a batch member also clears its batch', () async {
      final first = await seedOutcome(id: 'mv-1', title: 'First');
      final second = await seedOutcome(id: 'mv-2', title: 'Second');
      final sessionId = await db.focusSessionDao.openSession(
          userId: _userId, taskIds: [first, second], now: _ts);
      await db.focusSessionDao.acceptBatch(
        sessionId: sessionId,
        batchId: 'batch-x',
        startByTaskId: {
          first: DateTime.utc(2026, 11, 16, 10),
          second: DateTime.utc(2026, 11, 16, 10, 10),
        },
      );
      capture.clear();
      await db.focusSessionDao.setPinnedStart(
        sessionId: sessionId,
        taskId: second,
        pinnedStartAt: null,
      );
      expect(only(focusSessionTasksCollection).fields,
          {'pinned_start_at': null, 'batch_id': null});
      final rows = await (db.select(db.focusSessionTasks)
            ..orderBy([(fst) => OrderingTerm(expression: fst.position)]))
          .get();
      expect(rows.map((r) => r.batchId), ['batch-x', null]);
    });

    test('setCurrentTask moves the pointer and opens a log', () async {
      final outcome = await seedOutcome();
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: [outcome], now: _ts);
      capture.clear();
      await db.focusSessionDao
          .setCurrentTask(sessionId: sessionId, taskId: outcome, now: _ts);
      expect(only(focusSessionsCollection).fields['current_task_id'], outcome);
      expect(only(timeLogsCollection).fields['focus_session_id'], sessionId);
    });

    test('reviewAndCloseSession fans out across both Disposition homes',
        () async {
      final planned = await seedOutcome(id: 'planned-1', title: 'Planned');
      await db.todoDao
          .insertOutcome(id: 'offplan-1', title: 'Off-Plan', userId: _userId, now: _ts);
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: [planned], now: _ts);
      await db.focusSessionDao
          .setCurrentTask(sessionId: sessionId, taskId: 'offplan-1', now: _ts);
      capture.clear();

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: {planned: 'rollover', 'offplan-1': 'maybe'},
        now: _ts,
      );
      final byKey = {
        for (final op in capture.recorded) '${op.collection}/${op.entityId}': op,
      };
      expect(
        byKey['$focusSessionTasksCollection/'
                '${focusSessionTaskIdFor(sessionId, planned)}']!
            .fields['disposition'],
        'rollover',
      );
      expect(
        byKey['$focusSessionDispositionsCollection/'
                '${focusSessionDispositionIdFor(sessionId, 'offplan-1')}']!
            .fields['disposition'],
        'maybe',
      );
      expect(byKey['$todosCollection/offplan-1']!.fields['intent'], 'maybe');
      expect(byKey['$focusSessionsCollection/$sessionId']!.fields['ended_at'],
          isNotNull);
    });

    test('a deferred time rides the same close as its Disposition', () async {
      final outcome =
          await seedOutcome(id: 'deferred-1', title: 'Deferred');
      await db.actionDao.setCurrentAction(outcome, 'Draft', now: _ts);
      final actionId = only(actionsCollection).entityId;
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: [outcome], now: _ts);
      capture.clear();

      final time = TimeContext.create(days: {4})!;
      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: {outcome: 'leave'},
        deferredTimes: {
          outcome: (actionId: actionId, time: OneTimeDraft(time)),
        },
        now: _ts,
      );

      final op = only(actionsCollection);
      expect(op.fields['time_context'], time.encode());
      expect(op.fields['time_window_id'], isNull);
      expect(op.fields.containsKey('updated_at'), isTrue);
    });

    test('a deferred Outcome comes back to Next on the same close', () async {
      final outcome =
          await seedOutcome(id: 'deferred-maybe-1', title: 'Deferred');
      await db.actionDao.setCurrentAction(outcome, 'Draft', now: _ts);
      // The Outcome was left on Someday/Maybe and put on the Plan by hand.
      await db.todoDao.deferTaskToMaybe(outcome, now: _ts);
      final actionId = only(actionsCollection).entityId;
      final sessionId = await db.focusSessionDao
          .openSession(userId: _userId, taskIds: [outcome], now: _ts);
      capture.clear();

      final time = TimeContext.create(days: {4})!;
      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: {outcome: 'leave'},
        deferredTimes: {
          outcome: (actionId: actionId, time: OneTimeDraft(time)),
        },
        now: _ts,
      );

      // The Intent rides the close with the time: the Outcome comes back to
      // Next, so another device is told it came back.
      final byKey = {
        for (final op in capture.recorded) '${op.collection}/${op.entityId}': op,
      };
      final intentOp = byKey['$todosCollection/$outcome']!;
      expect(intentOp.fields['intent'], 'next');
      expect(intentOp.fields['last_clarified_at'], isNotNull);
    });
  });

  group('time_log_dao and user_preferences_dao', () {
    test('openLog asserts the stint; closeLog writes ended_at', () async {
      final outcome = await seedOutcome();
      await db.timeLogDao.openLog(taskId: outcome, userId: _userId, now: _ts);
      final opened = only(timeLogsCollection);
      expect(opened.fields.keys.toSet(),
          collectionCodecs[timeLogsCollection]!.columns.keys.toSet());
      capture.clear();
      await db.timeLogDao.closeLog(taskId: outcome, now: _ts);
      expect(only(timeLogsCollection).fields, {'ended_at': _ts.toIso8601String()});
    });

    test('user preferences ride the KV entity-id policy', () async {
      await db.userPreferencesDao.set(_userId, 'theme', '"dark"');
      final op = only('user_preferences');
      expect(
        op.entityId,
        preferenceEntityId(userPreferencesWorkspaceId(_userId), 'theme'),
      );
      expect(op.fields['key'], 'theme');
      expect(op.fields['value'], '"dark"');
      // The local row is minted under the same id, so local state and the log
      // address one entity without waiting for the projector to realign it.
      final rows =
          await db.customSelect('SELECT id FROM user_preferences').get();
      expect(rows.single.read<String>('id'), op.entityId);
    });

    test('the update branch keeps row and op on one id', () async {
      // The invariant that makes the derived id the *only* id in circulation,
      // and so makes the "existing row holds a different id" divergence
      // unreachable rather than merely unlikely (issue #600). Both writers
      // derive: this DAO on INSERT, and `initial_upload_plan` when it authors a
      // pre-existing row. The projector's realignment — locating by
      // (user_id, key) and rewriting `id` — is what still catches a row some
      // *other* build minted at random; it is not what this store relies on.
      await db.userPreferencesDao.set(_userId, 'theme', '"dark"');
      capture.clear();
      await db.userPreferencesDao.set(_userId, 'theme', '"light"');

      final derived =
          preferenceEntityId(userPreferencesWorkspaceId(_userId), 'theme');
      final rows =
          await db.customSelect('SELECT id, value FROM user_preferences').get();
      expect(rows, hasLength(1), reason: 'UNIQUE(user_id, key) upsert');
      expect(rows.single.read<String>('id'), derived);
      expect(rows.single.read<String>('value'), '"light"');
      final ops = capture.forCollection(userPreferencesCollection);
      expect(ops, hasLength(1),
          reason: 'the update authors exactly one op, not none');
      expect(ops.single.entityId, derived,
          reason: 'the op names the entity the row is');
    });

    test('a captured value write always names its key', () async {
      // Protocol obligation, not a convenience: the key selects which merge
      // strategy arbitrates `value` (ADR-0033), and the receive path refuses a
      // value write that does not carry it. Both DAO branches are exercised —
      // the INSERT and the UPDATE — because either could drop the field.
      await db.userPreferencesDao.set(_userId, 'theme', '"dark"');
      await db.userPreferencesDao.set(_userId, 'theme', '"light"');
      final valueWrites = capture.recorded
          .where((op) =>
              op.collection == 'user_preferences' &&
              op.fields.containsKey('value'))
          .toList();
      expect(valueWrites, hasLength(2));
      for (final op in valueWrites) {
        expect(op.fields['key'], isA<String>(),
            reason: 'value write on ${op.entityId} carries no string key');
      }
    });

    test('clearing a snooze is a deletion that names its setting', () async {
      const key = 'planning_notification_snoozed_until';
      await db.userPreferencesDao.set(_userId, key, '"2027-06-01T18:00:00.000Z"');
      capture.clear();
      await db.userPreferencesDao.set(_userId, key, null);

      final op = only(userPreferencesCollection);
      expect(op.tombstone, isTrue);
      expect(op.fields.keys, unorderedEquals(['user_id', 'key', 'updated_at']));
      expect(op.fields['key'], key);
    });

    test('clearing any other setting still writes a null value', () async {
      await db.userPreferencesDao.set(_userId, 'theme', '"dark"');
      capture.clear();
      await db.userPreferencesDao.set(_userId, 'theme', null);

      final op = only(userPreferencesCollection);
      expect(op.tombstone, isFalse);
      expect(op.fields, containsPair('value', null));
    });
  });

  group('the seam itself', () {
    test('a rolled-back transaction authors nothing', () async {
      await expectLater(
        db.capturing(() => db.transaction(() async {
              db.opCapture.write(
                collection: todosCollection,
                entityId: 'never',
                fields: const {'title': 'never'},
              );
              throw StateError('rolled back');
            })),
        throwsStateError,
      );
      expect(capture.recorded, isEmpty);
    });

    // --- attribution under overlap (#562) -----------------------------------
    //
    // `capturing` opens its scope as its first *synchronous* statement, while
    // its body cannot run until drift's `transaction` has awaited `ensureOpen`.
    // So two un-awaited `capturing` calls **always** both open their scope
    // before either body runs — the production UI issues exactly that shape
    // (`clarify_card.dart` fires un-awaited top-level domain writes, so two
    // quick taps produce it). Attribution therefore cannot be "the scope begun
    // most recently"; it is the scope of the execution context that described
    // the effect.

    test('an op is emitted by the commit of the scope that described it',
        () async {
      final labelling = _CommitLabellingCapture();
      final overlapDb =
          GtdDatabase(NativeDatabase.memory(), opCapture: labelling);
      addTearDown(overlapDb.close);

      final a = overlapDb.capturing(() => overlapDb.todoDao
          .insertOutcome(id: 'overlap-a', title: 'A', userId: _userId, now: _ts));
      final b = overlapDb.capturing(() => overlapDb.todoDao
          .insertOutcome(id: 'overlap-b', title: 'B', userId: _userId, now: _ts));
      await a;
      await b;

      // The overlap precondition, asserted rather than assumed: were drift ever
      // to stop serialising transactions, this case would pass vacuously.
      expect(labelling.openedOver['S2'], ['S1'],
          reason: "B's scope opened while A's was still open — "
              'no overlap, no test');
      // Attribution is read off the commit that flushed each op, not off
      // emission order: a seam emitting the right ops under the wrong commit is
      // the defect, and an order-only assertion would pass on it.
      expect(labelling.emittedUnder, [
        '$todosCollection/overlap-a@S1',
        '$todosCollection/overlap-b@S2',
      ]);
    });

    test('a nested scope under an overlap emits at its own parent\'s commit',
        () async {
      final labelling = _CommitLabellingCapture();
      final overlapDb =
          GtdDatabase(NativeDatabase.memory(), opCapture: labelling);
      addTearDown(overlapDb.close);

      final a = overlapDb.capturing(() async {
        await overlapDb.todoDao
            .insertOutcome(id: 'nest-a', title: 'A', userId: _userId, now: _ts);
        await overlapDb.captureDao.insertCapture(
          CapturesCompanion(
            id: const Value('nest-cap'),
            title: const Value('also A'),
            userId: const Value(_userId),
            createdAt: Value(_ts),
            updatedAt: Value(_ts),
          ),
        );
      });
      final b = overlapDb.capturing(() => overlapDb.todoDao
          .insertOutcome(id: 'nest-b', title: 'B', userId: _userId, now: _ts));
      await a;
      await b;

      // Both of A's nested DAO scopes belong to A, even though B's scope was
      // open the whole time they were.
      expect(labelling.emittedUnder, [
        '$todosCollection/nest-a@S1',
        '$capturesCollection/nest-cap@S1',
        '$todosCollection/nest-b@S2',
      ]);
    });

    // The phantom direction, through the real DAOs: an op asserting a row this
    // store never kept, signed under the other scope's commit.
    test('an overlapping rollback authors nothing, and the committing scope '
        'authors only its own', () async {
      final rolledBack = db.capturing(() async {
        await db.todoDao.insertOutcome(
            id: 'phantom-a', title: 'never kept', userId: _userId, now: _ts);
        throw StateError('rolled back');
      });
      final committed = db.capturing(() => db.todoDao
          .insertOutcome(id: 'kept-b', title: 'kept', userId: _userId, now: _ts));
      await expectLater(rolledBack, throwsStateError);
      await committed;

      expect(await db.todoDao.getTodo('phantom-a'), isNull,
          reason: 'the rolled-back write kept no row');
      expect(await db.todoDao.getTodo('kept-b'), isNotNull);
      expect(capture.keys, ['$todosCollection/kept-b'],
          reason: 'a rolled-back write must never be signed under another '
              "scope's commit");
    });

    // The loss direction, and the severe one: the row commits, the *other*
    // scope rolls back, and `rollbackScope` clears its buffer — taking the
    // committed scope's op with it. A committed local row with no op, for ever.
    test('a committed scope keeps its op when an overlapping scope rolls back',
        () async {
      final committed = db.capturing(() => db.todoDao.insertOutcome(
          id: 'committed-a', title: 'kept', userId: _userId, now: _ts));
      // Attached before either is awaited: the rolled-back call can reject while
      // the committed one is still in flight, and an unobserved rejection would
      // surface as an unhandled error rather than as this assertion.
      final refused = expectLater(
        db.capturing(() async => throw StateError('rolled back')),
        throwsStateError,
      );
      await committed;
      await refused;

      expect(await db.todoDao.getTodo('committed-a'), isNotNull,
          reason: 'the row committed');
      expect(capture.keys, ['$todosCollection/committed-a'],
          reason: 'a committed write can never lose its op');
    });

    test('an overlapping rollback discards only its own scope', () async {
      // `capturing` awaits its own body, but nothing stops two un-awaited
      // callers overlapping. Under a stack of marks, A's rollback popped *B's*
      // mark: A's rolled-back write stayed in the buffer and B's commit signed
      // it. Token-bound scopes make that unrepresentable, and the ambient scope
      // each write is described in is what says whose write it was.
      final scopeA = capture.beginScope();
      final scopeB = capture.beginScope();
      await capture.runInScope(scopeA, () async {
        capture.write(
          collection: todosCollection,
          entityId: 'rolled-back',
          fields: const {'title': 'never signed'},
        );
      });
      await capture.runInScope(scopeB, () async {
        capture.write(
          collection: todosCollection,
          entityId: 'committed-before',
          fields: const {'title': 'survives'},
        );
      });
      capture.rollbackScope(scopeA);
      await capture.runInScope(scopeB, () async {
        capture.write(
          collection: todosCollection,
          entityId: 'committed-after',
          fields: const {'title': 'also survives'},
        );
      });
      await capture.commitScope(scopeB);

      expect(capture.keys, [
        '$todosCollection/committed-before',
        '$todosCollection/committed-after',
      ]);
    });

    test('a nested scope merges into its parent rather than emitting', () async {
      // Opened the way `capturing` opens one: the inner `beginScope` happens
      // inside the outer scope's zone, which is what makes it the outer's child.
      final outer = capture.beginScope();
      await capture.runInScope(outer, () async {
        capture.write(
          collection: todosCollection,
          entityId: 'o1',
          fields: const {'title': 'from the parent'},
        );
        final inner = capture.beginScope();
        await capture.runInScope(inner, () async {
          capture.write(
            collection: todosCollection,
            entityId: 'o1',
            fields: const {'notes': 'from the child'},
          );
        });
        await capture.commitScope(inner);
        expect(capture.recorded, isEmpty, reason: 'only the outermost emits');
      });

      await capture.commitScope(outer);
      expect(capture.keys, ['$todosCollection/o1']);
      expect(only(todosCollection).fields,
          {'title': 'from the parent', 'notes': 'from the child'});
    });

    test('two overlapping top-level scopes each emit their own writes',
        () async {
      // The same defect at its smallest — no drift, no DAOs, no timing. Both
      // scopes are open before either write is described, so "the scope begun
      // most recently" files A's write into B.
      final scopeA = capture.beginScope();
      final scopeB = capture.beginScope();
      await capture.runInScope(scopeA, () async {
        capture.write(
          collection: todosCollection,
          entityId: 'from-a',
          fields: const {'title': 'A'},
        );
      });
      await capture.runInScope(scopeB, () async {
        capture.write(
          collection: todosCollection,
          entityId: 'from-b',
          fields: const {'title': 'B'},
        );
      });

      await capture.commitScope(scopeA);
      expect(capture.keys, ['$todosCollection/from-a'],
          reason: "A's commit emits A's write, and only A's");
      await capture.commitScope(scopeB);
      expect(capture.keys,
          ['$todosCollection/from-a', '$todosCollection/from-b']);
    });

    test('a described effect with no live scope is refused, never dropped',
        () async {
      // Fail closed. A dropped op leaves a committed row nothing will ever
      // author — invisible and unrecoverable — so the seam throws at the call
      // site that caused it instead.
      expect(
        () => capture.write(
          collection: todosCollection,
          entityId: 'unscoped',
          fields: const {'title': 'nowhere to file this'},
        ),
        throwsStateError,
      );
      expect(
        () => capture.tombstone(
            collection: todosCollection, entityId: 'unscoped'),
        throwsStateError,
      );
      expect(capture.recorded, isEmpty);
    });

    test('a described effect in a closed scope is refused, not refiled',
        () async {
      final scope = capture.beginScope();
      await capture.commitScope(scope);
      await capture.runInScope(scope, () async {
        expect(
          () => capture.write(
            collection: todosCollection,
            entityId: 'too-late',
            fields: const {'title': 'after the commit'},
          ),
          throwsStateError,
        );
      });
      expect(capture.recorded, isEmpty);
    });

    test('uncapturedTransaction masks the enclosing scope rather than filing '
        'into it', () async {
      await db.capturing(() async {
        capture.write(
          collection: todosCollection,
          entityId: 'in-scope',
          fields: const {'title': 'filed'},
        );
        // The projector is the only production caller and describes no effects;
        // the mask is what makes "authors nothing" enforced rather than
        // incidental, so one that tried would be refused rather than absorbed by
        // the enclosing scope.
        await expectLater(
          db.uncapturedTransaction(() async {
            capture.write(
              collection: todosCollection,
              entityId: 'leaked',
              fields: const {'title': 'never'},
            );
          }),
          throwsStateError,
        );
      });
      expect(capture.keys, ['$todosCollection/in-scope']);
    });

    test('the no-op seam records nothing and throws nothing, in or out of a '
        'scope', () async {
      const noop = NoopDomainOpCapture();
      noop.write(
        collection: todosCollection,
        entityId: 'ignored',
        fields: const {'title': 'ignored'},
      );
      noop.tombstone(collection: todosCollection, entityId: 'ignored');
      final scope = noop.beginScope();
      await noop.runInScope(scope, () async {
        noop.write(
          collection: todosCollection,
          entityId: 'ignored',
          fields: const {'title': 'still ignored'},
        );
      });
      await noop.commitScope(scope);
      // Nothing to assert about but the absence of an exception: the no-op reads
      // no zone and keeps no buffer, so "authors nothing" is structural. A
      // GtdDatabase on it still writes rows.
      final plainDb = GtdDatabase(NativeDatabase.memory());
      addTearDown(plainDb.close);
      await plainDb.todoDao
          .insertOutcome(id: 'o1', title: 'Ship it', userId: _userId, now: _ts);
      expect(await plainDb.todoDao.getTodo('o1'), isNotNull);
    });

    test('several writes to one entity in one transaction coalesce to one op',
        () async {
      final id = await seedOutcome();
      // applyRouting writes `todos` for the routing and again for the Action
      // stamp, inside one transaction.
      await db.todoDao.applyRouting(
        id,
        to: RoutingKind.nextAction,
        actionText: 'Draft',
        now: _ts,
      );
      expect(capture.forCollection(todosCollection), hasLength(1));
      expect(only(todosCollection).fields['intent'], 'next');
      expect(only(todosCollection).fields.containsKey('last_clarified_at'), isTrue);
    });

    // T1 — the AC. A capturing body composing several capturing DAO writes and
    // then throwing must leave both the tables and the op log empty. Red under
    // the pre-fix seam, where each DAO's inner transaction auto-commits its rows
    // before the outer scope rolls its ops back: the rows survive, so the op log
    // asserts a write the store never kept the other half of.
    test('a rolled-back multi-DAO composition writes no row and authors no op',
        () async {
      await expectLater(
        db.capturing(() async {
          await db.captureDao.insertCapture(
            CapturesCompanion(
              id: const Value('cap-1'),
              title: const Value('Buy milk'),
              userId: const Value(_userId),
              createdAt: Value(_ts),
              updatedAt: Value(_ts),
            ),
          );
          await db.captureDao.assignTagHint('cap-1', 'tag-1', _userId);
          throw StateError('rolled back after both writes committed');
        }),
        throwsStateError,
      );
      expect(capture.recorded, isEmpty,
          reason: 'a rolled-back write must never be signed and queued');
      expect(await db.select(db.captures).get(), isEmpty,
          reason: 'the outer rollback must undo the DAO writes too');
      expect(await db.select(db.captureTags).get(), isEmpty);
    });

    // T2 — the commit direction. The same composition committing: every row is
    // durable and every entity's op is emitted exactly once, coalesced per
    // entity, in write order. Guards the reverse hazard — a committed write that
    // lost its op.
    test('a committed multi-DAO composition writes every row and one op per '
        'entity in write order', () async {
      await db.capturing(() async {
        await db.captureDao.insertCapture(
          CapturesCompanion(
            id: const Value('cap-1'),
            title: const Value('Buy milk'),
            userId: const Value(_userId),
            createdAt: Value(_ts),
            updatedAt: Value(_ts),
          ),
        );
        await db.captureDao.assignTagHint('cap-1', 'tag-1', _userId);
      });
      expect(await db.select(db.captures).get(), hasLength(1));
      expect(await db.select(db.captureTags).get(), hasLength(1));
      expect(capture.keys, [
        '$capturesCollection/cap-1',
        '$captureTagsCollection/${captureTagIdFor('cap-1', 'tag-1')}',
      ]);
    });

    // T3 — the guard. A bare `transaction` outside a capturing zone is refused
    // before any write lands; the named escape hatch runs and authors nothing.
    test('a bare transaction outside a capturing zone is refused before any '
        'write', () async {
      expect(
        () => db.transaction(() async {
          await db.into(db.captures).insert(
                CapturesCompanion(
                  id: const Value('cap-1'),
                  title: const Value('never'),
                  userId: const Value(_userId),
                  createdAt: Value(_ts),
                  updatedAt: Value(_ts),
                ),
              );
        }),
        throwsStateError,
      );
      expect(await db.select(db.captures).get(), isEmpty);
    });

    test('uncapturedTransaction runs the write and authors nothing', () async {
      await db.uncapturedTransaction(() async {
        await db.into(db.captures).insert(
              CapturesCompanion(
                id: const Value('cap-1'),
                title: const Value('projected'),
                userId: const Value(_userId),
                createdAt: Value(_ts),
                updatedAt: Value(_ts),
              ),
            );
      });
      expect(await db.select(db.captures).get(), hasLength(1));
      expect(capture.recorded, isEmpty,
          reason: 'the escape hatch is for writes that must never author ops');
    });
  });
}

/// A recording seam that labels every emitted op with the **commit that flushed
/// it**, and records which scopes were already open when each one began.
///
/// Both are needed to state attribution as a property rather than as an outcome.
/// Emission order alone cannot distinguish "each scope emitted its own op" from
/// "one scope emitted both, in the same order" — which is exactly the #562
/// defect — and without the overlap record a case could pass by never having
/// overlapped at all.
class _CommitLabellingCapture extends BufferedDomainOpCapture {
  final Map<CaptureScope, String> _labels = <CaptureScope, String>{};
  final List<CaptureScope> _live = <CaptureScope>[];

  /// Per scope label, the labels of the scopes already open when it began.
  final Map<String, List<String>> openedOver = <String, List<String>>{};

  /// `collection/entityId@label` per emitted op, in emission order.
  final List<String> emittedUnder = <String>[];

  /// Where the label of the commit currently flushing rides. Per seam instance
  /// and per commit, for the same reason the live scope itself rides a zone
  /// rather than a field: a shared field would let one commit's `emit` read a
  /// later commit's label, so the oracle could report a false pass or a false
  /// failure on the very interleaving it exists to detect.
  final Object _committingKey = Object();

  String get _committing =>
      Zone.current[_committingKey] as String? ?? 'no commit';

  @override
  CaptureScope beginScope() {
    final scope = super.beginScope();
    final label = 'S${_labels.length + 1}';
    _labels[scope] = label;
    openedOver[label] = [for (final open in _live) _labels[open]!];
    _live.add(scope);
    return scope;
  }

  @override
  Future<void> commitScope(CaptureScope scope) async {
    _live.remove(scope);
    await runZoned(
      () => super.commitScope(scope),
      zoneValues: {_committingKey: _labels[scope]},
    );
  }

  @override
  void rollbackScope(CaptureScope scope) {
    _live.remove(scope);
    super.rollbackScope(scope);
  }

  @override
  Future<void> emit(CapturedOp op) async =>
      emittedUnder.add('${op.collection}/${op.entityId}@$_committing');
}
