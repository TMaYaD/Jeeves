import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/place_dao.dart' show pinPlaceKind;
import 'package:jeeves/database/daos/todo_dao.dart'
    show
        FollowUpDateNotApplicableException,
        OutcomeAlreadyDoneException,
        StaleFollowUpActionException,
        StaleFollowUpDateException,
        UnmentionedTimeWindowException,
        StalePersonSelectionException;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/follow_up_change.dart';
import 'package:jeeves/models/shown_follow_up.dart';
import 'package:jeeves/models/intent.dart';
import 'package:jeeves/models/outcome_filter.dart';
import 'package:jeeves/models/place_area.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/models/time_choice.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/sync/domain_op_capture.dart'
    show RecordingDomainOpCapture;
import '../test_helpers.dart';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 8),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('condition not met within $timeout', timeout);
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

const _userId = 'test-user';
final _shownDay = DateTime(2026, 7, 30);
final _replacementDay = DateTime(2026, 8, 6);

Future<String> _insertTodo(
  GtdDatabase db, {
  required String id,
  required String title,
}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
    id: Value(id),
    title: Value(title),
    userId: const Value(_userId),
    createdAt: Value(now),
    updatedAt: Value(now),
  ));
  return id;
}

Future<String> _insertContextTag(
  GtdDatabase db, {
  required String id,
  required String name,
}) async {
  await db.tagDao.upsertTag(TagsCompanion(
    id: Value(id),
    name: Value(name),
    type: const Value('context'),
    userId: const Value(_userId),
  ));
  return id;
}

Future<String> _insertPersonTag(
  GtdDatabase db, {
  required String id,
  required String name,
}) async {
  await db.tagDao.upsertTag(TagsCompanion(
    id: Value(id),
    name: Value(name),
    type: const Value('person'),
    userId: const Value(_userId),
  ));
  return id;
}

