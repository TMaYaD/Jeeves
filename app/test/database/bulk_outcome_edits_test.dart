/// Bulk writes behind the list multi-select: one transaction per action, the
/// subject-deleted skip inside it, and Organising never touching `todos`.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/tag_dao.dart' show todoTagIdFor;
import 'package:jeeves/database/daos/todo_dao.dart'
    show
        FollowUpDateNotApplicableException,
        StaleFollowUpActionException,
        StaleFollowUpDateException,
        StalePersonSelectionException,
        UnmentionedTimeWindowException;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/follow_up_change.dart';
import 'package:jeeves/models/organising_outcome.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/models/shown_follow_up.dart';
import 'package:jeeves/models/sublist_choice.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';

import '../test_helpers.dart';

const _userId = 'test-user';
final _seedTs = DateTime.utc(2026, 7, 28, 9);
final _bulkTs = DateTime.utc(2026, 7, 29, 9);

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

  Future<void> seed(Iterable<String> ids) async {
    for (final id in ids) {
      await db.todoDao
          .insertOutcome(id: id, title: id, userId: _userId, now: _seedTs);
    }
    capture.clear();
  }

  Future<Todo> row(String id) =>
      (db.select(db.todos)..where((t) => t.id.equals(id))).getSingle();

  Future<Set<String>> tagIdsOf(String todoId) async {
    final rows = await (db.select(db.todoTags)
          ..where((tt) => tt.todoId.equals(todoId)))
        .get();
    return {for (final r in rows) r.tagId};
  }

  group('Organising batches (TagDao)', () {
    test('assignTagToOutcomes lands on every present id and skips an absent one',
        () async {
      await seed(['a', 'b']);
      final tag = await db.tagDao.findOrCreateTag('home', 'context', _userId);
      capture.clear();

      final written =
          await db.tagDao.assignTagToOutcomes({'a', 'b', 'gone'}, tag, _userId);

      expect(written, {'a', 'b'});
      expect(await tagIdsOf('a'), {tag});
      expect(await tagIdsOf('b'), {tag});
      expect(await tagIdsOf('gone'), isEmpty);
      expect(capture.recorded.map((o) => o.collection).toSet(),
          {todoTagsCollection});
      expect(capture.forCollection(todoTagsCollection), hasLength(2));
    });

    test('Project and Tag batches leave todos untouched', () async {
      await seed(['a', 'b']);
      final before = await row('a');
      final tag = await db.tagDao.findOrCreateTag('home', 'context', _userId);
      final project = await db.tagDao.findOrCreateTag('P', 'project', _userId);

      await db.tagDao.assignTagToOutcomes({'a', 'b'}, tag, _userId);
      await db.tagDao.setProjectForOutcomes({'a', 'b'}, project, _userId);

      final after = await row('a');
      expect(after.lastClarifiedAt, before.lastClarifiedAt);
      expect(after.updatedAt, before.updatedAt);
      expect(capture.forCollection(todosCollection), isEmpty);
    });

    test('setProjectForOutcomes replaces the old Project with a tombstone',
        () async {
      await seed(['a', 'b']);
      final first = await db.tagDao.findOrCreateTag('P1', 'project', _userId);
      final second = await db.tagDao.findOrCreateTag('P2', 'project', _userId);
      await db.tagDao.enforceSingleProject('a', _userId, first);
      capture.clear();

      final written =
          await db.tagDao.setProjectForOutcomes({'a', 'b', 'gone'}, second, _userId);

      expect(written.written, {'a', 'b'});
      expect(written.outcome, OrganisingOutcome.organised);
      expect(await tagIdsOf('a'), {second});
      expect(await tagIdsOf('b'), {second});
      final byId = {
        for (final op in capture.forCollection(todoTagsCollection))
          op.entityId: op.tombstone,
      };
      expect(byId[todoTagIdFor('a', first)], isTrue);
      expect(byId[todoTagIdFor('a', second)], isFalse);
      expect(byId[todoTagIdFor('b', second)], isFalse);
      expect(byId.containsKey(todoTagIdFor('gone', second)), isFalse);
    });

    test('setProjectForOutcomes writes nothing when the Project is gone',
        () async {
      await seed(['a']);
      final written =
          await db.tagDao.setProjectForOutcomes({'a'}, 'no-such-tag', _userId);
      expect(written.written, isEmpty);
      expect(written.outcome, OrganisingOutcome.destinationGone,
          reason: 'the write says the Folder has gone');
      expect(capture.recorded, isEmpty);
    });

    test('removeTagFromOutcomes tombstones only junctions that were held',
        () async {
      await seed(['a', 'b']);
      final tag = await db.tagDao.findOrCreateTag('home', 'context', _userId);
      await db.tagDao.assignTag('a', tag, _userId);
      capture.clear();

      final removed =
          await db.tagDao.removeTagFromOutcomes({'a', 'b'}, tag);

      expect(removed, {'a'});
      expect(await tagIdsOf('a'), isEmpty);
      final ops = capture.forCollection(todoTagsCollection);
      expect(ops, hasLength(1));
      expect(ops.single.entityId, todoTagIdFor('a', tag));
      expect(ops.single.tombstone, isTrue);
    });

    test('removeTagFromOutcomes leaves a dangling junction of an absent Outcome',
        () async {
      await seed(['a']);
      final tag = await db.tagDao.findOrCreateTag('home', 'context', _userId);
      await db.into(db.todoTags).insert(TodoTagsCompanion(
            id: Value(todoTagIdFor('gone', tag)),
            todoId: const Value('gone'),
            tagId: Value(tag),
            userId: const Value(_userId),
          ));
      capture.clear();

      final removed =
          await db.tagDao.removeTagFromOutcomes({'a', 'gone'}, tag);

      expect(removed, isEmpty);
      expect(await tagIdsOf('gone'), {tag});
      expect(capture.recorded, isEmpty);
    });

    test('person and project tags are refused by the Tag batches', () async {
      await seed(['a']);
      final person = await db.tagDao.findOrCreateTag('Sam', 'person', _userId);
      final project = await db.tagDao.findOrCreateTag('P', 'project', _userId);
      for (final id in [person, project]) {
        expect(() => db.tagDao.assignTagToOutcomes({'a'}, id, _userId),
            throwsArgumentError);
        expect(() => db.tagDao.removeTagFromOutcomes({'a'}, id),
            throwsArgumentError);
      }
      expect(await tagIdsOf('a'), isEmpty);
    });
  });

  group('a sync landing before the bulk write', () {
    // The page reads the list, a peer changes an Outcome, and only then does
    // the write happen. The write decides on the Outcome's state at that
    // moment, so the closed one is left alone.

    test('a completed Outcome is not linked by the Tag batch', () async {
      await seed(['a', 'b']);
      final tag = await db.tagDao.findOrCreateTag('home', 'context', _userId);
      // The page read the list before the sync landed: `a` was eligible.
      expect(await db.todoDao.openOutcomeIds({'a', 'b'}), {'a', 'b'});

      await db.uncapturedTransaction(() => db.customStatement(
          "UPDATE todos SET done_at = '2026-07-29T08:00:00.000Z' WHERE id = 'a'"));
      capture.clear();

      final written = await db.tagDao.assignTagToOutcomes({'a', 'b'}, tag, _userId);

      expect(written, {'b'});
      expect(await tagIdsOf('a'), isEmpty);
      expect(await tagIdsOf('b'), {tag});
      final ops = capture.forCollection(todoTagsCollection);
      expect(ops, hasLength(1));
      expect(ops.single.entityId, todoTagIdFor('b', tag));
    });

    test('a trashed Outcome is not linked by the Tag batch', () async {
      await seed(['a', 'b']);
      final tag = await db.tagDao.findOrCreateTag('home', 'context', _userId);
      expect(await db.todoDao.openOutcomeIds({'a', 'b'}), {'a', 'b'});

      await db.uncapturedTransaction(() => db.customStatement(
          "UPDATE todos SET intent = 'trash' WHERE id = 'a'"));
      capture.clear();

      final written = await db.tagDao.assignTagToOutcomes({'a', 'b'}, tag, _userId);

      expect(written, {'b'});
      expect(await tagIdsOf('a'), isEmpty);
      expect(await tagIdsOf('b'), {tag});
      expect(capture.forCollection(todoTagsCollection), hasLength(1));
    });

    for (final (closed, update) in [
      ('completed', "done_at = '2026-07-29T08:00:00.000Z'"),
      ('trashed', "intent = 'trash'"),
    ]) {
      test('a $closed Outcome keeps its Label in a bulk remove', () async {
        await seed(['a', 'b']);
        final tag = await db.tagDao.findOrCreateTag('home', 'context', _userId);
        await db.tagDao.assignTagToOutcomes({'a', 'b'}, tag, _userId);

        await db.uncapturedTransaction(() =>
            db.customStatement("UPDATE todos SET $update WHERE id = 'a'"));
        capture.clear();

        final removed =
            await db.tagDao.removeTagFromOutcomes({'a', 'b'}, tag);

        expect(removed, {'b'});
        expect(await tagIdsOf('a'), {tag});
        expect(await tagIdsOf('b'), isEmpty);
        final ops = capture.forCollection(todoTagsCollection);
        expect(ops, hasLength(1));
        expect(ops.single.entityId, todoTagIdFor('b', tag));
        expect(ops.single.tombstone, isTrue);
      });
    }

    test('a completed Outcome keeps its Folder and authors no op', () async {
      await seed(['a', 'b']);
      final first = await db.tagDao.findOrCreateTag('P1', 'project', _userId);
      final second = await db.tagDao.findOrCreateTag('P2', 'project', _userId);
      await db.tagDao.enforceSingleProject('a', _userId, first);
      expect(await db.todoDao.openOutcomeIds({'a', 'b'}), {'a', 'b'});

      await db.uncapturedTransaction(() => db.customStatement(
          "UPDATE todos SET done_at = '2026-07-29T08:00:00.000Z' WHERE id = 'a'"));
      capture.clear();

      final written =
          await db.tagDao.setProjectForOutcomes({'a', 'b'}, second, _userId);

      expect(written.written, {'b'});
      expect(written.outcome, OrganisingOutcome.organised);
      // The closed Outcome keeps the Folder it had: the write never touched it.
      expect(await tagIdsOf('a'), {first});
      expect(await tagIdsOf('b'), {second});
      final ops = capture.forCollection(todoTagsCollection);
      expect(ops, hasLength(1));
      expect(ops.single.entityId, todoTagIdFor('b', second));
      expect(ops.single.tombstone, isFalse);
    });

    test('an Outcome the sync put in the target is not linked again',
        () async {
      await seed(['a', 'b']);
      final tag = await db.tagDao.findOrCreateTag('home', 'context', _userId);
      expect(await db.todoDao.openOutcomeIds({'a', 'b'}), {'a', 'b'});

      await db.uncapturedTransaction(() => db.into(db.todoTags).insert(
          TodoTagsCompanion(
            id: Value(todoTagIdFor('a', tag)),
            todoId: const Value('a'),
            tagId: Value(tag),
            userId: const Value(_userId),
          )));
      capture.clear();

      final written = await db.tagDao.assignTagToOutcomes({'a', 'b'}, tag, _userId);

      expect(written, {'b'});
      expect(await tagIdsOf('a'), {tag});
      expect(await tagIdsOf('b'), {tag});
      final ops = capture.forCollection(todoTagsCollection);
      expect(ops, hasLength(1));
      expect(ops.single.entityId, todoTagIdFor('b', tag));
    });

    test('an Outcome the sync put in the target Folder is not written again',
        () async {
      await seed(['a', 'b']);
      final project = await db.tagDao.findOrCreateTag('P2', 'project', _userId);
      expect(await db.todoDao.openOutcomeIds({'a', 'b'}), {'a', 'b'});

      await db.uncapturedTransaction(() => db.into(db.todoTags).insert(
          TodoTagsCompanion(
            id: Value(todoTagIdFor('a', project)),
            todoId: const Value('a'),
            tagId: Value(project),
            userId: const Value(_userId),
          )));
      capture.clear();

      final written =
          await db.tagDao.setProjectForOutcomes({'a', 'b'}, project, _userId);

      expect(written.written, {'b'});
      expect(written.outcome, OrganisingOutcome.organised);
      expect(await tagIdsOf('a'), {project});
      expect(await tagIdsOf('b'), {project});
      final ops = capture.forCollection(todoTagsCollection);
      expect(ops, hasLength(1));
      expect(ops.single.entityId, todoTagIdFor('b', project));
    });
  });

  group('applyRoutingToOutcomes', () {
    test('each destination equals applyRouting for the same Outcome', () async {
      for (final to in [
        RoutingKind.nextAction,
        RoutingKind.maybe,
        RoutingKind.done,
        RoutingKind.trash,
      ]) {
        await seed(['bulk', 'single']);
        final landed = await db.todoDao.applyRoutingToOutcomes({'bulk'},
            to: to, personTagIds: to == RoutingKind.nextAction ? {} : null,
            userId: _userId, now: _bulkTs);
        await db.todoDao.applyRouting('single',
            to: to, personTagIds: to == RoutingKind.nextAction ? {} : null,
            userId: _userId, now: _bulkTs);
        expect(landed, {'bulk'});
        final bulk = await row('bulk');
        final single = await row('single');
        expect(bulk.intent, single.intent, reason: '$to');
        expect(bulk.doneAt, single.doneAt, reason: '$to');
        expect(bulk.lastClarifiedAt, _bulkTs, reason: '$to');
        await db.todoDao.deleteOutcome('bulk');
        await db.todoDao.deleteOutcome('single');
      }
    });

    test('authors one todos op per landed Outcome and skips an absent id',
        () async {
      await seed(['a', 'b']);
      final landed = await db.todoDao.applyRoutingToOutcomes({'a', 'b', 'gone'},
          to: RoutingKind.maybe, now: _bulkTs);
      expect(landed, {'a', 'b'});
      expect(
          {for (final op in capture.forCollection(todosCollection)) op.entityId},
          {'a', 'b'});
      expect(capture.forCollection(todosCollection), hasLength(2));
      expect((await row('a')).intent, 'maybe');
    });

    test('Waiting For replaces the person set; Next clears it with tombstones',
        () async {
      await seed(['a']);
      final sam = await db.tagDao.findOrCreateTag('Sam', 'person', _userId);
      final kim = await db.tagDao.findOrCreateTag('Kim', 'person', _userId);
      await db.tagDao.assignTag('a', sam, _userId);
      capture.clear();

      await db.todoDao.applyRoutingToOutcomes({'a'},
          to: RoutingKind.waitingFor,
          personTagIds: {kim},
          userId: _userId,
          now: _bulkTs);
      expect(await tagIdsOf('a'), {kim});

      capture.clear();
      await db.todoDao.applyRoutingToOutcomes({'a'},
          to: RoutingKind.nextAction,
          personTagIds: {},
          userId: _userId,
          now: _bulkTs);
      expect(await tagIdsOf('a'), isEmpty);
      final tomb = capture.forCollection(todoTagsCollection).single;
      expect(tomb.tombstone, isTrue);
      expect(tomb.entityId, todoTagIdFor('a', kim));
    });

    test('a deleted Person refuses the whole Waiting For batch', () async {
      await seed(['a', 'b']);
      final sam = await db.tagDao.findOrCreateTag('Sam', 'person', _userId);
      final kim = await db.tagDao.findOrCreateTag('Kim', 'person', _userId);
      await db.tagDao.assignTag('a', sam, _userId);
      await db.tagDao.deleteTag(kim);
      capture.clear();
      final before = await row('a');

      await expectLater(
        db.todoDao.applyRoutingToOutcomes({'a', 'b'},
            to: RoutingKind.waitingFor,
            personTagIds: {kim},
            userId: _userId,
            now: _bulkTs),
        throwsA(isA<StalePersonSelectionException>()),
      );

      expect(await tagIdsOf('a'), {sam});
      expect((await row('a')).intent, before.intent);
      expect((await row('a')).lastClarifiedAt, before.lastClarifiedAt);
      expect(capture.recorded, isEmpty);
    });

    test('a batch whose Outcomes are all gone is not refused for its Person',
        () async {
      final kim = await db.tagDao.findOrCreateTag('Kim', 'person', _userId);
      await db.tagDao.deleteTag(kim);
      capture.clear();

      final landed = await db.todoDao.applyRoutingToOutcomes({'gone'},
          to: RoutingKind.waitingFor,
          personTagIds: {kim},
          userId: _userId,
          now: _bulkTs);

      expect(landed, isEmpty,
          reason: 'a batch with nothing left to route writes nothing');
      expect(capture.recorded, isEmpty);
    });

    test('a selection too large for one statement still routes what is there',
        () async {
      // SQLite refuses a statement that binds more variables than its ceiling,
      // so the presence check cannot bind a whole large selection at once.
      await seed(['present']);
      final sam = await db.tagDao.findOrCreateTag('Sam', 'person', _userId);
      capture.clear();
      final ids = {
        for (var i = 0; i < 40000; i++) 'gone-$i',
        'present',
      };

      final landed = await db.todoDao.applyRoutingToOutcomes(ids,
          to: RoutingKind.waitingFor,
          personTagIds: {sam},
          userId: _userId,
          now: _bulkTs);

      expect(landed, {'present'});
      expect(await tagIdsOf('present'), {sam});
      expect(capture.recorded, isNotEmpty,
          reason: 'the Outcome that was there is routed');
    });

    test('a failure part-way rolls the whole batch back and authors no ops',
        () async {
      await seed(['a', 'b']);
      final sam = await db.tagDao.findOrCreateTag('Sam', 'person', _userId);
      capture.clear();
      final before = await row('a');

      await expectLater(
        db.todoDao.applyRoutingToOutcomes({'a', 'b'},
            to: RoutingKind.waitingFor, personTagIds: {sam}, userId: null,
            now: _bulkTs),
        throwsArgumentError,
      );

      expect((await row('a')).intent, before.intent);
      expect((await row('a')).lastClarifiedAt, before.lastClarifiedAt);
      expect(capture.recorded, isEmpty);
    });

    test('a follow-up date lands on the current Action of every Outcome',
        () async {
      await seed(['a', 'b']);
      // 'a' already has a current Action; 'b' is Actionless.
      await seedCurrentAction(db, outcomeId: 'a', text: 'A', userId: _userId);
      final sam = await db.tagDao.findOrCreateTag('Sam', 'person', _userId);
      capture.clear();
      final day = DateTime(2026, 7, 30);

      final landed = await db.todoDao.applyRoutingToOutcomes({'a', 'b'},
          to: RoutingKind.waitingFor,
          personTagIds: {sam},
          followUp: FollowUpChange.set(day),
          userId: _userId,
          now: _bulkTs);

      expect(landed, {'a', 'b'});
      for (final id in ['a', 'b']) {
        final action = await db.actionDao.getCurrentAction(id);
        expect(action, isNotNull, reason: id);
        expect(TimeContext.tryParse(action!.timeContext)?.fromDate, day,
            reason: id);
      }
      // The Actionless Outcome minted its Action from its title.
      expect((await db.actionDao.getCurrentAction('b'))!.actionText, 'b');
    });

    test('a follow-up date with another destination is refused', () async {
      await seed(['a']);
      final before = await row('a');
      capture.clear();

      await expectLater(
        db.todoDao.applyRoutingToOutcomes({'a'},
            to: RoutingKind.maybe,
            followUp: FollowUpChange.set(DateTime(2026, 7, 30)),
            userId: _userId,
            now: _bulkTs),
        throwsArgumentError,
      );

      expect((await row('a')).intent, before.intent);
      expect((await row('a')).lastClarifiedAt, before.lastClarifiedAt);
      expect(capture.recorded, isEmpty);
    });

    test('a follow-up date no Action can carry refuses the whole batch',
        () async {
      await seed(['a', 'b']);
      // 'a' already has a current Action; 'b' is Actionless and its title is
      // blank, so there is nothing to mint the Action from.
      await seedCurrentAction(db, outcomeId: 'a', text: 'A', userId: _userId);
      await (db.update(db.todos)..where((t) => t.id.equals('b')))
          .write(const TodosCompanion(title: Value('')));
      final sam = await db.tagDao.findOrCreateTag('Sam', 'person', _userId);
      capture.clear();
      final before = await row('a');
      final day = DateTime(2026, 7, 30);

      await expectLater(
        db.todoDao.applyRoutingToOutcomes({'a', 'b'},
            to: RoutingKind.waitingFor,
            personTagIds: {sam},
            followUp: FollowUpChange.set(day),
            userId: _userId,
            now: _bulkTs),
        throwsA(isA<FollowUpDateNotApplicableException>()),
      );

      expect((await row('a')).intent, before.intent);
      expect((await row('a')).lastClarifiedAt, before.lastClarifiedAt);
      expect(await tagIdsOf('a'), isEmpty);
      expect(
          TimeContext.tryParse(
                  (await db.actionDao.getCurrentAction('a'))!.timeContext)
              ?.fromDate,
          isNull,
          reason: "the date that could land is rolled back with the batch");
      expect(await db.actionDao.getCurrentAction('b'), isNull);
      expect(capture.recorded, isEmpty);
    });

    final shownDay = DateTime(2026, 7, 30);
    final otherDay = DateTime(2026, 8, 3);

    /// Gives [id] a current Action, carrying a Time context built from [from]
    /// and [days].
    Future<void> seedAction(String id, {DateTime? from, Set<int>? days}) async {
      await seedCurrentAction(db, outcomeId: id, text: id, userId: _userId);
      final action = (await db.actionDao.getCurrentAction(id))!;
      await db.actionDao.setTimeContext(
          action.id, TimeContext.create(fromDate: from, days: days));
    }

    Future<TimeContext?> timeContextOf(String id) async => TimeContext.tryParse(
        (await db.actionDao.getCurrentAction(id))?.timeContext);

    Future<Set<String>> clearFollowUps(
      Set<String> ids,
      Map<String, ShownFollowUp?>? shown, {
      Set<String>? personTagIds,
    }) =>
        db.todoDao.applyRoutingToOutcomes(ids,
            to: RoutingKind.waitingFor,
            personTagIds: personTagIds,
            followUp: const FollowUpChange.remove(),
            shownFollowUps: shown,
            userId: _userId,
            now: _bulkTs);

    test('a follow-up removal without what was shown is refused', () async {
      await seed(['a']);
      await seedAction('a', from: shownDay);
      final sam = await db.tagDao.findOrCreateTag('Sam', 'person', _userId);
      capture.clear();
      final before = await row('a');

      await expectLater(
          clearFollowUps({'a'}, null, personTagIds: {sam}),
          throwsArgumentError);

      expect((await row('a')).intent, before.intent);
      expect((await row('a')).lastClarifiedAt, before.lastClarifiedAt);
      expect(await tagIdsOf('a'), isEmpty);
      expect((await timeContextOf('a'))?.fromDate, shownDay);
      expect(capture.recorded, isEmpty);
    });

    test('one unmentioned time window refuses the whole batch', () async {
      await seed(['a', 'b']);
      await db.into(db.timeWindows).insert(TimeWindowsCompanion(
            id: const Value('mornings'),
            userId: const Value(_userId),
            name: const Value('Tuesday mornings'),
            hours: const Value('[{"day":2,"start":"09:00","end":"12:00"}]'),
            createdAt: Value(_seedTs),
          ));
      for (final id in ['a', 'b']) {
        await seedCurrentAction(db, outcomeId: id, text: id, userId: _userId);
      }
      await db.update(db.actions).write(
          const ActionsCompanion(timeWindowId: Value('mornings')));
      final sam = await db.tagDao.findOrCreateTag('Sam', 'person', _userId);
      capture.clear();
      final before = await row('a');

      await expectLater(
        db.todoDao.applyRoutingToOutcomes({'a', 'b'},
            to: RoutingKind.waitingFor,
            personTagIds: {sam},
            followUp: FollowUpChange.set(DateTime(2026, 7, 30),
                replacesTimeWindowIds: const {'a': 'mornings'}),
            userId: _userId,
            now: _bulkTs),
        throwsA(isA<UnmentionedTimeWindowException>()),
      );

      expect((await row('a')).intent, before.intent);
      expect((await row('a')).lastClarifiedAt, before.lastClarifiedAt);
      expect(await tagIdsOf('a'), isEmpty);
      for (final id in ['a', 'b']) {
        final action = (await db.actionDao.getCurrentAction(id))!;
        expect(action.timeWindowId, 'mornings', reason: id);
        expect(action.timeContext, isNull, reason: id);
      }
      expect(capture.recorded, isEmpty);
    });

    test('a follow-up removal clears each shown date and mints no Action',
        () async {
      await seed(['a', 'b', 'c']);
      await seedAction('a', from: shownDay, days: {4});
      await seedAction('b', from: otherDay);
      // 'c' is Actionless.
      final shown = await db.todoDao.followUpsShownFor({'a', 'b', 'c'});
      capture.clear();

      final landed = await clearFollowUps({'a', 'b', 'c'}, shown);

      expect(landed, {'a', 'b', 'c'});
      expect((await timeContextOf('a'))?.fromDate, isNull);
      expect((await timeContextOf('a'))?.days, {4},
          reason: 'the weekly window stays');
      expect((await timeContextOf('b'))?.fromDate, isNull);
      expect(await db.actionDao.getCurrentAction('c'), isNull);
    });

    test('a follow-up removal leaves a named time window in place', () async {
      await seed(['a']);
      await seedCurrentAction(db, outcomeId: 'a', text: 'A', userId: _userId);
      await db.into(db.timeWindows).insert(TimeWindowsCompanion(
            id: const Value('w1'),
            userId: const Value(_userId),
            name: const Value('Work hours'),
            hours: const Value('[{"day":4,"start":"09:00","end":"17:00"}]'),
            createdAt: Value(_seedTs),
          ));
      final action = (await db.actionDao.getCurrentAction('a'))!;
      await db.actionDao.setTimeWindow(action.id, 'w1');
      final shown = await db.todoDao.followUpsShownFor({'a'});
      capture.clear();

      await clearFollowUps({'a'}, shown);

      expect((await db.actionDao.getCurrentAction('a'))!.timeWindowId, 'w1');
      expect(capture.forCollection(actionsCollection), isEmpty);
    });

    test('a follow-up removal skips an Outcome deleted since it was shown',
        () async {
      await seed(['a', 'b']);
      await seedAction('a', from: shownDay);
      // 'b' showed no date; it gains one and then loses its row, so its
      // Action rows remain.
      await seedAction('b');
      final shown = await db.todoDao.followUpsShownFor({'a', 'b'});
      final late = (await db.actionDao.getCurrentAction('b'))!;
      await db.actionDao.setTimeContext(
          late.id, TimeContext.create(fromDate: otherDay));
      await db.uncapturedTransaction(
          () => db.customStatement("DELETE FROM todos WHERE id = 'b'"));

      final landed = await clearFollowUps({'a', 'b'}, shown);

      expect(landed, {'a'});
      expect((await timeContextOf('a'))?.fromDate, isNull);
    });

    for (final (name, change, refusal) in <(
      String,
      Future<void> Function(),
      Matcher
    )>[
      (
        'the shown date has changed',
        () async {
          final action = (await db.actionDao.getCurrentAction('b'))!;
          await db.actionDao.setTimeContext(
              action.id, TimeContext.create(fromDate: otherDay));
        },
        isA<StaleFollowUpDateException>()
      ),
      (
        'another Action has become current',
        () async => seedCurrentAction(db,
            outcomeId: 'b',
            text: 'newer',
            userId: _userId,
            id: 'action-b-newer',
            createdAt: DateTime.now().add(const Duration(days: 1))),
        isA<StaleFollowUpActionException>()
      ),
    ]) {
      test('a follow-up removal refuses the whole batch when $name', () async {
        await seed(['a', 'b']);
        await seedAction('a', from: shownDay);
        await seedAction('b', from: shownDay);
        final shown = await db.todoDao.followUpsShownFor({'a', 'b'});
        await change();
        final before = await row('a');
        final bBefore = await timeContextOf('b');
        capture.clear();

        await expectLater(
            clearFollowUps({'a', 'b'}, shown), throwsA(refusal));

        expect((await row('a')).lastClarifiedAt, before.lastClarifiedAt);
        expect((await timeContextOf('a'))?.fromDate, shownDay);
        expect((await timeContextOf('b'))?.fromDate, bBefore?.fromDate);
        expect(capture.recorded, isEmpty);
      });
    }

    test('a follow-up removal refuses the whole batch when a date appeared '
        'where none was shown', () async {
      await seed(['a', 'b']);
      await seedAction('a', from: shownDay);
      await seedAction('b');
      final shown = await db.todoDao.followUpsShownFor({'a', 'b'});
      final action = (await db.actionDao.getCurrentAction('b'))!;
      await db.actionDao.setTimeContext(
          action.id, TimeContext.create(fromDate: otherDay));
      final before = await row('a');
      capture.clear();

      await expectLater(clearFollowUps({'a', 'b'}, shown),
          throwsA(isA<StaleFollowUpDateException>()));

      expect((await row('a')).lastClarifiedAt, before.lastClarifiedAt);
      expect((await timeContextOf('a'))?.fromDate, shownDay);
      expect((await timeContextOf('b'))?.fromDate, otherDay);
      expect(capture.recorded, isEmpty);
    });

    test('a follow-up removal skips an Outcome completed since it was shown, '
        'even with a changed date', () async {
      await seed(['a', 'b']);
      await seedAction('a', from: shownDay);
      await seedAction('b', from: shownDay);
      final shown = await db.todoDao.followUpsShownFor({'a', 'b'});
      // Completing 'b' also ends its Action, so that row is read by id.
      final actionId = (await db.actionDao.getCurrentAction('b'))!.id;
      Future<Action> actionOfB() => (db.select(db.actions)
            ..where((a) => a.id.equals(actionId)))
          .getSingle();
      await db.todoDao.markDone('b');
      await db.actionDao.setTimeContext(
          actionId, TimeContext.create(fromDate: otherDay));
      final before = await row('b');
      final actionBefore = await actionOfB();
      capture.clear();

      final landed = await clearFollowUps({'a', 'b'}, shown);

      expect(landed, {'a'});
      expect((await timeContextOf('a'))?.fromDate, isNull);
      expect(await row('b'), before);
      expect(await actionOfB(), actionBefore);
      expect(TimeContext.tryParse(actionBefore.timeContext)?.fromDate, otherDay);
      expect(capture.recorded.map((o) => o.entityId),
          isNot(anyOf(contains('b'), contains(actionId))));
    });

    test('followUpsShownFor reads each present Outcome and omits a deleted one',
        () async {
      await seed(['dated', 'undated', 'actionless']);
      await seedAction('dated', from: shownDay);
      await seedAction('undated');

      final shown = await db.todoDao
          .followUpsShownFor({'dated', 'undated', 'actionless', 'gone'});

      expect(shown.keys.toSet(), {'dated', 'undated', 'actionless'});
      expect(shown['dated']!.actionId, 'action-dated');
      expect(shown['dated']!.date, shownDay);
      expect(shown['undated'], isNull);
      expect(shown['actionless'], isNull);
    });
  });

  group('A bulk move never reopens a done Outcome (#1568)', () {
    for (final to in [
      RoutingKind.nextAction,
      RoutingKind.waitingFor,
      RoutingKind.maybe,
    ]) {
      test('${to.name} skips it and lands on the rest', () async {
        await seed(['a', 'b']);
        await db.todoDao.markDone('a');
        capture.clear();
        final before = await row('a');

        final landed = await db.todoDao.applyRoutingToOutcomes({'a', 'b'},
            to: to, userId: _userId, now: _bulkTs);

        expect(landed, {'b'});
        final after = await row('a');
        expect(after.intent, before.intent);
        expect(after.doneAt, before.doneAt);
        expect(after.lastClarifiedAt, before.lastClarifiedAt);
        expect(capture.recorded.map((o) => o.entityId), isNot(contains('a')));
        expect((await row('b')).lastClarifiedAt!.toUtc(), _bulkTs);
      });
    }

    test('and does not file it in the chosen Sublist', () async {
      await seed(['a', 'b']);
      await db.todoDao.markDone('a');
      final sublist = await db.tagDao.findOrCreateTag('Books', 'sublist', _userId);

      await db.todoDao.applyRoutingToOutcomes({'a', 'b'},
          to: RoutingKind.maybe,
          sublist: SublistChoice.sublist(sublist),
          userId: _userId,
          now: _bulkTs);

      expect(await tagIdsOf('a'), isEmpty);
      expect(await tagIdsOf('b'), {sublist});
    });

    test('Done and Trash still land on it', () async {
      await seed(['a']);
      await db.todoDao.markDone('a');

      for (final to in [RoutingKind.done, RoutingKind.trash]) {
        expect(
            await db.todoDao.applyRoutingToOutcomes({'a'}, to: to, now: _bulkTs),
            {'a'});
      }
      expect((await row('a')).intent, 'trash');
      expect((await row('a')).doneAt, isNotNull);
    });
  });
}