void main() {
  setUpAll(configureSqliteForTests);

  // These two groups moved here from the deleted `action_cursor_freeze_test.dart`
  // when #525 dropped `todos.next_action_text`. That suite's subject — "no code
  // path writes the cursor" — is subsumed by the column's absence, but its
  // Action-grain halves were the only coverage anywhere for
  // `applyRouting`'s `actionTextIfActionless` (including #501's TOCTOU skip path) and for
  // `deleteOutcome`'s cascade onto `actions`, so they live on here, beside the
  // rest of TodoDao's write primitives.
  group('TodoDao — writes against an absent Outcome report false (#444)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    test('applyRouting writes nothing and returns false', () async {
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('alice'),
        name: const Value('Alice'),
        type: const Value('person'),
        userId: const Value(_userId),
      ));

      expect(
        await db.todoDao.applyRouting('gone',
            to: RoutingKind.waitingFor,
            actionText: 'Call Alice',
            personTagIds: {'alice'},
            userId: _userId),
        isFalse,
      );
      expect(await db.select(db.actions).get(), isEmpty);
      expect(await db.select(db.todoTags).get(), isEmpty);
    });

    test('stampLastClarifiedAt returns false, and the title-as-action fallback '
        'mints no Action for a vanished Outcome', () async {
      expect(await db.todoDao.stampLastClarifiedAt('gone'), isFalse);
      expect(
        await db.todoDao.applyRouting('gone',
            to: RoutingKind.nextAction, actionTextIfActionless: 'Title'),
        isFalse,
      );
      expect(await db.select(db.actions).get(), isEmpty);
    });

    test('a present Outcome returns true', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');

      expect(
        await db.todoDao.applyRouting('o1', to: RoutingKind.nextAction),
        isTrue,
      );
      expect(await db.todoDao.stampLastClarifiedAt('o1'), isTrue);
    });
  });

  group('TodoDao — applyRouting actionTextIfActionless', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    final t0 = DateTime.parse('2026-07-01T09:00:00.000Z');
    final t1 = DateTime.parse('2026-07-01T10:00:00.000Z');

    test('the write path routes, mints the current Action and stamps', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');

      await db.todoDao.applyRouting('o1',
          to: RoutingKind.nextAction,
          actionTextIfActionless: ' Book venue ',
          now: t1);

      expect((await db.actionDao.getCurrentAction('o1'))?.actionText,
          'Book venue');
      final row = await db.todoDao.getTodo('o1');
      expect(row?.intent, 'next');
      expect(row?.lastClarifiedAt, t1);
    });

    test('the skip path (#501 TOCTOU guard) leaves the Action alone', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      await seedCurrentAction(
        db,
        outcomeId: 'o1',
        text: 'deliberate phrase',
        userId: _userId,
        createdAt: t0,
      );

      await db.todoDao.applyRouting('o1',
          to: RoutingKind.waitingFor,
          actionTextIfActionless: 'Mirrored title',
          now: t1);

      expect((await db.actionDao.getCurrentAction('o1'))?.actionText,
          'deliberate phrase',
          reason: 'a deliberate Action is never overwritten by the mirror');
      expect((await db.todoDao.getTodo('o1'))?.intent, 'next',
          reason: 'the route still lands');
    });

    test('caller errors: blank text, with actionText, wrong destination',
        () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');

      expect(
        () => db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction, actionTextIfActionless: '   '),
        throwsArgumentError,
      );
      expect(
        () => db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction,
            actionText: 'a',
            actionTextIfActionless: 'b'),
        throwsArgumentError,
      );
      expect(
        () => db.todoDao.applyRouting('o1',
            to: RoutingKind.maybe, actionTextIfActionless: 'b'),
        throwsArgumentError,
      );
    });

    test('a failing Action write rolls the route back (#709)', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      final before = await db.todoDao.getTodo('o1');
      await db.customStatement(
          "CREATE TRIGGER actions_insert_fails BEFORE INSERT ON actions "
          "BEGIN SELECT RAISE(ABORT, 'actions is unwritable'); END");

      await expectLater(
        db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction,
            actionTextIfActionless: 'Book venue',
            now: t1),
        throwsA(anything),
      );

      final after = await db.todoDao.getTodo('o1');
      expect(after?.intent, before?.intent);
      expect(after?.lastClarifiedAt, before?.lastClarifiedAt);
      expect(await db.actionDao.getCurrentAction('o1'), isNull);
    });
  });

  group('TodoDao — applyRouting promotePlannedActionId (#788)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    final t0 = DateTime.parse('2026-07-01T09:00:00.000Z');
    final t1 = DateTime.parse('2026-07-01T10:00:00.000Z');

    Future<void> seedPlanned(String outcomeId, String id, int position) =>
        seedPlannedAction(db,
            outcomeId: outcomeId,
            text: 'Step $id',
            userId: _userId,
            id: id,
            position: position);

    Future<void> failRoute() => db.customStatement(
        'CREATE TRIGGER todos_route_fails BEFORE UPDATE OF intent ON todos '
        "BEGIN SELECT RAISE(ABORT, 'route is unwritable'); END");

    test('one call promotes onto an Actionless Outcome, routes and stamps',
        () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      await seedPlanned('o1', 'p1', 0);

      final landed = await db.todoDao.applyRouting('o1',
          to: RoutingKind.nextAction, promotePlannedActionId: 'p1', now: t1);

      expect(landed, isTrue);
      expect((await db.actionDao.getCurrentAction('o1'))?.id, 'p1');
      final row = await db.todoDao.getTodo('o1');
      expect(row?.intent, 'next');
      expect(row?.lastClarifiedAt, t1);
    });

    test('with replacingCurrentActionId the incumbent is superseded and the '
        'chosen row routes', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      await seedCurrentAction(db,
          outcomeId: 'o1', id: 'c1', text: 'old', userId: _userId, createdAt: t0);
      await seedPlanned('o1', 'p1', 0);

      final landed = await db.todoDao.applyRouting('o1',
          to: RoutingKind.nextAction,
          promotePlannedActionId: 'p1',
          replacingCurrentActionId: 'c1',
          now: t1);

      expect(landed, isTrue);
      expect((await db.actionDao.getCurrentAction('o1'))?.id, 'p1');
      expect(
          (await db.actionDao.getTerminatedActions('o1'))
              .map((t) => t.action.id),
          ['c1']);
      expect((await db.todoDao.getTodo('o1'))?.intent, 'next');
    });

    test('a vanished planned row writes nothing and returns false', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      final before = await db.todoDao.getTodo('o1');

      expect(
        await db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction, promotePlannedActionId: 'gone'),
        isFalse,
      );
      expect(
        await db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction,
            promotePlannedActionId: 'gone',
            replacingCurrentActionId: 'c1'),
        isFalse,
      );
      final after = await db.todoDao.getTodo('o1');
      expect(after?.intent, before?.intent);
      expect(after?.lastClarifiedAt, before?.lastClarifiedAt);
      expect(await db.actionDao.getCurrentAction('o1'), isNull);
    });

    test('a vanished planned row beside a different current Action routes '
        'nothing', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      await seedCurrentAction(db,
          outcomeId: 'o1', id: 'c1', text: 'synced in', userId: _userId);
      final before = await db.todoDao.getTodo('o1');

      expect(
        await db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction, promotePlannedActionId: 'gone'),
        isFalse,
      );
      expect((await db.todoDao.getTodo('o1'))?.lastClarifiedAt,
          before?.lastClarifiedAt);
    });

    test('a replace whose expected current changed throws and writes nothing',
        () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      await seedCurrentAction(db,
          outcomeId: 'o1', id: 'c2', text: 'swapped', userId: _userId);
      await seedPlanned('o1', 'p1', 0);

      await expectLater(
        db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction,
            promotePlannedActionId: 'p1',
            replacingCurrentActionId: 'c1'),
        throwsA(isA<StateError>()),
      );
      expect((await db.actionDao.getCurrentAction('o1'))?.id, 'c2');
      expect((await db.actionDao.getPlannedActions('o1')).map((a) => a.id),
          ['p1']);
      expect(await db.actionDao.getTerminatedActions('o1'), isEmpty);
    });

    test('an Actionless promote refuses when a current Action exists',
        () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      await seedCurrentAction(db,
          outcomeId: 'o1', id: 'c1', text: 'synced in', userId: _userId);
      await seedPlanned('o1', 'p1', 0);

      await expectLater(
        db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction, promotePlannedActionId: 'p1'),
        throwsA(isA<StateError>()),
      );
      expect((await db.actionDao.getCurrentAction('o1'))?.id, 'c1');
      expect((await db.actionDao.getPlannedActions('o1')).map((a) => a.id),
          ['p1']);
    });

    test('a failing route rolls an Actionless promote back', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      await seedPlanned('o1', 'p1', 0);
      final before = await db.todoDao.getTodo('o1');
      await failRoute();

      await expectLater(
        db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction, promotePlannedActionId: 'p1', now: t1),
        throwsA(anything),
      );
      expect(await db.actionDao.getCurrentAction('o1'), isNull);
      expect((await db.actionDao.getPlannedActions('o1')).map((a) => a.id),
          ['p1']);
      final after = await db.todoDao.getTodo('o1');
      expect(after?.intent, before?.intent);
      expect(after?.lastClarifiedAt, before?.lastClarifiedAt);
    });

    test('a failing route rolls a supersede-and-promote back', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      await seedCurrentAction(db,
          outcomeId: 'o1', id: 'c1', text: 'old', userId: _userId);
      await seedPlanned('o1', 'p1', 0);
      await failRoute();

      await expectLater(
        db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction,
            promotePlannedActionId: 'p1',
            replacingCurrentActionId: 'c1',
            now: t1),
        throwsA(anything),
      );
      expect((await db.actionDao.getCurrentAction('o1'))?.id, 'c1');
      expect((await db.actionDao.getPlannedActions('o1')).map((a) => a.id),
          ['p1']);
      expect(await db.actionDao.getTerminatedActions('o1'), isEmpty);
    });

    test('an Action of another Outcome throws and leaves both untouched',
        () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      await _insertTodo(db, id: 'o2', title: 'Outcome o2');
      await seedPlanned('o2', 'p1', 0);
      final before = await db.todoDao.getTodo('o1');

      await expectLater(
        db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction, promotePlannedActionId: 'p1'),
        throwsA(isA<StateError>()),
      );
      expect(await db.actionDao.getCurrentAction('o2'), isNull,
          reason: 'the other Outcome\'s row is not promoted');
      expect((await db.todoDao.getTodo('o1'))?.lastClarifiedAt,
          before?.lastClarifiedAt);
    });

    test('caller errors: wrong destination, with action text, orphan replace',
        () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');

      expect(
        () => db.todoDao.applyRouting('o1',
            to: RoutingKind.maybe, promotePlannedActionId: 'p1'),
        throwsArgumentError,
      );
      expect(
        () => db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction,
            promotePlannedActionId: 'p1',
            actionText: 'a'),
        throwsArgumentError,
      );
      expect(
        () => db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction,
            promotePlannedActionId: 'p1',
            actionTextIfActionless: 'a'),
        throwsArgumentError,
      );
      expect(
        () => db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction, replacingCurrentActionId: 'c1'),
        throwsArgumentError,
      );
    });
  });

  group('TodoDao — applyRouting puts a time on the next Action (#1234)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    final t1 = DateTime.parse('2026-07-01T10:00:00.000Z');

    /// A named window, in the user's own table.
    Future<void> seedTimeWindow(String id) => db.into(db.timeWindows).insert(
          TimeWindowsCompanion(
            id: Value(id),
            userId: const Value(_userId),
            name: const Value('Work hours'),
            hours: const Value('[{"day":4,"start":"09:00","end":"17:00"}]'),
            createdAt: Value(t1),
          ),
        );

    Future<void> seedPlanned(String id, String text, int position) =>
        seedPlannedAction(db,
            outcomeId: 'o1',
            text: text,
            userId: _userId,
            id: id,
            position: position);

    final thursday = TimeContext.create(fromDate: DateTime(2026, 7, 2))!;

    test('a typed Action carries the one-time Time context', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');

      final landed = await db.todoDao.applyRouting('o1',
          to: RoutingKind.nextAction,
          actionText: 'Write the summary',
          time: OneTimeDraft(thursday),
          now: t1);

      expect(landed, isTrue);
      final current = await db.actionDao.getCurrentAction('o1');
      expect(current!.actionText, 'Write the summary');
      expect(current.timeContext, thursday.encode());
      expect(current.timeWindowId, isNull);
      final row = await db.todoDao.getTodo('o1');
      expect(row?.intent, 'next');
      expect(row?.lastClarifiedAt, t1);
    });

    test('a promoted planned Action carries the named window, and the Time '
        'context it had is gone', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      await seedPlanned('p1', 'Step one', 0);
      await seedPlanned('p2', 'Step two', 1);
      await seedTimeWindow('w1');
      // The queued Action carries a Time context of its own.
      await db.customStatement(
        "UPDATE actions SET time_context = ? WHERE id = 'p1'",
        ['{"days":[4]}'],
      );

      final landed = await db.todoDao.applyRouting('o1',
          to: RoutingKind.nextAction,
          promotePlannedActionId: 'p1',
          time: TimeWindowDraft('w1'),
          now: t1);

      expect(landed, isTrue);
      final current = await db.actionDao.getCurrentAction('o1');
      expect(current!.id, 'p1');
      expect(current.timeWindowId, 'w1');
      expect(current.timeContext, isNull);
      // The rest of the queue is untouched.
      final planned = await db.actionDao.getPlannedActions('o1');
      expect(planned.map((a) => a.id), ['p2']);
    });

    test('a window that no longer exists throws and writes nothing', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      await seedPlanned('p1', 'Step one', 0);
      await seedPlanned('p2', 'Step two', 1);

      await expectLater(
        db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction,
            promotePlannedActionId: 'p1',
            time: TimeWindowDraft('gone'),
            now: t1),
        throwsStateError,
      );

      // Nothing landed: the Outcome is unstamped, no Action is current, and the
      // queue is as it was.
      final row = await db.todoDao.getTodo('o1');
      expect(row?.lastClarifiedAt, isNull);
      expect(await db.actionDao.getCurrentAction('o1'), isNull);
      final planned = await db.actionDao.getPlannedActions('o1');
      expect(planned.map((a) => a.id), ['p1', 'p2']);
    });

    test('a window a peer deleted is refused, even when the Action still '
        'points at it', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      await seedPlanned('p1', 'Step one', 0);
      // The window the queued Action points at is gone: a peer deleted it, so
      // the row the Action still names is not there.
      await db.customStatement(
        "UPDATE actions SET time_window_id = ? WHERE id = 'p1'",
        ['gone'],
      );

      await expectLater(
        db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction,
            promotePlannedActionId: 'p1',
            time: TimeWindowDraft('gone'),
            now: t1),
        throwsStateError,
      );

      // Nothing landed: the Outcome is unstamped and no Action is current.
      final row = await db.todoDao.getTodo('o1');
      expect(row?.lastClarifiedAt, isNull);
      expect(await db.actionDao.getCurrentAction('o1'), isNull);
      final planned = await db.actionDao.getPlannedActions('o1');
      expect(planned.map((a) => a.id), ['p1']);
    });

    test('a time is refused without a next Action to carry it', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');

      expect(
        () => db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction, time: OneTimeDraft(thursday)),
        throwsArgumentError,
      );
      expect(
        () => db.todoDao.applyRouting('o1',
            to: RoutingKind.nextAction,
            actionText: '   ',
            time: OneTimeDraft(thursday)),
        throwsArgumentError,
      );
    });

    test('a time is refused for a destination that mints no Action', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');

      expect(
        () => db.todoDao.applyRouting('o1',
            to: RoutingKind.maybe,
            actionText: 'Write the summary',
            time: OneTimeDraft(thursday)),
        throwsArgumentError,
      );
      expect(
        () => db.todoDao.applyRouting('o1',
            to: RoutingKind.waitingFor,
            actionText: 'Write the summary',
            time: OneTimeDraft(thursday)),
        throwsArgumentError,
      );
    });
  });

  group('TodoDao — setCurrentActionText', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    final t1 = DateTime.parse('2026-07-01T10:00:00.000Z');
    final t2 = DateTime.parse('2026-07-01T11:00:00.000Z');

    test('re-submitting the identical phrase stamps even though the Action '
        'write is a no-op', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      await db.todoDao.setCurrentActionText('o1', 'call the plumber', now: t1);
      final actionBefore = await db.actionDao.getCurrentAction('o1');

      await db.todoDao.setCurrentActionText('o1', '  call the plumber  ',
          now: t2);

      final actionAfter = await db.actionDao.getCurrentAction('o1');
      expect(actionAfter?.id, actionBefore?.id);
      expect(actionAfter?.updatedAt, actionBefore?.updatedAt,
          reason: 'ActionDao treats identical normalised text as a no-op and '
              'does not stamp — so the Outcome stamp below can only come from '
              'this surface');
      // Raw column read: `getTodo` would answer from the projection, but
      // `last_clarified_at` is not COALESCEd, so either read works. Kept raw
      // for symmetry with the effort-column rule.
      final row = await (db.select(db.todos)
            ..where((t) => t.id.equals('o1')))
          .getSingle();
      expect(row.lastClarifiedAt, t2,
          reason: 're-submitting the same phrase is still a clarifying '
              'micro-act, so the one-field surface stamps regardless');
      expect(row.updatedAt, t2);
    });
  });

  group('TodoDao — deleteOutcome', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    test('cascades Action rows and spares its siblings', () async {
      await _insertTodo(db, id: 'o1', title: 'Outcome o1');
      await _insertTodo(db, id: 'sibling', title: 'Sibling');
      await db.todoDao.setCurrentActionText('o1', 'x');
      await db.actionDao.supersedeCurrentAction('o1', newActionText: 'y');
      await db.todoDao.setCurrentActionText('sibling', 'keep me');

      await db.todoDao.deleteOutcome('o1');

      final orphans = await db
          .customSelect("SELECT id FROM actions WHERE outcome_id = 'o1'")
          .get();
      expect(orphans, isEmpty,
          reason: 'both the done/superseded chain and the current row go');
      expect((await db.actionDao.getCurrentAction('sibling'))?.actionText,
          'keep me');
    });

    group('the Outcome\'s one-time pins go with it (#1106)', () {
      final pinArea = PlaceArea.create(
        latitudeDegrees: 51.5,
        longitudeDegrees: -0.12,
      )!;

      Future<List<Place>> pinsIn(GtdDatabase db) =>
          (db.select(db.places)..where((p) => p.kind.equals(pinPlaceKind)))
              .get();

      Future<String> outcomeWithPin(
        GtdDatabase db, {
        required String id,
      }) async {
        await _insertTodo(db, id: id, title: 'Outcome $id');
        await db.todoDao.setCurrentActionText(id, 'x');
        final actionId = (await db.actionDao.getCurrentAction(id))!.id;
        final pinId = await db.actionDao.setPin(actionId, pinArea);
        expect(pinId, isNotNull, reason: 'the pin must be minted to test it');
        return pinId!;
      }

      test('drops the pin on the current Action', () async {
        final pinId = await outcomeWithPin(db, id: 'o1');
        expect(await pinsIn(db), hasLength(1));

        await db.todoDao.deleteOutcome('o1');

        expect(await pinsIn(db), isEmpty);
        expect(
          await (db.select(db.places)..where((p) => p.id.equals(pinId))).get(),
          isEmpty,
        );
      });

      test('drops a pin a superseded Action still carries', () async {
        // Supersession does not copy place_id to the new Action, so the pin
        // stays on the retired row. deleteOutcome removes Actions of every
        // role, so that pin is this Outcome's too.
        final pinId = await outcomeWithPin(db, id: 'o1');
        await db.actionDao.supersedeCurrentAction('o1', newActionText: 'y');
        expect(
          await (db.select(db.places)..where((p) => p.id.equals(pinId))).get(),
          hasLength(1),
          reason: 'the pin must outlive supersession for this to mean '
              'anything',
        );

        await db.todoDao.deleteOutcome('o1');

        expect(await pinsIn(db), isEmpty);
      });

      test('keeps a named Place', () async {
        await _insertTodo(db, id: 'o1', title: 'Outcome o1');
        await db.todoDao.setCurrentActionText('o1', 'x');
        final actionId = (await db.actionDao.getCurrentAction('o1'))!.id;
        final placeId = await db.placeDao.createNamedPlace(
          name: 'Hardware store',
          latitudeDegrees: 52.3702,
          longitudeDegrees: 4.8952,
          userId: _userId,
        );
        await db.actionDao.setNamedPlace(actionId, placeId);

        await db.todoDao.deleteOutcome('o1');

        expect(
          await (db.select(db.places)..where((p) => p.id.equals(placeId!)))
              .get(),
          hasLength(1),
        );
        expect(
          (await db.placeDao.watchNamedPlaces().first).map((p) => p.id),
          contains(placeId),
        );
      });

      test('keeps a pin another Action still points at', () async {
        // No DAO path shares a pin today, so the second reference is written
        // directly: the guard is about the state, not about a path.
        final pinId = await outcomeWithPin(db, id: 'o1');
        await _insertTodo(db, id: 'sibling', title: 'Sibling');
        await db.todoDao.setCurrentActionText('sibling', 'keep me');
        final siblingActionId =
            (await db.actionDao.getCurrentAction('sibling'))!.id;
        await (db.update(db.actions)..where((a) => a.id.equals(siblingActionId)))
            .write(ActionsCompanion(placeId: Value(pinId)));

        await db.todoDao.deleteOutcome('o1');

        expect(
          await (db.select(db.places)..where((p) => p.id.equals(pinId))).get(),
          hasLength(1),
          reason: 'a pin something still points at is not this Outcome\'s '
              'to take',
        );
        final resolved =
            await db.actionDao.placeAndTimeWindowFor(siblingActionId);
        expect(resolved.place?.id, pinId);
      });

      test('rolls the pin delete back with the Outcome', () async {
        final pinId = await outcomeWithPin(db, id: 'o1');
        await db.customStatement(
            'CREATE TRIGGER todos_delete_fails BEFORE DELETE ON todos '
            "BEGIN SELECT RAISE(ABORT, 'todos is undeletable'); END");

        await expectLater(
          db.todoDao.deleteOutcome('o1'),
          throwsA(anything),
        );

        expect(await db.todoDao.getTodo('o1'), isNotNull);
        expect(await db.actionDao.getCurrentAction('o1'), isNotNull);
        expect(
          await (db.select(db.places)..where((p) => p.id.equals(pinId))).get(),
          hasLength(1),
          reason: 'the pin delete must roll back with the Outcome delete',
        );
      });
    });
  });

  group('TodoDao — watchTodosById', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    test('returns todos matching the given ids', () async {
      await _insertTodo(db, id: 'x1', title: 'Task X1');
      await _insertTodo(db, id: 'x2', title: 'Task X2');
      await _insertTodo(db, id: 'x3', title: 'Task X3');

      final items =
          await db.todoDao.watchTodosById(['x1', 'x3']).first;
      expect(items.map((t) => t.id), containsAll(['x1', 'x3']));
      expect(items.any((t) => t.id == 'x2'), isFalse);
    });

    test('returns empty list for empty ids', () async {
      await _insertTodo(db, id: 'y1', title: 'Task Y1');

      final items = await db.todoDao.watchTodosById([]).first;
      expect(items, isEmpty);
    });
  });

  group('TodoDao — rescheduleTask', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    test('updates dueDate', () async {
      final todayDt = DateTime(2026, 4, 16);
      final newDate = DateTime(2026, 4, 20);
      await _insertTodo(db, id: 'r1', title: 'Reschedulable task');
      await (db.update(db.todos)..where((t) => t.id.equals('r1')))
          .write(TodosCompanion(dueDate: Value(todayDt)));

      await db.todoDao.rescheduleTask('r1', newDate);

      final row = await db.todoDao.getTodo('r1');
      expect(row?.dueDate, newDate.toUtc());
    });
  });

  group('TodoDao — GTD list watchers', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    test('watchPersonTagged returns todos linked to a person-typed tag', () async {
      await _insertTodo(db, id: 'w1', title: 'Waiting 1');
      await _insertPersonTag(db, id: 'p1', name: 'Alice');
      await db.tagDao.assignTag('w1', 'p1', _userId);
      // Task without person-tag → not in Waiting For list
      await _insertTodo(db, id: 'w2', title: 'Next action');

      final items = await db.todoDao.watchPersonTagged().first;
      expect(items.length, 1);
      expect(items.first.id, 'w1');
    });

    test('watchPersonTagged excludes Inbox Captures', () async {
      final now = DateTime.now();
      await db.captureDao.insertCapture(CapturesCompanion(
        id: const Value('wc1'),
        title: const Value('Unclarified waiting'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
      await _insertPersonTag(db, id: 'p2', name: 'Bob');
      await db.captureDao.assignTagHint('wc1', 'p2', _userId);

      final items = await db.todoDao.watchPersonTagged().first;
      expect(items.any((t) => t.id == 'wc1'), isFalse);
    });

    test('watchPersonTagged excludes done tasks', () async {
      await _insertTodo(db, id: 'wd1', title: 'Done waiting');
      await _insertPersonTag(db, id: 'p3', name: 'Carol');
      await db.tagDao.assignTag('wd1', 'p3', _userId);
      await db.todoDao.markDone('wd1');

      final items = await db.todoDao.watchPersonTagged().first;
      expect(items.any((t) => t.id == 'wd1'), isFalse);
    });

    test('watchPersonTagged excludes tasks with no person-typed tags', () async {
      await _insertTodo(db, id: 'wn1', title: 'No person tag');

      final items = await db.todoDao.watchPersonTagged().first;
      expect(items.any((t) => t.id == 'wn1'), isFalse);
    });

    test(
        'watchTotalMinutesByTask derives time spent from time_logs and '
        're-emits when a log lands (issue #480, #604)', () async {
      await _insertTodo(db, id: 'wg1', title: 'Grouped waiting');

      // Subscribe BEFORE inserting the log, so the second emission proves
      // time_logs is in the watcher's readsFrom set — not just that the
      // initial derivation is correct. An Outcome with no stints is absent from
      // the map, read as 0.
      final loggedMinutesEmissions = <int>[];
      final subscription = db.timeLogDao
          .watchTotalMinutesByTask()
          .map((byTask) => byTask['wg1'] ?? 0)
          .listen(loggedMinutesEmissions.add);
      addTearDown(subscription.cancel);

      await _waitUntil(() => loggedMinutesEmissions.isNotEmpty);
      expect(loggedMinutesEmissions.last, 0,
          reason: 'no logs yet — the Outcome is absent from the map');

      await db.into(db.timeLogs).insert(TimeLogsCompanion(
            id: const Value('tl-wg1'),
            userId: const Value(_userId),
            taskId: const Value('wg1'),
            startedAt:
                Value(DateTime.utc(2026, 5, 1, 9, 0).toIso8601String()),
            endedAt: Value(DateTime.utc(2026, 5, 1, 9, 25).toIso8601String()),
          ));

      await _waitUntil(() => loggedMinutesEmissions.last == 25);
      expect(loggedMinutesEmissions.last, 25,
          reason: 'SUM(time_logs) for the Outcome');
    });

    test('watchSomedayMaybe returns only intent=maybe todos (not done)', () async {
      await _insertTodo(db, id: 'm1', title: 'Maybe 1');
      await db.todoDao.deferTaskToMaybe('m1');
      await _insertTodo(db, id: 'm2', title: 'Next action');
      await _insertTodo(db, id: 'm3', title: 'Maybe Done');
      await db.todoDao.deferTaskToMaybe('m3');
      await db.todoDao.markDone('m3');

      final items = await db.todoDao.watchSomedayMaybe().first;
      expect(items.length, 1);
      expect(items.first.id, 'm1');
    });

    test('task appears in watchPersonTagged after person-tag assignment', () async {
      await _insertTodo(db, id: 's4', title: 'Task S4');
      await _insertPersonTag(db, id: 'p4', name: 'Carol');
      await db.tagDao.assignTag('s4', 'p4', _userId);

      final items = await db.todoDao.watchPersonTagged().first;
      expect(items.any((t) => t.id == 's4'), isTrue);
    });

    test('task leaves watchPersonTagged after person-tag removal', () async {
      await _insertTodo(db, id: 's5', title: 'Task S5');
      await _insertPersonTag(db, id: 'p5', name: 'Dave');
      await db.tagDao.assignTag('s5', 'p5', _userId);
      await (db.delete(db.todoTags)
            ..where((tt) => tt.todoId.equals('s5') & tt.tagId.equals('p5')))
          .go();

      final items = await db.todoDao.watchPersonTagged().first;
      expect(items.any((t) => t.id == 's5'), isFalse);
    });

  });

  group('TodoDao — watchNext (the Follow-up rule)', () {
    // The Next List membership rule:
    //
    //   Next = intent='next' ∧ done_at IS NULL ∧
    //          (no PersonBlocker ∨ Follow-up due)
    //
    // A wait — an Outcome carrying a Tag(type='person') — is on Waiting For
    // only until its **Follow-up** is due: its current Action's Time context
    // names a `from` date of today or earlier on the user's local calendar.
    // Until then the Outcome is on neither list. Cross-reference
    // CONTEXT.md § Next / Waiting For.
    late GtdDatabase db;

    /// The day every case is read on.
    final day = DateTime(2026, 12, 14);

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    Future<Set<String>> nextIds({DateTime? on}) async =>
        (await db.todoDao.watchNext(followUpDay: on ?? day).first)
            .map((t) => t.id)
            .toSet();

    /// Gives the Outcome a current Action whose Time context is [context].
    Future<void> seedActionWithTimeContext(
      String outcomeId, {
      TimeContext? context,
    }) async {
      await db.todoDao.setCurrentActionText(outcomeId, 'Chase it');
      final action = (await db.actionDao.getCurrentAction(outcomeId))!;
      await db.actionDao.setTimeContext(action.id, context);
    }

    /// Stores [context] as the current Action's Time context, verbatim — the
    /// shapes the app itself never writes, to prove what it can read.
    Future<void> seedRawTimeContext(String outcomeId, String context) async {
      final action = (await db.actionDao.getCurrentAction(outcomeId))!;
      await (db.update(db.actions)..where((a) => a.id.equals(action.id))).write(
        ActionsCompanion(timeContext: Value(context)),
      );
    }

    /// Makes the Outcome a wait on [personTagId].
    Future<void> seedWait(String outcomeId, String personTagId) async {
      await _insertPersonTag(db, id: personTagId, name: 'Person $personTagId');
      await db.tagDao.assignTag(outcomeId, personTagId, _userId);
    }

    test('no PersonBlocker, with a current Action → on Next', () async {
      await _insertTodo(db, id: 'q1', title: 'Buy milk');
      await db.todoDao.setCurrentActionText('q1', 'Buy milk');

      expect(await nextIds(), contains('q1'));
    });

    test('no PersonBlocker, Actionless → on Next', () async {
      await _insertTodo(db, id: 'q2', title: 'Plan vacation');

      expect(await nextIds(), contains('q2'));
    });

    test('PersonBlocked, Actionless → off Next (Waiting For only)', () async {
      await _insertTodo(db, id: 'q3', title: 'Hear back from Dave');
      await seedWait('q3', 'q3-dave');

      expect(await nextIds(), isNot(contains('q3')),
          reason: 'a wait with nothing to do is on Waiting For only');
    });

    test('PersonBlocked, current Action, no Time context → off Next',
        () async {
      await _insertTodo(db, id: 'q4', title: 'Catch up with Trixy');
      await db.todoDao.setCurrentActionText('q4', 'Call Trixy');
      await seedWait('q4', 'q4-trixy');

      expect(await nextIds(), isNot(contains('q4')),
          reason: 'a wait with no follow-up date is on Waiting For only');
    });

    test('PersonBlocked, a recurring window but no from-date → off Next',
        () async {
      await _insertTodo(db, id: 'q5', title: 'Catch up with Trixy');
      await seedActionWithTimeContext('q5',
          context: TimeContext.create(days: {2}));
      await seedWait('q5', 'q5-trixy');

      expect(await nextIds(), isNot(contains('q5')),
          reason: 'a window says when, not that a follow-up is due');
    });

    test('PersonBlocked, a from-date in the future → off Next', () async {
      await _insertTodo(db, id: 'q6', title: 'Catch up with Trixy');
      await seedActionWithTimeContext(
        'q6',
        context: TimeContext.create(fromDate: DateTime(2026, 12, 15)),
      );
      await seedWait('q6', 'q6-trixy');

      expect(await nextIds(), isNot(contains('q6')));
    });

    test('PersonBlocked, a from-date of today → on Next', () async {
      await _insertTodo(db, id: 'q7', title: 'Catch up with Trixy');
      await seedActionWithTimeContext(
        'q7',
        context: TimeContext.create(fromDate: DateTime(2026, 12, 14)),
      );
      await seedWait('q7', 'q7-trixy');

      expect(await nextIds(), contains('q7'),
          reason: 'the follow-up is due today');
    });

    test('PersonBlocked, a from-date in the past → on Next', () async {
      await _insertTodo(db, id: 'q8', title: 'Catch up with Trixy');
      await seedActionWithTimeContext(
        'q8',
        context: TimeContext.create(fromDate: DateTime(2026, 12, 1)),
      );
      await seedWait('q8', 'q8-trixy');

      expect(await nextIds(), contains('q8'),
          reason: 'the follow-up was due earlier and is still due');
    });

    test('a named time window governs: the wait stays off Next', () async {
      // The Action names a window, so its Time context is ignored — even a
      // stale one left on the row.
      await _insertTodo(db, id: 'q9', title: 'Catch up with Trixy');
      await db.todoDao.setCurrentActionText('q9', 'Call Trixy');
      await seedWait('q9', 'q9-trixy');
      final action = (await db.actionDao.getCurrentAction('q9'))!;
      await (db.update(db.actions)..where((a) => a.id.equals(action.id))).write(
        ActionsCompanion(
          timeWindowId: const Value('window-1'),
          timeContext: const Value('{"from":"2026-12-01"}'),
        ),
      );

      expect(await nextIds(), isNot(contains('q9')));
    });

    test('a malformed Time context leaves the wait off Next, no error',
        () async {
      await _insertTodo(db, id: 'q10', title: 'Catch up with Trixy');
      await db.todoDao.setCurrentActionText('q10', 'Call Trixy');
      await seedWait('q10', 'q10-trixy');
      final action = (await db.actionDao.getCurrentAction('q10'))!;
      await (db.update(db.actions)..where((a) => a.id.equals(action.id))).write(
        ActionsCompanion(timeContext: const Value('not json')),
      );

      expect(await nextIds(), isNot(contains('q10')),
          reason: 'a value the app cannot read leaves the wait where it is');
    });

    test('a Time context the app cannot read leaves the wait off Next',
        () async {
      // The app reads a Time context with TimeContext.tryParse. A value it
      // refuses names no Follow-up, so the wait stays on Waiting For only —
      // the rule reads the same shapes the parser accepts.
      await _insertTodo(db, id: 'q13', title: 'Catch up with Trixy');
      await db.todoDao.setCurrentActionText('q13', 'Call Trixy');
      await seedWait('q13', 'q13-trixy');
      await seedRawTimeContext('q13', '{"from":0}');

      expect(await nextIds(), isNot(contains('q13')),
          reason: 'a from-date that is not a date names no Follow-up');
    });

    test('a Time context with empty days leaves the wait off Next',
        () async {
      await _insertTodo(db, id: 'q14', title: 'Catch up with Trixy');
      await db.todoDao.setCurrentActionText('q14', 'Call Trixy');
      await seedWait('q14', 'q14-trixy');
      await seedRawTimeContext('q14', '{"from":"2026-12-14","days":[]}');

      expect(await nextIds(), isNot(contains('q14')),
          reason: 'an empty day set is not a shape the app can read');
    });

    test('a Time context with an impossible date leaves the wait off Next',
        () async {
      await _insertTodo(db, id: 'q15', title: 'Catch up with Trixy');
      await db.todoDao.setCurrentActionText('q15', 'Call Trixy');
      await seedWait('q15', 'q15-trixy');
      await seedRawTimeContext('q15', '{"from":"2026-02-30"}');

      expect(await nextIds(), isNot(contains('q15')),
          reason: 'a day that never happened names no Follow-up');
    });

    test('a Time context with an unknown key leaves the wait off Next',
        () async {
      await _insertTodo(db, id: 'q16', title: 'Catch up with Trixy');
      await db.todoDao.setCurrentActionText('q16', 'Call Trixy');
      await seedWait('q16', 'q16-trixy');
      await seedRawTimeContext('q16', '{"from":"2026-12-14","later":"soon"}');

      expect(await nextIds(), isNot(contains('q16')),
          reason: 'the shape is closed: an unknown key is not a shape the '
              'app can read');
    });

    test('a readable Time context still puts the wait on Next', () async {
      await _insertTodo(db, id: 'q17', title: 'Catch up with Trixy');
      await db.todoDao.setCurrentActionText('q17', 'Call Trixy');
      await seedWait('q17', 'q17-trixy');
      await seedRawTimeContext(
        'q17',
        '{"from":"2026-12-14","days":[1],"start":"09:00","end":"17:00"}',
      );

      expect(await nextIds(), contains('q17'),
          reason: 'a readable context with a due from-date is a Follow-up');
    });

    test('the winning current Action decides the Follow-up', () async {
      await _insertTodo(db, id: 'q18', title: 'Catch up with Trixy');
      await seedWait('q18', 'q18-trixy');
      // A multi-current race: the winner is the row every read shows — the
      // newer one. The older row's due date does not put the wait on Next.
      await db.into(db.actions).insert(ActionsCompanion(
            id: const Value('q18-old'),
            outcomeId: const Value('q18'),
            userId: const Value(_userId),
            actionText: const Value('Older'),
            role: const Value('current'),
            timeContext: const Value('{"from":"2026-12-01"}'),
            createdAt: Value(DateTime(2026, 12, 1)),
            updatedAt: Value(DateTime(2026, 12, 1)),
          ));
      await db.into(db.actions).insert(ActionsCompanion(
            id: const Value('q18-new'),
            outcomeId: const Value('q18'),
            userId: const Value(_userId),
            actionText: const Value('Newer'),
            role: const Value('current'),
            createdAt: Value(DateTime(2026, 12, 10)),
            updatedAt: Value(DateTime(2026, 12, 10)),
          ));

      expect(await nextIds(), isNot(contains('q18')),
          reason: 'the Action the user sees carries no Follow-up');
    });

    test('removing the PersonBlocker returns the Outcome to Next', () async {
      await _insertTodo(db, id: 'q11', title: 'Catch up with Trixy');
      await db.todoDao.setCurrentActionText('q11', 'Call Trixy');
      await seedWait('q11', 'q11-trixy');
      expect(await nextIds(), isNot(contains('q11')));

      await (db.delete(db.todoTags)
            ..where((tt) => tt.todoId.equals('q11')))
          .go();

      expect(await nextIds(), contains('q11'));
    });

    test('the rule holds under a context-tag filter', () async {
      const ctxTagId = 'ctx-home';
      await db.tagDao.upsertTag(const TagsCompanion(
        id: Value(ctxTagId),
        name: Value('Home'),
        type: Value('context'),
        userId: Value(_userId),
      ));

      // A wait whose follow-up is not due stays off the filtered Next.
      await _insertTodo(db, id: 'q12', title: 'Hear back from Dave');
      await db.todoDao.setCurrentActionText('q12', 'Email Dave');
      await seedWait('q12', 'q12-dave');
      await db.tagDao.assignTag('q12', ctxTagId, _userId);

      // The same wait on its follow-up day is on the filtered Next.
      await _insertTodo(db, id: 'q13', title: 'Catch up with Trixy');
      await seedActionWithTimeContext(
        'q13',
        context: TimeContext.create(fromDate: DateTime(2026, 12, 14)),
      );
      await seedWait('q13', 'q13-trixy');
      await db.tagDao.assignTag('q13', ctxTagId, _userId);

      final ids = (await db.todoDao
              .watchNext(
                  filter: OutcomeFilter(labelTagIds: {ctxTagId}),
                  followUpDay: day)
              .first)
          .map((t) => t.id)
          .toSet();
      expect(ids, isNot(contains('q12')),
          reason: 'the filtered Next follows the same rule');
      expect(ids, contains('q13'));
    });

  });

  group('TodoDao — getNextExcludingPersonTagged', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    test('returns non-done, intent=next todos with no person tag',
        () async {
      await _insertTodo(db, id: 'nx1', title: 'Plain next');

      final items =
          await db.todoDao.getNextExcludingPersonTagged();
      expect(items.map((t) => t.id), ['nx1']);
    });

    test('excludes todos that carry any person-typed tag', () async {
      await _insertTodo(db, id: 'nx2', title: 'Delegated next');
      await _insertPersonTag(db, id: 'pa', name: 'Alice');
      await db.tagDao.assignTag('nx2', 'pa', _userId);

      final items =
          await db.todoDao.getNextExcludingPersonTagged();
      expect(items.any((t) => t.id == 'nx2'), isFalse);
    });

    test('does NOT exclude todos that carry only non-person tags '
        '(project / context)', () async {
      await _insertTodo(db, id: 'nx3', title: 'Project-tagged next');
      await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('proj-tag'),
        name: Value('Garage'),
        type: Value('project'),
        userId: Value(_userId),
      ));
      await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('ctx-tag'),
        name: Value('Home'),
        type: Value('context'),
        userId: Value(_userId),
      ));
      await db.tagDao.assignTag('nx3', 'proj-tag', _userId);
      await db.tagDao.assignTag('nx3', 'ctx-tag', _userId);

      final items =
          await db.todoDao.getNextExcludingPersonTagged();
      expect(items.map((t) => t.id), contains('nx3'));
    });

    test('excludes todos that carry both person and non-person tags',
        () async {
      await _insertTodo(db, id: 'nx8', title: 'Delegated + project-tagged');
      await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('proj-tag-mix'),
        name: Value('Garage'),
        type: Value('project'),
        userId: Value(_userId),
      ));
      await _insertPersonTag(db, id: 'pa-mix', name: 'Alice');
      await db.tagDao.assignTag('nx8', 'proj-tag-mix', _userId);
      await db.tagDao.assignTag('nx8', 'pa-mix', _userId);

      final items =
          await db.todoDao.getNextExcludingPersonTagged();
      expect(items.any((t) => t.id == 'nx8'), isFalse);
    });

    test('excludes Inbox Captures, done, and non-next-intent todos', () async {
      // Inbox Capture
      await db.captureDao.insertCapture(CapturesCompanion(
        id: const Value('nx4'),
        title: const Value('Unclarified'),
        userId: const Value(_userId),
        createdAt: Value(DateTime.now()),
      ));
      await _insertPersonTag(db, id: 'pnx4', name: 'Dana');
      await db.captureDao.assignTagHint('nx4', 'pnx4', _userId);
      // Done
      await _insertTodo(db, id: 'nx5', title: 'Done');
      await db.todoDao.markDone('nx5');
      // Maybe-intent
      await _insertTodo(db, id: 'nx6', title: 'Maybe');
      await db.todoDao.deferTaskToMaybe('nx6');
      // Trash-intent
      await _insertTodo(db, id: 'nx7', title: 'Trash');
      await db.todoDao.setIntent('nx7', Intent.trash);

      final items =
          await db.todoDao.getNextExcludingPersonTagged();
      final ids = items.map((t) => t.id).toSet();
      expect(ids, isNot(contains('nx4')));
      expect(ids, isNot(contains('nx5')));
      expect(ids, isNot(contains('nx6')));
      expect(ids, isNot(contains('nx7')));
    });

    test('returns empty list when no matching todos exist', () async {
      final items =
          await db.todoDao.getNextExcludingPersonTagged();
      expect(items, isEmpty);
    });
  });

  group('TodoDao — markDone', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    test('markDone sets done_at', () async {
      await _insertTodo(db, id: 'md1', title: 'Task MD1');
      final now = DateTime(2024, 6, 1, 12, 0, 0);
      await db.todoDao.markDone('md1', now: now);

      final row = await db.todoDao.getTodo('md1');
      expect(row?.doneAt, isNotNull);
    });

    test('watchDone returns done tasks ordered by done_at DESC', () async {
      await _insertTodo(db, id: 'wd1', title: 'First done');
      await _insertTodo(db, id: 'wd2', title: 'Second done');
      final t1 = DateTime(2024, 6, 1, 10, 0, 0);
      final t2 = DateTime(2024, 6, 2, 10, 0, 0);
      await db.todoDao.markDone('wd1', now: t1);
      await db.todoDao.markDone('wd2', now: t2);

      final items = await db.todoDao.watchDone().first;
      expect(items.length, 2);
      expect(items.first.id, 'wd2'); // most recent first
      expect(items.last.id, 'wd1');
    });

    test('watchNext excludes done tasks', () async {
      await _insertTodo(db, id: 'na1', title: 'Active next action');
      await _insertTodo(db, id: 'na2', title: 'Done next action');
      await db.todoDao.markDone('na2');

      final items = await db.todoDao.watchNext().first;
      expect(items.length, 1);
      expect(items.first.id, 'na1');
    });

    test('watchNext excludes trashed tasks (#278)', () async {
      await _insertTodo(db, id: 'tn1', title: 'Active');
      await _insertTodo(db, id: 'tn2', title: 'Trashed');
      await db.todoDao.setIntent('tn2', Intent.trash);

      final items = await db.todoDao.watchNext().first;
      expect(items.map((t) => t.id), ['tn1']);
    });

    test('watchNext excludes trashed tasks even with tag filter (#278)',
        () async {
      await _insertTodo(db, id: 'tnt1', title: 'Active');
      await _insertTodo(db, id: 'tnt2', title: 'Trashed');
      const tagId = 'ctx-tag';
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value(tagId),
        name: const Value('context'),
        type: const Value('context'),
        userId: const Value(_userId),
      ));
      await db.tagDao.assignTag('tnt1', tagId, _userId);
      await db.tagDao.assignTag('tnt2', tagId, _userId);
      await db.todoDao.setIntent('tnt2', Intent.trash);

      final items = await db.todoDao
          .watchNext(filter: const OutcomeFilter(labelTagIds: {tagId}))
          .first;
      expect(items.map((t) => t.id), ['tnt1']);
    });

    test('watchDone excludes trashed tasks even when doneAt is set (#278)',
        () async {
      await _insertTodo(db, id: 'td1', title: 'Done');
      await _insertTodo(db, id: 'td2', title: 'Done then trashed');
      await db.todoDao.markDone('td1');
      await db.todoDao.markDone('td2');
      await db.todoDao.setIntent('td2', Intent.trash);

      final items = await db.todoDao.watchDone().first;
      expect(items.map((t) => t.id), ['td1']);
    });

    test('watchDone with one tagId returns only the Outcomes carrying it',
        () async {
      await _insertContextTag(db, id: 'ctx1', name: 'Home');
      await _insertTodo(db, id: 'wdt1', title: 'Carrying the Label');
      await _insertTodo(db, id: 'wdt2', title: 'Carrying nothing');
      await db.todoDao.markDone('wdt1');
      await db.todoDao.markDone('wdt2');
      await db.tagDao.assignTag('wdt1', 'ctx1', _userId);

      final items = await db.todoDao
          .watchDone(filter: const OutcomeFilter(labelTagIds: {'ctx1'}))
          .first;
      expect(items.map((t) => t.id), ['wdt1']);
    });

    test('watchDone with two tagIds uses AND semantics', () async {
      await _insertContextTag(db, id: 'ctx1', name: 'Home');
      await _insertContextTag(db, id: 'ctx2', name: 'Errands');
      await _insertTodo(db, id: 'wdt3', title: 'Carrying both');
      await _insertTodo(db, id: 'wdt4', title: 'Carrying one');
      await db.todoDao.markDone('wdt3');
      await db.todoDao.markDone('wdt4');
      await db.tagDao.assignTag('wdt3', 'ctx1', _userId);
      await db.tagDao.assignTag('wdt3', 'ctx2', _userId);
      await db.tagDao.assignTag('wdt4', 'ctx1', _userId);

      final items = await db.todoDao
          .watchDone(
              filter: const OutcomeFilter(labelTagIds: {'ctx1', 'ctx2'}))
          .first;
      expect(items.map((t) => t.id), ['wdt3']);
    });

    test('watchDone with a tagId keeps the newest-completed-first order',
        () async {
      await _insertContextTag(db, id: 'ctx1', name: 'Home');
      await _insertTodo(db, id: 'wdt5', title: 'Carrying, done first');
      await _insertTodo(db, id: 'wdt6', title: 'Carrying, done last');
      await db.todoDao
          .markDone('wdt5', now: DateTime.utc(2024, 6, 1, 10));
      await db.todoDao
          .markDone('wdt6', now: DateTime.utc(2024, 6, 2, 10));
      await db.tagDao.assignTag('wdt5', 'ctx1', _userId);
      await db.tagDao.assignTag('wdt6', 'ctx1', _userId);

      final items = await db.todoDao
          .watchDone(filter: const OutcomeFilter(labelTagIds: {'ctx1'}))
          .first;
      expect(items.map((t) => t.id).toList(), ['wdt6', 'wdt5']);
    });

    test('watchDone re-emits when a Label is added to an Outcome', () async {
      await _insertContextTag(db, id: 'ctx1', name: 'Home');
      await _insertTodo(db, id: 'wdt7', title: 'Done, untagged for now');
      await db.todoDao.markDone('wdt7');

      // One subscription: two `.first` calls would build fresh streams and
      // hide any reactivity bug.
      final ids = db.todoDao
          .watchDone(filter: const OutcomeFilter(labelTagIds: {'ctx1'}))
          .map((rows) => rows.map((t) => t.id).toList());
      final expectation = expectLater(ids, emitsInOrder([<String>[], ['wdt7']]));

      // Let the opening SELECT emit before the write.
      await pumpEventQueue();

      await db.tagDao.assignTag('wdt7', 'ctx1', _userId);

      await expectation;
    });
  });

  group('TodoDao — watchTrash', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    test('returns only intent=trash rows, including completed ones', () async {
      await _insertTodo(db, id: 'tr1', title: 'Trashed');
      await db.todoDao.setIntent('tr1', Intent.trash);
      await _insertTodo(db, id: 'tr2', title: 'Done then trashed');
      await db.todoDao.markDone('tr2');
      await db.todoDao.setIntent('tr2', Intent.trash);
      await _insertTodo(db, id: 'tr3', title: 'Active');
      await _insertTodo(db, id: 'tr4', title: 'Done, not trashed');
      await db.todoDao.markDone('tr4');

      final items = await db.todoDao.watchTrash().first;
      expect(items.map((t) => t.id).toSet(), {'tr1', 'tr2'});
    });

    test(
        'completed-then-trashed surfaces in watchTrash, not watchDone '
        '(#278 mirror — Done and Trash are disjoint)', () async {
      await _insertTodo(db, id: 'tr5', title: 'Done then trashed');
      await db.todoDao.markDone('tr5');
      await db.todoDao.setIntent('tr5', Intent.trash);

      final trash = await db.todoDao.watchTrash().first;
      final done = await db.todoDao.watchDone().first;
      expect(trash.map((t) => t.id), contains('tr5'));
      expect(done.map((t) => t.id), isNot(contains('tr5')));
    });

    test('orders newest-trashed first (last_clarified_at DESC)', () async {
      await _insertTodo(db, id: 'tr6', title: 'Trashed first');
      await _insertTodo(db, id: 'tr7', title: 'Trashed second');
      await db.todoDao
          .setIntent('tr6', Intent.trash, now: DateTime.utc(2026, 6, 1));
      await db.todoDao
          .setIntent('tr7', Intent.trash, now: DateTime.utc(2026, 6, 2));

      final items = await db.todoDao.watchTrash().first;
      expect(items.map((t) => t.id).toList(), ['tr7', 'tr6']);
    });

    test('NULL last_clarified_at falls back to updated_at / created_at',
        () async {
      // Legacy row predating the stamp: trashed via a direct write, no
      // last_clarified_at. Must still sort (by updated_at) instead of
      // clumping at one end.
      await db.into(db.todos).insert(TodosCompanion(
        id: const Value('tr8'),
        title: const Value('Legacy trashed'),
        intent: const Value('trash'),
        userId: const Value(_userId),
        createdAt: Value(DateTime.utc(2026, 5, 1)),
        updatedAt: Value(DateTime.utc(2026, 5, 2)),
      ));
      await _insertTodo(db, id: 'tr9', title: 'Freshly trashed');
      await db.todoDao
          .setIntent('tr9', Intent.trash, now: DateTime.utc(2026, 6, 1));

      final items = await db.todoDao.watchTrash().first;
      expect(items.map((t) => t.id).toList(), ['tr9', 'tr8']);
    });

    test('watchTrash with one tagId returns only the Outcomes carrying it',
        () async {
      await _insertContextTag(db, id: 'ctx1', name: 'Home');
      await _insertTodo(db, id: 'trt1', title: 'Carrying the Label');
      await _insertTodo(db, id: 'trt2', title: 'Carrying nothing');
      await db.todoDao.setIntent('trt1', Intent.trash);
      await db.todoDao.setIntent('trt2', Intent.trash);
      await db.tagDao.assignTag('trt1', 'ctx1', _userId);

      final items = await db.todoDao
          .watchTrash(filter: const OutcomeFilter(labelTagIds: {'ctx1'}))
          .first;
      expect(items.map((t) => t.id), ['trt1']);
    });

    test('watchTrash with two tagIds uses AND semantics', () async {
      await _insertContextTag(db, id: 'ctx1', name: 'Home');
      await _insertContextTag(db, id: 'ctx2', name: 'Errands');
      await _insertTodo(db, id: 'trt3', title: 'Carrying both');
      await _insertTodo(db, id: 'trt4', title: 'Carrying one');
      await db.todoDao.setIntent('trt3', Intent.trash);
      await db.todoDao.setIntent('trt4', Intent.trash);
      await db.tagDao.assignTag('trt3', 'ctx1', _userId);
      await db.tagDao.assignTag('trt3', 'ctx2', _userId);
      await db.tagDao.assignTag('trt4', 'ctx1', _userId);

      final items = await db.todoDao
          .watchTrash(
              filter: const OutcomeFilter(labelTagIds: {'ctx1', 'ctx2'}))
          .first;
      expect(items.map((t) => t.id), ['trt3']);
    });

    test('watchTrash with a tagId keeps the newest-trashed-first order',
        () async {
      await _insertContextTag(db, id: 'ctx1', name: 'Home');
      await _insertTodo(db, id: 'trt5', title: 'Carrying, trashed first');
      await _insertTodo(db, id: 'trt6', title: 'Carrying, trashed last');
      await db.todoDao
          .setIntent('trt5', Intent.trash, now: DateTime.utc(2026, 6, 1));
      await db.todoDao
          .setIntent('trt6', Intent.trash, now: DateTime.utc(2026, 6, 2));
      await db.tagDao.assignTag('trt5', 'ctx1', _userId);
      await db.tagDao.assignTag('trt6', 'ctx1', _userId);

      final items = await db.todoDao
          .watchTrash(filter: const OutcomeFilter(labelTagIds: {'ctx1'}))
          .first;
      expect(items.map((t) => t.id).toList(), ['trt6', 'trt5']);
    });

    test('watchTrash re-emits when a Label is added to an Outcome', () async {
      await _insertContextTag(db, id: 'ctx1', name: 'Home');
      await _insertTodo(db, id: 'trt7', title: 'Trashed, untagged for now');
      await db.todoDao.setIntent('trt7', Intent.trash);

      // One subscription: two `.first` calls would build fresh streams and
      // hide any reactivity bug.
      final ids = db.todoDao
          .watchTrash(filter: const OutcomeFilter(labelTagIds: {'ctx1'}))
          .map((rows) => rows.map((t) => t.id).toList());
      final expectation = expectLater(ids, emitsInOrder([<String>[], ['trt7']]));

      // Let the opening SELECT emit before the write.
      await pumpEventQueue();

      await db.tagDao.assignTag('trt7', 'ctx1', _userId);

      await expectation;
    });
  });

  group('TodoDao — setIntent / deferTaskToMaybe', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    test('deferTaskToMaybe sets intent to maybe', () async {
      await _insertTodo(db, id: 'i1', title: 'Task I1');
      await db.todoDao.deferTaskToMaybe('i1');

      final row = await db.todoDao.getTodo('i1');
      expect(row?.intent, 'maybe');
    });

    test('setIntent updates intent and bumps updated_at', () async {
      await _insertTodo(db, id: 'i2', title: 'Task I2');
      final before = (await db.todoDao.getTodo('i2'))?.updatedAt;
      await db.todoDao.setIntent('i2', Intent.trash);

      final row = await db.todoDao.getTodo('i2');
      expect(row?.intent, 'trash');
      // updated_at should be set (may equal or be after before)
      expect(row?.updatedAt, isNotNull);
      if (before != null) {
        expect(row!.updatedAt!.isAfter(before) || row.updatedAt == before, isTrue);
      }
    });

  });

  group('TodoDao — updateFields', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    test('updates title and notes', () async {
      await _insertTodo(db, id: 'u1', title: 'Original');
      await db.todoDao.updateFields('u1', title: 'Updated', notes: 'Some notes');

      final row = await db.todoDao.getTodo('u1');
      expect(row?.title, 'Updated');
      expect(row?.notes, 'Some notes');
    });

    test('title change stamps lastClarifiedAt', () async {
      await _insertTodo(db, id: 'u2', title: 'Original');
      await db.todoDao.updateFields('u2', title: 'Renamed');

      final row = await db.todoDao.getTodo('u2');
      expect(row?.lastClarifiedAt, isNotNull);
    });

    test('clearDueDate stamps lastClarifiedAt', () async {
      await _insertTodo(db, id: 'u4', title: 'Task');
      // Set then immediately clear due date; both calls should stamp lastClarifiedAt.
      final due = DateTime.now().add(const Duration(days: 1));
      await db.todoDao.updateFields('u4', dueDate: due);
      await db.todoDao.updateFields('u4', clearDueDate: true);

      final row = await db.todoDao.getTodo('u4');
      expect(row?.lastClarifiedAt, isNotNull);
    });
  });

  group('TodoDao — Outcome Priority', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    /// The stored number, read off the raw row: `getTodo` projects a row and
    /// may coalesce Action-grain values over it.
    Future<int?> storedPriority(String id) async {
      final row = await (db.select(db.todos)..where((t) => t.id.equals(id)))
          .getSingle();
      return row.priority;
    }

    test('an Outcome inserted without a Priority has none', () async {
      await db.todoDao.insertOutcome(
        id: 'p0',
        title: 'No Priority',
        userId: _userId,
      );

      expect(await storedPriority('p0'), isNull);
    });

    test('an Outcome inserted with a Priority stores it', () async {
      await db.todoDao.insertOutcome(
        id: 'p0b',
        title: 'High Priority',
        userId: _userId,
        priority: OutcomePriority.high,
      );

      expect(await storedPriority('p0b'), 1);
    });

    test('setting, changing and clearing a Priority store the right value',
        () async {
      await _insertTodo(db, id: 'p1', title: 'Task');

      await db.todoDao.updateFields('p1', priority: OutcomePriority.high);
      expect(await storedPriority('p1'), 1);

      await db.todoDao.updateFields('p1', priority: OutcomePriority.low);
      expect(await storedPriority('p1'), 3);

      await db.todoDao.updateFields('p1', clearPriority: true);
      expect(await storedPriority('p1'), isNull);
    });

    test('setting and clearing a Priority stamp lastClarifiedAt', () async {
      await _insertTodo(db, id: 'p2', title: 'Task');
      await (db.update(db.todos)..where((t) => t.id.equals('p2')))
          .write(const TodosCompanion(lastClarifiedAt: Value(null)));

      await db.todoDao.updateFields('p2', priority: OutcomePriority.medium);
      expect((await db.todoDao.getTodo('p2'))?.lastClarifiedAt, isNotNull);

      await (db.update(db.todos)..where((t) => t.id.equals('p2')))
          .write(const TodosCompanion(lastClarifiedAt: Value(null)));
      await db.todoDao.updateFields('p2', clearPriority: true);
      expect((await db.todoDao.getTodo('p2'))?.lastClarifiedAt, isNotNull);
    });

    test('an edit to another field leaves the Priority alone', () async {
      await _insertTodo(db, id: 'p3', title: 'Task');
      await db.todoDao.updateFields('p3', priority: OutcomePriority.medium);

      await db.todoDao.updateFields('p3', title: 'Renamed');

      expect(await storedPriority('p3'), 2);
    });
  });

  group('TodoDao — restore via applyRouting', () {
    // Restore has no bespoke DAO method: the task-detail surface routes
    // through applyRouting(nextAction | maybe), whose forward matrix already
    // sets the intent, clears done_at, and stamps last_clarified_at.
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    test('done → applyRouting(nextAction) restores and stamps lastClarifiedAt',
        () async {
      // Restoring a done/trashed Outcome is an Intent edit (sets
      // intent='next', clears done_at) — a clarifying micro-act.
      await _insertTodo(db, id: 'res1', title: 'Task');
      await db.todoDao.markDone('res1');
      // Wipe the stamp set by markDone so we can verify restore stamps too.
      await (db.update(db.todos)..where((t) => t.id.equals('res1')))
          .write(const TodosCompanion(lastClarifiedAt: Value(null)));

      await db.todoDao.applyRouting('res1', to: RoutingKind.nextAction);

      final row = await db.todoDao.getTodo('res1');
      expect(row?.lastClarifiedAt, isNotNull);
      expect(row?.intent, 'next');
      expect(row?.doneAt, isNull);
    });

    /// An Outcome whose current Action carries an estimate and a one-time Time
    /// context. Returns that Action's id.
    Future<String> seedWithAction(String id) async {
      await _insertTodo(db, id: id, title: 'Task');
      await db.todoDao.setCurrentActionText(id, 'Do the thing');
      final action = (await db.actionDao.getCurrentAction(id))!;
      await (db.update(db.actions)..where((a) => a.id.equals(action.id)))
          .write(const ActionsCompanion(
        timeEstimate: Value(25),
        timeContext: Value('{"from":"2026-07-30"}'),
      ));
      return action.id;
    }

    Future<Action> actionRow(String actionId) =>
        (db.select(db.actions)..where((a) => a.id.equals(actionId)))
            .getSingle();

    for (final (to, intent) in [
      (RoutingKind.nextAction, 'next'),
      (RoutingKind.maybe, 'maybe'),
    ]) {
      test('done → applyRouting(${to.name}, reopenActionClosedByDone) makes '
          'the Action Done closed current again', () async {
        final actionId = await seedWithAction('res2');
        await db.todoDao.applyRouting('res2', to: RoutingKind.done);

        await db.todoDao
            .applyRouting('res2', to: to, reopenActionClosedByDone: true);

        final row = await db.todoDao.getTodo('res2');
        expect(row?.intent, intent);
        expect(row?.doneAt, isNull);
        final current = await db.actionDao.getCurrentAction('res2');
        expect(current?.id, actionId);
        expect(current?.doneAt, isNull);
        expect(current?.timeEstimate, 25);
        expect(current?.timeContext, '{"from":"2026-07-30"}');
      });
    }

    test('markDone is undone the same way', () async {
      final actionId = await seedWithAction('res3');
      await db.todoDao.markDone('res3');

      await db.todoDao.applyRouting('res3',
          to: RoutingKind.nextAction, reopenActionClosedByDone: true);

      expect((await db.actionDao.getCurrentAction('res3'))?.id, actionId);
    });

    test('an Action finished before the Outcome was done stays done', () async {
      final actionId = await seedWithAction('res4');
      await db.actionDao.completeCurrentAction('res4');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await db.todoDao.markDone('res4');

      await db.todoDao.applyRouting('res4',
          to: RoutingKind.nextAction, reopenActionClosedByDone: true);

      expect(await db.actionDao.getCurrentAction('res4'), isNull);
      expect((await actionRow(actionId)).role, 'done');
    });

    test('without reopenActionClosedByDone the Action stays done', () async {
      final actionId = await seedWithAction('res5');
      await db.todoDao.applyRouting('res5', to: RoutingKind.done);

      await db.todoDao.applyRouting('res5', to: RoutingKind.nextAction);

      expect(await db.actionDao.getCurrentAction('res5'), isNull);
      expect((await actionRow(actionId)).role, 'done');
    });

    test('reopenActionClosedByDone is refused outside Next and Someday',
        () async {
      await seedWithAction('res6');

      await expectLater(
        db.todoDao.applyRouting('res6',
            to: RoutingKind.trash, reopenActionClosedByDone: true),
        throwsArgumentError,
      );
      expect((await db.todoDao.getTodo('res6'))?.intent, 'next');
    });
  });

  group('TodoDao — stampLastClarifiedAt', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    test('stamps lastClarifiedAt on the todo', () async {
      await _insertTodo(db, id: 's1', title: 'Task S1');
      await db.todoDao.stampLastClarifiedAt('s1');

      final row = await db.todoDao.getTodo('s1');
      expect(row?.lastClarifiedAt, isNotNull);
    });
  });

  group('TodoDao — applyRouting (forward matrix)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    test('nextAction: intent=next, done_at=null, '
        'current Action set when provided', () async {
      await _insertTodo(db, id: 'r1', title: 'Task');
      await db.todoDao.applyRouting(
        'r1',
        to: RoutingKind.nextAction,
        actionText: 'Buy milk',
      );

      final row = await db.todoDao.getTodo('r1');
      expect(row?.intent, 'next');
      expect(row?.doneAt, isNull);
      expect((await db.actionDao.getCurrentAction('r1'))?.actionText,
          'Buy milk');
      expect(row?.lastClarifiedAt, isNotNull);
    });

    test('waitingFor: intent=next, done_at=null, '
        'current Action set when provided', () async {
      await _insertTodo(db, id: 'r2', title: 'Task');
      await db.todoDao.applyRouting(
        'r2',
        to: RoutingKind.waitingFor,
        actionText: 'Wait for Alice',
      );

      final row = await db.todoDao.getTodo('r2');
      expect(row?.intent, 'next');
      expect(row?.doneAt, isNull);
      expect((await db.actionDao.getCurrentAction('r2'))?.actionText,
          'Wait for Alice');
    });

    test('maybe: intent=maybe, done_at=null, '
        'current Action untouched', () async {
      await _insertTodo(db, id: 'r3', title: 'Task');
      await db.todoDao.setCurrentActionText('r3', 'preserved');

      await db.todoDao.applyRouting(
        'r3',
        to: RoutingKind.maybe,
      );

      final row = await db.todoDao.getTodo('r3');
      expect(row?.intent, 'maybe');
      expect(row?.doneAt, isNull);
      expect((await db.actionDao.getCurrentAction('r3'))?.actionText,
          'preserved',
          reason: 'routing to maybe leaves the current Action standing');
    });

    test('done: done_at=now, intent left as-is, and the '
        'completion cascade completes the current Action', () async {
      await _insertTodo(db, id: 'r4', title: 'Task');
      // A **real current Action** so `done` actually runs the completion
      // cascade — with an Actionless Outcome the assertion below would hold
      // for the wrong reason, no cascade having run at all.
      await (db.update(db.todos)..where((t) => t.id.equals('r4'))).write(
        const TodosCompanion(intent: Value('maybe')),
      );
      await db.actionDao.setCurrentAction('r4', 'finish it');

      await db.todoDao.applyRouting(
        'r4',
        to: RoutingKind.done,
      );

      final row = await db.todoDao.getTodo('r4');
      expect(row?.intent, 'maybe', reason: 'done leaves intent untouched');
      expect(row?.doneAt, isNotNull);
      expect(await db.actionDao.getCurrentAction('r4'), isNull,
          reason: 'the cascade completed the current Action');
    });

    test('trash: intent=trash, done_at=null', () async {
      await _insertTodo(db, id: 'r5', title: 'Task');
      await db.todoDao.applyRouting(
        'r5',
        to: RoutingKind.trash,
      );

      final row = await db.todoDao.getTodo('r5');
      expect(row?.intent, 'trash');
      expect(row?.doneAt, isNull);
    });
  });

  group('TodoDao — applyRouting (cleanup rule: doneAt invariant)', () {
    // Single source of truth for the invariant: any non-Done, non-Trash route
    // clears doneAt if set. Done refreshes; Trash preserves history.
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    Future<void> seedDone(String id) async {
      await _insertTodo(db, id: id, title: 'Task');
      await db.todoDao.applyRouting(id, to: RoutingKind.done);
      expect((await db.todoDao.getTodo(id))?.doneAt, isNotNull);
    }

    test('done → nextAction clears done_at', () async {
      await seedDone('c1');
      await db.todoDao.applyRouting(
        'c1',
        to: RoutingKind.nextAction,
      );
      expect((await db.todoDao.getTodo('c1'))?.doneAt, isNull);
    });

    test('done → trash preserves done_at (Trash is historical, not "undo")',
        () async {
      await seedDone('c4');
      final beforeDone = (await db.todoDao.getTodo('c4'))?.doneAt;
      await db.todoDao.applyRouting(
        'c4',
        to: RoutingKind.trash,
      );
      final row = await db.todoDao.getTodo('c4');
      expect(row?.intent, 'trash');
      expect(row?.doneAt, equals(beforeDone),
          reason: 'trash must not erase the done timestamp');
    });

    test('done → done refreshes done_at to a new timestamp', () async {
      await seedDone('c5');
      final beforeStr = (await db.todoDao.getTodo('c5'))?.doneAt;
      expect(beforeStr, isNotNull);
      final beforeDone = DateTime.parse(beforeStr!);
      final later = beforeDone.add(const Duration(seconds: 1));
      await db.todoDao.applyRouting(
        'c5',
        to: RoutingKind.done,
        now: later,
      );
      final afterStr = (await db.todoDao.getTodo('c5'))?.doneAt;
      expect(afterStr, isNotNull);
      final afterDone = DateTime.parse(afterStr!);
      expect(afterDone.isAfter(beforeDone), isTrue,
          reason: 'done_at should be refreshed to a new timestamp');
    });

    test('routes other than done never set done_at on an undone todo',
        () async {
      Future<void> assertDoneAtNullAfter(String id, RoutingKind to) async {
        await _insertTodo(db, id: id, title: 'Task');
        await db.todoDao.applyRouting(id, to: to);
        expect((await db.todoDao.getTodo(id))?.doneAt, isNull);
      }

      await assertDoneAtNullAfter('u1', RoutingKind.nextAction);
      await assertDoneAtNullAfter('u2', RoutingKind.waitingFor);
      await assertDoneAtNullAfter('u3', RoutingKind.maybe);
      await assertDoneAtNullAfter('u4', RoutingKind.trash);
    });
  });

  group('TodoDao — applyRouting (transitions)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    test('trash → nextAction resets intent to next', () async {
      await _insertTodo(db, id: 't2', title: 'Task');
      await db.todoDao.applyRouting('t2', to: RoutingKind.trash);
      expect((await db.todoDao.getTodo('t2'))?.intent, 'trash');

      await db.todoDao.applyRouting(
        't2',
        to: RoutingKind.nextAction,
      );

      final row = await db.todoDao.getTodo('t2');
      expect(row?.intent, 'next');
      expect(row?.doneAt, isNull);
    });

    test('trash → maybe sets intent, clears done_at, stamps last_clarified_at',
        () async {
      // Restore-to-Someday/Maybe of a completed-then-trashed Outcome: the
      // cleanup invariant clears done_at so the row projects onto the Maybe
      // List (whose predicate requires done_at IS NULL), not onto Done.
      await _insertTodo(db, id: 't2m', title: 'Task');
      await db.todoDao.markDone('t2m');
      await db.todoDao.applyRouting('t2m', to: RoutingKind.trash);
      expect((await db.todoDao.getTodo('t2m'))?.doneAt, isNotNull,
          reason: 'trash preserves the completion record');

      await db.todoDao.applyRouting('t2m', to: RoutingKind.maybe);

      final row = await db.todoDao.getTodo('t2m');
      expect(row?.intent, 'maybe');
      expect(row?.doneAt, isNull);
      expect(row?.lastClarifiedAt, isNotNull);
      final maybe = await db.todoDao.watchSomedayMaybe().first;
      expect(maybe.map((t) => t.id), contains('t2m'));
    });

    test('trash → nextAction preserves person tags (orthogonality)',
        () async {
      // A delegated Outcome restored out of Trash keeps its PersonBlocker,
      // so it correctly resurfaces on Waiting For too.
      await _insertTodo(db, id: 't2p', title: 'Delegated, trashed');
      await _insertPersonTag(db, id: 't2p-trixy', name: 'Trixy');
      await db.tagDao.assignTag('t2p', 't2p-trixy', _userId);
      await db.todoDao.applyRouting('t2p', to: RoutingKind.trash);

      await db.todoDao.applyRouting('t2p', to: RoutingKind.nextAction);

      expect(await db.todoDao.getPersonTagIdsForTodo('t2p'),
          contains('t2p-trixy'));
    });

    test(
        'restored actionless PersonBlocked Outcome lands on Waiting For, '
        'not Next (excluded quadrant — intended, not a restore bug)',
        () async {
      await _insertTodo(db, id: 't2w', title: 'Hear back from Dave');
      await _insertPersonTag(db, id: 't2w-dave', name: 'Dave');
      await db.tagDao.assignTag('t2w', 't2w-dave', _userId);
      await db.todoDao.applyRouting('t2w', to: RoutingKind.trash);

      await db.todoDao.applyRouting('t2w', to: RoutingKind.nextAction);

      final next = await db.todoDao.watchNext().first;
      final waiting = await db.todoDao.watchPersonTagged().first;
      expect(next.any((t) => t.id == 't2w'), isFalse,
          reason: 'actionless+PersonBlocked stays off Next after restore');
      expect(waiting.map((t) => t.id), contains('t2w'));
    });

    test('maybe → nextAction resets intent to next', () async {
      await _insertTodo(db, id: 't3', title: 'Task');
      await db.todoDao.applyRouting('t3', to: RoutingKind.maybe);

      await db.todoDao.applyRouting(
        't3',
        to: RoutingKind.nextAction,
        actionText: 'Do it',
      );

      final row = await db.todoDao.getTodo('t3');
      expect(row?.intent, 'next');
      expect((await db.actionDao.getCurrentAction('t3'))?.actionText, 'Do it');
    });

    test('waitingFor → nextAction preserves person tags (orthogonality)',
        () async {
      // Person tags are independent of intent — a delegated task can have
      // an action route applied to it without losing its delegate. The
      // picker is the only path that mutates person tags.
      await _insertTodo(db, id: 't4', title: 'Task');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      await db.tagDao.assignTag('t4', 'alice', _userId);

      await db.todoDao.applyRouting(
        't4',
        to: RoutingKind.waitingFor,
      );
      expect(await db.todoDao.getPersonTagIdsForTodo('t4'),
          contains('alice'));

      // Transitioning to nextAction without explicit `personTagIds` leaves
      // the delegate intact.
      await db.todoDao.applyRouting(
        't4',
        to: RoutingKind.nextAction,
      );

      final tagIds = await db.todoDao.getPersonTagIdsForTodo('t4');
      expect(tagIds, contains('alice'),
          reason: 'person tags survive an intent-only transition');
    });

    test('waitingFor → waitingFor overwrites person tags when provided',
        () async {
      await _insertTodo(db, id: 't5', title: 'Task');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      await _insertPersonTag(db, id: 'bob', name: 'Bob');
      await db.tagDao.assignTag('t5', 'alice', _userId);

      await db.todoDao.applyRouting(
        't5',
        to: RoutingKind.waitingFor,
        actionText: 'Ping Bob',
        personTagIds: {'bob'},
        userId: _userId,
      );

      final tagIds = await db.todoDao.getPersonTagIdsForTodo('t5');
      expect(tagIds, equals({'bob'}));
      expect(
          (await db.actionDao.getCurrentAction('t5'))?.actionText, 'Ping Bob');
    });

    test('non-waitingFor transitions leave person tags untouched', () async {
      // Pre-existing person tag from import / sync.
      await _insertTodo(db, id: 't6', title: 'Task');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      await db.tagDao.assignTag('t6', 'alice', _userId);

      // maybe → nextAction must not drop pre-existing person tags.
      await db.todoDao.applyRouting('t6', to: RoutingKind.maybe);
      await db.todoDao.applyRouting(
        't6',
        to: RoutingKind.nextAction,
      );

      expect(await db.todoDao.getPersonTagIdsForTodo('t6'), contains('alice'));
    });

    test('idempotent: applying same kind twice is a net no-op', () async {
      await _insertTodo(db, id: 't8', title: 'Task');
      await db.todoDao.applyRouting('t8', to: RoutingKind.maybe);
      final after1 = await db.todoDao.getTodo('t8');

      await db.todoDao.applyRouting(
        't8',
        to: RoutingKind.maybe,
      );
      final after2 = await db.todoDao.getTodo('t8');

      expect(after2?.intent, after1?.intent);
      expect(after2?.doneAt, after1?.doneAt);
    });
  });

  group('TodoDao — setPersonTagsAndStamp', () {
    late RecordingDomainOpCapture capture;
    late GtdDatabase db;

    setUp(() {
      capture = RecordingDomainOpCapture();
      db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
    });
    tearDown(() async => db.close());

    test('on an existing Outcome it writes and reports true', () async {
      await _insertTodo(db, id: 's1', title: 'Task');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');

      final landed =
          await db.todoDao.setPersonTagsAndStamp('s1', {'alice'}, _userId);

      expect(landed, isTrue);
      expect(await db.todoDao.getPersonTagIdsForTodo('s1'), {'alice'});
      expect((await db.todoDao.getTodo('s1'))!.lastClarifiedAt, isNotNull);
    });

    test('on a deleted Outcome it writes nothing, records no ops, '
        'and reports false', () async {
      await _insertTodo(db, id: 's2', title: 'Task');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      await db.todoDao.deleteOutcome('s2');
      capture.clear();

      final landed =
          await db.todoDao.setPersonTagsAndStamp('s2', {'alice'}, _userId);

      expect(landed, isFalse);
      final links = await (db.select(db.todoTags)
            ..where((tt) => tt.todoId.equals('s2')))
          .get();
      expect(links, isEmpty);
      expect(capture.recorded, isEmpty);
    });
  });

  group('TodoDao — setPersonTagsForTodo', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    test('only touches person-typed tags, leaves other tags untouched',
        () async {
      await _insertTodo(db, id: 'p1', title: 'Task');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      // Non-person tag attached to the same todo.
      await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('ctx'),
        name: Value('Office'),
        type: Value('context'),
        userId: Value(_userId),
      ));
      await db.tagDao.assignTag('p1', 'ctx', _userId);
      await db.tagDao.assignTag('p1', 'alice', _userId);

      // Clear person tags.
      await db.todoDao.setPersonTagsForTodo('p1', const <String>{}, _userId);

      // Person tag gone, non-person tag preserved.
      expect(await db.todoDao.getPersonTagIdsForTodo('p1'), isEmpty);
      final allLinks = await (db.select(db.todoTags)
            ..where((tt) => tt.todoId.equals('p1')))
          .get();
      expect(allLinks.map((r) => r.tagId), contains('ctx'));
    });

    test('replaces existing person tags with a non-empty target set, '
        'preserves non-person tags', () async {
      await _insertTodo(db, id: 'p2', title: 'Task');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      await _insertPersonTag(db, id: 'bob', name: 'Bob');
      await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('ctx2'),
        name: Value('Home'),
        type: Value('context'),
        userId: Value(_userId),
      ));
      await db.tagDao.assignTag('p2', 'ctx2', _userId);
      await db.tagDao.assignTag('p2', 'alice', _userId);

      // Replace person tags: drop alice, add bob.
      await db.todoDao.setPersonTagsForTodo('p2', {'bob'}, _userId);

      expect(await db.todoDao.getPersonTagIdsForTodo('p2'), equals({'bob'}));
      final allLinks = await (db.select(db.todoTags)
            ..where((tt) => tt.todoId.equals('p2')))
          .get();
      final tagIds = allLinks.map((r) => r.tagId).toSet();
      expect(tagIds, contains('ctx2'),
          reason: 'non-person tag must be preserved');
      expect(tagIds, contains('bob'),
          reason: 'new person tag must be added');
      expect(tagIds, isNot(contains('alice')),
          reason: 'replaced person tag must be removed');
    });
  });

  // A Waiting For route is only reported as landed when what the user chose
  // was written. Each refusal here would otherwise commit a route that dropped
  // a choice silently: a Person who no longer exists, a follow-up date with no
  // Action to carry it, and a removal offered on an Action or a date that is
  // no longer the Outcome's. A route whose Outcome is gone is none of those —
  // there is nothing to write, so it reports false.
  group('TodoDao — applyRouting (Waiting For lands what was chosen)', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    Future<Todo> rowOf(String id) =>
        (db.select(db.todos)..where((t) => t.id.equals(id))).getSingle();

    test('a Person who no longer exists refuses the route and writes nothing',
        () async {
      await _insertTodo(db, id: 'w1', title: 'Chase the invoice');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      await _insertPersonTag(db, id: 'kim', name: 'Kim');
      await db.tagDao.assignTag('w1', 'kim', _userId);
      // The Person the picker returned is gone by the time the route commits.
      await db.tagDao.deleteTag('alice');
      final before = await rowOf('w1');

      await expectLater(
        db.todoDao.applyRouting('w1',
            to: RoutingKind.waitingFor,
            personTagIds: {'alice'},
            userId: _userId),
        throwsA(isA<StalePersonSelectionException>()),
      );

      final after = await rowOf('w1');
      expect(after.intent, before.intent);
      expect(after.lastClarifiedAt, before.lastClarifiedAt);
      expect(await db.todoDao.getPersonTagIdsForTodo('w1'), {'kim'});
    });

    test('a follow-up date no Action can carry refuses the route', () async {
      // Actionless, and a blank title: there is nothing to mint the Action
      // from, so the date the user chose cannot be written.
      await _insertTodo(db, id: 'w2', title: '   ');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      final before = await rowOf('w2');

      await expectLater(
        db.todoDao.applyRouting('w2',
            to: RoutingKind.waitingFor,
            personTagIds: {'alice'},
            followUp: FollowUpChange.set(DateTime(2026, 7, 30)),
            userId: _userId),
        throwsA(isA<FollowUpDateNotApplicableException>()),
      );

      final after = await rowOf('w2');
      expect(after.intent, before.intent);
      expect(after.lastClarifiedAt, before.lastClarifiedAt);
      expect(await db.todoDao.getPersonTagIdsForTodo('w2'), isEmpty);
      expect(await db.actionDao.getCurrentAction('w2'), isNull);
    });

    test('removing a follow-up date on an Actionless Outcome is a no-op',
        () async {
      await _insertTodo(db, id: 'w3', title: '   ');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');

      final landed = await db.todoDao.applyRouting('w3',
          to: RoutingKind.waitingFor,
          personTagIds: {'alice'},
          followUp: const FollowUpChange.remove(),
          userId: _userId);

      expect(landed, isTrue);
      expect(await db.todoDao.getPersonTagIdsForTodo('w3'), {'alice'});
      expect(await db.actionDao.getCurrentAction('w3'), isNull,
          reason: 'removing a date never mints an Action');
    });

    test('an Outcome that is gone is a no-write false, even when its Person is',
        () async {
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      // Both are gone by the time the route commits: the Outcome was
      // hard-deleted, and so was the Person the picker returned.
      await db.tagDao.deleteTag('alice');

      final landed = await db.todoDao.applyRouting('gone',
          to: RoutingKind.waitingFor,
          personTagIds: {'alice'},
          userId: _userId);

      expect(landed, isFalse,
          reason: 'a vanished subject writes nothing; it is not a refusal');
      expect(await db.select(db.actions).get(), isEmpty);
      expect(await db.select(db.todoTags).get(), isEmpty);
    });

    test('a removal bound to the Action the sheet showed lands on that Action',
        () async {
      await _insertTodo(db, id: 'w4', title: 'Chase the invoice');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      await seedCurrentAction(db,
          outcomeId: 'w4', text: 'Chase', userId: _userId);
      final shown = (await db.actionDao.getCurrentAction('w4'))!;
      await db.actionDao
          .setTimeContext(shown.id, TimeContext.create(fromDate: _shownDay));

      final landed = await db.todoDao.applyRouting('w4',
          to: RoutingKind.waitingFor,
          personTagIds: {'alice'},
          followUp: const FollowUpChange.remove(),
          shownFollowUp: ShownFollowUp(actionId: shown.id, date: _shownDay),
          userId: _userId);

      expect(landed, isTrue);
      expect(
          TimeContext.tryParse(
                  (await db.actionDao.getCurrentAction('w4'))!.timeContext)
              ?.fromDate,
          isNull);
    });

    test('a removal bound to an Action that is no longer current is refused',
        () async {
      await _insertTodo(db, id: 'w5', title: 'Chase the invoice');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      await seedCurrentAction(db,
          outcomeId: 'w5', text: 'Chase', userId: _userId);
      final shown = (await db.actionDao.getCurrentAction('w5'))!;
      await db.actionDao
          .setTimeContext(shown.id, TimeContext.create(fromDate: _shownDay));
      // A peer makes another Action current, carrying a date of its own.
      await db.actionDao
          .supersedeCurrentAction('w5', newActionText: 'Chase again');
      final replacement = (await db.actionDao.getCurrentAction('w5'))!;
      await db.actionDao.setTimeContext(
          replacement.id, TimeContext.create(fromDate: _replacementDay));
      final before = await rowOf('w5');

      await expectLater(
        db.todoDao.applyRouting('w5',
            to: RoutingKind.waitingFor,
            personTagIds: {'alice'},
            followUp: const FollowUpChange.remove(),
            shownFollowUp: ShownFollowUp(actionId: shown.id, date: _shownDay),
            userId: _userId),
        throwsA(isA<StaleFollowUpActionException>()),
      );

      final after = await rowOf('w5');
      expect(after.intent, before.intent);
      expect(after.lastClarifiedAt, before.lastClarifiedAt);
      expect(await db.todoDao.getPersonTagIdsForTodo('w5'), isEmpty);
      expect(
          TimeContext.tryParse(
                  (await db.actionDao.getCurrentAction('w5'))!.timeContext)
              ?.fromDate,
          _replacementDay,
          reason: 'the replacement Action keeps the date its own editor set');
    });

    test('a removal bound to a date the Action no longer carries is refused',
        () async {
      await _insertTodo(db, id: 'w6', title: 'Chase the invoice');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      await seedCurrentAction(db,
          outcomeId: 'w6', text: 'Chase', userId: _userId);
      final shown = (await db.actionDao.getCurrentAction('w6'))!;
      await db.actionDao
          .setTimeContext(shown.id, TimeContext.create(fromDate: _shownDay));
      // A peer moves the follow-up on the same Action while the sheet is open:
      // the Action the sheet showed is still current, carrying a date the user
      // never saw.
      await db.actionDao.setTimeContext(
          shown.id, TimeContext.create(fromDate: _replacementDay));
      final before = await rowOf('w6');

      await expectLater(
        db.todoDao.applyRouting('w6',
            to: RoutingKind.waitingFor,
            personTagIds: {'alice'},
            followUp: const FollowUpChange.remove(),
            shownFollowUp: ShownFollowUp(actionId: shown.id, date: _shownDay),
            userId: _userId),
        throwsA(isA<StaleFollowUpDateException>()),
      );

      final after = await rowOf('w6');
      expect(after.intent, before.intent);
      expect(after.lastClarifiedAt, before.lastClarifiedAt);
      expect(await db.todoDao.getPersonTagIdsForTodo('w6'), isEmpty);
      expect(
          TimeContext.tryParse(
                  (await db.actionDao.getCurrentAction('w6'))!.timeContext)
              ?.fromDate,
          _replacementDay,
          reason: 'the newer date on the Action is kept');
    });

    test('a removal bound to a date a peer has already cleared is refused',
        () async {
      await _insertTodo(db, id: 'w7', title: 'Chase the invoice');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      await seedCurrentAction(db,
          outcomeId: 'w7', text: 'Chase', userId: _userId);
      final shown = (await db.actionDao.getCurrentAction('w7'))!;
      await db.actionDao
          .setTimeContext(shown.id, TimeContext.create(fromDate: _shownDay));
      // The date the sheet showed is gone by the time the route commits. The
      // Action is still current, so nothing about it says the sheet is stale
      // but the date it offered.
      await db.actionDao.setTimeContext(shown.id, null);
      final before = await rowOf('w7');

      await expectLater(
        db.todoDao.applyRouting('w7',
            to: RoutingKind.waitingFor,
            personTagIds: {'alice'},
            followUp: const FollowUpChange.remove(),
            shownFollowUp: ShownFollowUp(actionId: shown.id, date: _shownDay),
            userId: _userId),
        throwsA(isA<StaleFollowUpDateException>()),
      );

      final after = await rowOf('w7');
      expect(after.intent, before.intent);
      expect(after.lastClarifiedAt, before.lastClarifiedAt);
      expect(await db.todoDao.getPersonTagIdsForTodo('w7'), isEmpty);
    });
  });

  group('TodoDao — a follow-up date and a named time window (#1579)', () {
    late GtdDatabase db;

    setUp(() async {
      db = _openInMemory();
      await _insertTodo(db, id: 'o1', title: 'Chase the invoice');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      await seedCurrentAction(db,
          outcomeId: 'o1', text: 'Chase', userId: _userId);
      await db.into(db.timeWindows).insert(TimeWindowsCompanion(
            id: const Value('mornings'),
            userId: const Value(_userId),
            name: const Value('Tuesday mornings'),
            hours: const Value('[{"day":2,"start":"09:00","end":"12:00"}]'),
            createdAt: Value(DateTime.utc(2026, 7, 1)),
          ));
    });
    tearDown(() async => db.close());

    Future<Action> action() async =>
        (await db.actionDao.getCurrentAction('o1'))!;

    Future<void> attachWindow(String windowId) async {
      final id = (await action()).id;
      await (db.update(db.actions)..where((a) => a.id.equals(id)))
          .write(ActionsCompanion(timeWindowId: Value(windowId)));
    }

    Future<bool> route(FollowUpChange followUp) => db.todoDao.applyRouting('o1',
        to: RoutingKind.waitingFor,
        personTagIds: {'alice'},
        followUp: followUp,
        userId: _userId);

    Future<void> expectRefusedAndUnchanged(FollowUpChange followUp) async {
      Future<Todo> outcome() =>
          (db.select(db.todos)..where((t) => t.id.equals('o1'))).getSingle();
      final before = await outcome();
      final actionBefore = await action();

      await expectLater(
          route(followUp), throwsA(isA<UnmentionedTimeWindowException>()));

      expect((await outcome()).intent, before.intent);
      expect((await outcome()).lastClarifiedAt, before.lastClarifiedAt);
      expect(await db.todoDao.getPersonTagIdsForTodo('o1'), isEmpty);
      expect((await action()).timeWindowId, actionBefore.timeWindowId);
      expect((await action()).timeContext, actionBefore.timeContext);
    }

    test('a date over a window the sheet did not mention is refused', () async {
      await attachWindow('mornings');

      await expectRefusedAndUnchanged(FollowUpChange.set(_shownDay));
    });

    test('a date over a different window than the mentioned one is refused',
        () async {
      await attachWindow('mornings');

      await expectRefusedAndUnchanged(FollowUpChange.set(_shownDay,
          replacesTimeWindowIds: const {'o1': 'evenings'}));
    });

    test('a date over the mentioned window lands and replaces it', () async {
      await attachWindow('mornings');

      expect(
          await route(FollowUpChange.set(_shownDay,
              replacesTimeWindowIds: const {'o1': 'mornings'})),
          isTrue);

      expect((await action()).timeWindowId, isNull);
      expect(TimeContext.tryParse((await action()).timeContext)?.fromDate,
          _shownDay);
    });

    test('a window id with no row is no window', () async {
      await attachWindow('deleted-meanwhile');

      expect(await route(FollowUpChange.set(_shownDay)), isTrue);
    });

    test('removing a date leaves the window where it is', () async {
      // Two devices editing while apart can leave one Action with both, as a
      // sync would write it: the window governs.
      final id = (await action()).id;
      await (db.update(db.actions)..where((a) => a.id.equals(id))).write(
          ActionsCompanion(
              timeWindowId: const Value('mornings'),
              timeContext: Value(TimeContext.create(
                  fromDate: _shownDay, days: const {2})!.encode())));

      expect(await route(const FollowUpChange.remove()), isTrue);

      expect((await action()).timeWindowId, 'mornings');
      expect((await action()).timeContext, isNull);
    });
  });

  group('TodoDao — applyRouting refuseIfDone', () {
    late GtdDatabase db;

    setUp(() => db = _openInMemory());
    tearDown(() async => db.close());

    Future<Todo> rowOf(String id) =>
        (db.select(db.todos)..where((t) => t.id.equals(id))).getSingle();

    /// A done Outcome that waits on a Person and has a current Action.
    Future<void> seedDone(String id) async {
      await _insertTodo(db, id: id, title: 'Chase the invoice');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      await _insertPersonTag(db, id: 'kim', name: 'Kim');
      await db.tagDao.assignTag(id, 'kim', _userId);
      await db.todoDao.markDone(id);
      await seedCurrentAction(db,
          outcomeId: id, text: 'Call them', userId: _userId);
    }

    for (final to in [
      RoutingKind.nextAction,
      RoutingKind.waitingFor,
      RoutingKind.maybe,
    ]) {
      test('${to.name} on a done Outcome throws and writes nothing', () async {
        await seedDone('g1');
        final before = await rowOf('g1');
        final actionBefore = await db.actionDao.getCurrentAction('g1');

        await expectLater(
          db.todoDao.applyRouting('g1',
              to: to,
              actionText: to == RoutingKind.maybe ? null : 'Something else',
              personTagIds: to == RoutingKind.waitingFor ? {'alice'} : null,
              userId: _userId,
              refuseIfDone: true),
          throwsA(isA<OutcomeAlreadyDoneException>()),
        );

        final after = await rowOf('g1');
        expect(after.intent, before.intent);
        expect(after.doneAt, before.doneAt);
        expect(after.lastClarifiedAt, before.lastClarifiedAt);
        expect(await db.actionDao.getCurrentAction('g1'), actionBefore);
        expect(await db.todoDao.getPersonTagIdsForTodo('g1'), {'kim'});
      });

      test('${to.name} on an Outcome that is not done lands as without the flag',
          () async {
        final now = DateTime.utc(2026, 7, 30, 12);
        Future<(String, String?, DateTime?)> route(String id, bool flag) async {
          await _insertTodo(db, id: id, title: 'Task');
          final landed = await db.todoDao.applyRouting(id,
              to: to, refuseIfDone: flag, now: now);
          expect(landed, isTrue);
          final row = await rowOf(id);
          return (row.intent, row.doneAt, row.lastClarifiedAt);
        }

        expect(await route('n1', true), await route('n2', false));
      });
    }

    test('Done and Trash ignore the flag', () async {
      await seedDone('g2');
      expect(
          await db.todoDao.applyRouting('g2',
              to: RoutingKind.done, refuseIfDone: true),
          isTrue);
      expect(
          await db.todoDao.applyRouting('g2',
              to: RoutingKind.trash, refuseIfDone: true),
          isTrue);
      final row = await rowOf('g2');
      expect(row.intent, 'trash');
      expect(row.doneAt, isNotNull);
    });
  });
}
