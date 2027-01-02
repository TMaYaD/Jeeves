/// Every collection, end to end: DAO write on A → reduce and project on B →
/// the same domain row.
///
/// This is the layer #553 has to trust. The reducer's vectors pin the merge;
/// these pin the *codecs* — that a row written through a real DAO on one device
/// reconstructs, column for column, on a device that only ever saw the ops.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/capture/share_inbox.dart';
import 'package:jeeves/models/time_context.dart';

import 'package:jeeves/database/daos/action_dao.dart' show ActionDao;
import 'package:jeeves/database/daos/focus_session_dao.dart'
    show focusSessionDispositionIdFor;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/sync/collection_codecs.dart'
    show encodeInstant, outcomeStartsAfterCollection;
import 'package:jeeves/sync/ids.dart'
    show
        focusSessionTaskIdFor,
        jeevesWorkspaceNamespace,
        pushedCaptureIdFor,
        startsAfterIdFor;
import 'package:uuid/uuid.dart';
import 'package:path/path.dart' as p;

import '../test_helpers.dart';
import 'harness/reduced_state.dart';
import 'harness/sim_device.dart';
import 'harness/sim_workspace.dart';

const _userId = 'sim-user';

/// Entity ids are canonical lowercase UUIDs on the wire — the payload codec
/// rejects anything else rather than normalising it, and authoring runs that
/// same codec, so a fixture id like 'outcome-1' is refused by `capture()` itself
/// with `malformed_payload`. Deriving them keeps the harness reproducible
/// without hand-writing UUID literals.
String _id(String label) => const Uuid().v5(jeevesWorkspaceNamespace, 'sim/$label');

/// No column is excluded from the cross-device comparison: every column on the
/// domain tables is either synced or derived at read time, so two converged
/// devices hold byte-identical rows. (The former exception,
/// `todos.time_spent_minutes`, was dropped in #604.)
const Set<String> _noExclusions = {};

void main() {
  setUpAll(configureSqliteForTests);

  late SimWorkspace workspace;
  late SimDevice a;
  late SimDevice b;

  setUp(() async {
    workspace = await SimWorkspace.create();
    a = workspace.a;
    b = workspace.b;
  });
  tearDown(() async => workspace.close());

  Future<void> expectTableConverges(String table, {String orderBy = 'id'}) async {
    final rowsA = await domainRows(a.domain, table,
        exclude: _noExclusions, orderBy: orderBy);
    final rowsB = await domainRows(b.domain, table,
        exclude: _noExclusions, orderBy: orderBy);
    expect(rowsB, rowsA, reason: '$table did not converge');
    expect(rowsA, isNotEmpty, reason: '$table was never populated');
  }

  Future<String> outcomeOnA({String? id}) async {
    id ??= _id('outcome-1');
    await a.domain.todoDao.insertOutcome(
      id: id,
      title: 'Ship the thing',
      userId: _userId,
      notes: 'with context',
      energyLevel: 'low',
      timeEstimate: 25,
      dueDate: a.clock.asDateTime,
      captureSource: 'voice',
      now: a.clock.asDateTime,
    );
    return id;
  }

  test('todos round-trip column for column', () async {
    final id = await outcomeOnA();
    await workspace.syncAll();
    await expectTableConverges('todos');
    final row = await b.domain.todoDao.getTodo(id);
    expect(row!.title, 'Ship the thing');
    expect(row.notes, 'with context');
    expect(row.captureSource, 'voice');
  });

  test("an Outcome's Priority set, changed and cleared reaches the other device",
      () async {
    final id = await outcomeOnA();

    await a.domain.todoDao.updateFields(id, priority: OutcomePriority.high);
    await workspace.syncAll();
    expect((await b.domain.todoDao.getTodo(id))!.priority, 1);

    await b.domain.todoDao.updateFields(id, priority: OutcomePriority.low);
    await workspace.syncAll();
    expect((await a.domain.todoDao.getTodo(id))!.priority, 3);

    await a.domain.todoDao.updateFields(id, clearPriority: true);
    await workspace.syncAll();
    expect((await b.domain.todoDao.getTodo(id))!.priority, isNull);

    await expectTableConverges('todos');
  });

  test('actions and their Outcome metadata mirror round-trip', () async {
    final id = await outcomeOnA();
    await a.domain.todoDao
        .setCurrentActionText(id, 'Draft the memo', now: a.clock.asDateTime);
    await workspace.syncAll();
    await expectTableConverges('actions');
    final current = await b.domain.actionDao.getCurrentAction(id);
    expect(current!.actionText, 'Draft the memo');
    expect(current.role, 'current');
  });

  test('an Action carries its TimeContext to the other device', () async {
    final id = await outcomeOnA();
    await a.domain.todoDao
        .setCurrentActionText(id, 'Draft the memo', now: a.clock.asDateTime);
    final actionId = (await a.domain.actionDao.getCurrentAction(id))!.id;
    final value = TimeContext.create(days: {2, 4})!;
    await a.domain.actionDao.setTimeContext(actionId, value);
    await workspace.syncAll();
    expect((await b.domain.actionDao.getCurrentAction(id))!.timeContext,
        value.encode());
  });

  test('an Action stopped at its limit reads the same on the other device',
      () async {
    final id = await outcomeOnA();
    await a.domain.todoDao
        .setCurrentActionText(id, 'Draft the memo', now: a.clock.asDateTime);
    final actionId = (await a.domain.actionDao.getCurrentAction(id))!.id;
    await a.domain.actionDao.stopCurrentActionAtLimit(
      id,
      expectedActionId: actionId,
      now: a.clock.asDateTime,
    );
    await workspace.syncAll();

    // The other device reads it as stopped at its limit, not as an ordinary
    // abandoned Action.
    final onB = await b.domain.actionDao.getTerminatedActions(id);
    expect(onB, hasLength(1));
    expect(onB.single.action.id, actionId);
    expect(onB.single.action.stoppedAtLimitAt, isNotNull);
    expect(ActionDao.isStoppedAtLimit(onB.single.action), isTrue);
    await expectTableConverges('actions');
  });

  test('an Action carries its Timeboxed switch to the other device', () async {
    final id = await outcomeOnA();
    await a.domain.todoDao
        .setCurrentActionText(id, 'Draft the memo', now: a.clock.asDateTime);
    await a.domain.todoDao.updateFields(
      id,
      timeboxed: true,
      now: a.clock.asDateTime,
    );
    await workspace.syncAll();
    expect((await b.domain.actionDao.getCurrentAction(id))!.timeboxed, isTrue);
    await expectTableConverges('actions');
  });

  test('tags and todo_tags round-trip, junction id included', () async {
    final id = await outcomeOnA();
    final tagId = await a.domain.tagDao.findOrCreateTag('errand', 'context', _userId);
    await a.domain.tagDao.assignTag(id, tagId, _userId);
    await workspace.syncAll();
    await expectTableConverges('tags');
    await expectTableConverges('todo_tags');
  });

  test('a Starts after link round-trips, derived id included', () async {
    final earlier = await outcomeOnA(id: _id('outcome-earlier'));
    final later = await outcomeOnA(id: _id('outcome-later'));
    final id = startsAfterIdFor(later, earlier);
    final linkedAt = encodeInstant(a.clock.asDateTime)!;

    // Written whole, as a peer's op would assert it: this pins the codec, not
    // the write path that step 3 adds.
    await a.domain.capturing(() async {
      await a.domain
          .into(a.domain.outcomeStartsAfter)
          .insert(
            OutcomeStartsAfterCompanion(
              id: Value(id),
              outcomeId: Value(later),
              startsAfterOutcomeId: Value(earlier),
              linkedAt: Value(linkedAt),
              userId: const Value(_userId),
            ),
          );
      a.domain.opCapture.write(
        collection: outcomeStartsAfterCollection,
        entityId: id,
        fields: {
          'outcome_id': later,
          'starts_after_outcome_id': earlier,
          'linked_at': linkedAt,
          'user_id': _userId,
        },
      );
    });

    await workspace.syncAll();
    await expectTableConverges('outcome_starts_after');

    final onB = await b.domain.select(b.domain.outcomeStartsAfter).getSingle();
    expect(onB.id, id);
    expect(onB.outcomeId, later);
    expect(onB.startsAfterOutcomeId, earlier);
    expect(onB.linkedAt, linkedAt);
    expect(onB.userId, _userId);
  });

  test('a removed Person round-trips with the instant they were removed', () async {
    final tagId =
        await a.domain.tagDao.findOrCreateTag('Alice', 'person', _userId);
    final removedAt = a.clock.asDateTime;
    await a.domain.tagDao.upsertTag(TagsCompanion(
      id: Value(tagId),
      removedAt: Value(removedAt),
    ));
    await workspace.syncAll();
    await expectTableConverges('tags');

    final onB = await b.domain.tagDao.findPersonTagByName('Alice');
    expect(onB, isNotNull);
    expect(onB!.removedAt, isNotNull,
        reason: 'the removal travels to the peer');
  });

  test('captures and both capture junctions round-trip', () async {
    final id = await outcomeOnA();
    await a.domain.captureDao.insertCapture(CapturesCompanion(
      id: Value(_id('capture-1')),
      title: const Value('a stray thought'),
      captureSource: const Value('app_push'),
      sourceAppName: const Value('Mail Watcher'),
      sourceLink: const Value('https://mail.example.com/m/123'),
      sourcePackage: const Value('com.example.mailwatcher'),
      sourcePackageLabel: const Value('Mail'),
      userId: const Value(_userId),
      createdAt: Value(a.clock.asDateTime),
    ));
    final tagId = await a.domain.tagDao.findOrCreateTag('errand', 'context', _userId);
    await a.domain.captureDao.assignTagHint(_id('capture-1'), tagId, _userId);
    await a.domain.captureDao
        .linkOutcome(_id('capture-1'), id, _userId, at: a.clock.asDateTime);
    await a.domain.captureDao.stampClarified(_id('capture-1'), at: a.clock.asDateTime);
    await workspace.syncAll();
    await expectTableConverges('captures');
    await expectTableConverges('capture_outcomes');
    await expectTableConverges('capture_tags');

    // The app a pushed Capture came from, and its link back, travel with it.
    final onB = await b.domain.captureDao.getCapture(_id('capture-1'));
    expect(onB!.sourceAppName, 'Mail Watcher');
    expect(onB.sourceLink, 'https://mail.example.com/m/123');
    // So does who Android said sent it: the verified package and the name
    // Android gave that package when the push arrived.
    expect(onB.sourcePackage, 'com.example.mailwatcher');
    expect(onB.sourcePackageLabel, 'Mail');
  });

  test('time_logs round-trip with their opaque TEXT timestamps', () async {
    final id = await outcomeOnA();
    await a.domain.timeLogDao
        .openLog(taskId: id, userId: _userId, now: a.clock.asDateTime);
    a.clock.advance(60000);
    await a.domain.timeLogDao.closeLog(taskId: id, now: a.clock.asDateTime);
    await workspace.syncAll();
    await expectTableConverges('time_logs');
  });

  test('sprints round-trip: a start on A, an end on A', () async {
    final id = await outcomeOnA();
    await a.domain.sprintDao.startSprint(
      taskId: id,
      userId: _userId,
      plannedDurationMinutes: 25,
      now: a.clock.asDateTime,
    );
    await workspace.syncAll();
    await expectTableConverges('sprints');
    a.clock.advance(60000);
    await a.domain.sprintDao.endRunningSprint(userId: _userId, now: a.clock.asDateTime);
    await workspace.syncAll();
    await expectTableConverges('sprints');
  });

  test('focus_session_tasks.id is realigned onto its pair derivation on every '
      'device, including the author', () async {
    final id = await outcomeOnA();
    final sessionId = await a.domain.focusSessionDao
        .openSession(userId: _userId, taskIds: [id], now: a.clock.asDateTime);
    await workspace.syncAll();

    final derived = focusSessionTaskIdFor(sessionId, id);
    for (final device in [a, b]) {
      final row = await device.domain
          .customSelect('SELECT id FROM focus_session_tasks')
          .getSingle();
      expect(row.read<String>('id'), derived,
          reason: '${device.label} kept a local random id');
    }
    await expectTableConverges('focus_sessions');
    await expectTableConverges('focus_session_tasks', orderBy: 'position');
  });

  test('focus_session_tasks.pinned_start_at round-trips as an instant, set '
      'at open and later cleared', () async {
    final pinnedAtOpen = await outcomeOnA(id: _id('pinned-at-open'));
    final pinnedLater = await outcomeOnA(id: _id('pinned-later'));
    final unpinned = await outcomeOnA(id: _id('unpinned'));
    final openPin = DateTime.utc(2026, 11, 16, 9, 0, 0, 123);
    final sessionId = await a.domain.focusSessionDao.openSession(
      userId: _userId,
      taskIds: [pinnedAtOpen, pinnedLater, unpinned],
      pinnedStartByTaskId: {pinnedAtOpen: openPin},
      now: a.clock.asDateTime,
    );
    final laterPin = DateTime.utc(2026, 11, 16, 14, 45);
    await a.domain.focusSessionDao.setPinnedStart(
      sessionId: sessionId,
      taskId: pinnedLater,
      pinnedStartAt: laterPin,
    );
    await workspace.syncAll();
    await expectTableConverges('focus_session_tasks', orderBy: 'position');

    Future<DateTime?> pinOnB(String taskId) async {
      final row = await b.domain.customSelect(
        'SELECT pinned_start_at FROM focus_session_tasks WHERE task_id = ?',
        variables: [Variable<String>(taskId)],
      ).getSingle();
      final stored = row.read<String?>('pinned_start_at');
      return stored == null ? null : DateTime.parse(stored).toUtc();
    }

    expect(await pinOnB(pinnedAtOpen), openPin);
    expect(await pinOnB(pinnedLater), laterPin);
    expect(await pinOnB(unpinned), isNull);

    a.clock.advance(60000);
    await a.domain.focusSessionDao.setPinnedStart(
      sessionId: sessionId,
      taskId: pinnedLater,
      pinnedStartAt: null,
    );
    await workspace.syncAll();
    await expectTableConverges('focus_session_tasks', orderBy: 'position');
    expect(await pinOnB(pinnedLater), isNull);
  });

  test('a Plan entry added during the day keeps its mark on the other device, '
      'and a morning entry stays unmarked', () async {
    final morning = await outcomeOnA();
    final later = await outcomeOnA(id: _id('outcome-2'));
    final sessionId = await a.domain.focusSessionDao.openSession(
        userId: _userId, taskIds: [morning], now: a.clock.asDateTime);
    await a.domain.focusSessionDao.addOutcomeToPlan(
        sessionId: sessionId, taskId: later, now: a.clock.asDateTime);
    await workspace.syncAll();

    final markedOnB = await b.domain.focusSessionDao
        .watchActiveSessionAddedDuringExecutionTaskIds()
        .first;
    expect(markedOnB, {later});
    await expectTableConverges('focus_session_tasks', orderBy: 'position');
  });

  test('focus_session_tasks batch fields round-trip: an accepted batch, a '
      'declined suggestion, and a member moved out of its batch', () async {
    final first = await outcomeOnA(id: _id('batch-first'));
    final second = await outcomeOnA(id: _id('batch-second'));
    final declined = await outcomeOnA(id: _id('batch-declined'));
    final sessionId = await a.domain.focusSessionDao.openSession(
      userId: _userId,
      taskIds: [first, second, declined],
      now: a.clock.asDateTime,
    );
    final gapStart = DateTime.utc(2026, 11, 16, 10, 0);
    await a.domain.focusSessionDao.acceptBatch(
      sessionId: sessionId,
      batchId: 'batch-1',
      startByTaskId: {
        first: gapStart,
        second: gapStart.add(const Duration(minutes: 10)),
      },
    );
    await a.domain.focusSessionDao.declineBatchSuggestion(
      sessionId: sessionId,
      taskIds: [declined],
      declinedAt: DateTime.utc(2026, 11, 16, 9, 5, 0, 250),
    );
    await workspace.syncAll();
    await expectTableConverges('focus_session_tasks', orderBy: 'position');

    Future<Map<String, Object?>> rowOnB(String taskId) async {
      final row = await b.domain.customSelect(
        'SELECT pinned_start_at, batch_id, batch_suggestion_declined_at '
        'FROM focus_session_tasks WHERE task_id = ?',
        variables: [Variable<String>(taskId)],
      ).getSingle();
      return row.data;
    }

    expect((await rowOnB(first))['batch_id'], 'batch-1');
    expect((await rowOnB(second))['batch_id'], 'batch-1');
    expect((await rowOnB(declined))['batch_id'], isNull);
    expect((await rowOnB(declined))['batch_suggestion_declined_at'],
        isNotNull);
    expect((await rowOnB(first))['batch_suggestion_declined_at'], isNull);

    a.clock.advance(60000);
    await a.domain.focusSessionDao.setPinnedStart(
      sessionId: sessionId,
      taskId: second,
      pinnedStartAt: DateTime.utc(2026, 11, 16, 15),
    );
    await workspace.syncAll();
    await expectTableConverges('focus_session_tasks', orderBy: 'position');
    expect((await rowOnB(second))['batch_id'], isNull);
    expect((await rowOnB(first))['batch_id'], 'batch-1',
        reason: 'moving one member leaves the others in the batch');
  });

  test('focus_session_dispositions round-trip for off-Plan engagement',
      () async {
    final planned = await outcomeOnA(id: _id('planned-1'));
    await a.domain.todoDao.insertOutcome(
      id: _id('offplan-1'),
      title: 'Off-Plan',
      userId: _userId,
      now: a.clock.asDateTime,
    );
    final sessionId = await a.domain.focusSessionDao
        .openSession(userId: _userId, taskIds: [planned], now: a.clock.asDateTime);
    await a.domain.focusSessionDao.setCurrentTask(
        sessionId: sessionId, taskId: _id('offplan-1'), now: a.clock.asDateTime);
    a.clock.advance(60000);
    await a.domain.focusSessionDao.reviewAndCloseSession(
      sessionId: sessionId,
      dispositions: {planned: 'rollover', _id('offplan-1'): 'leave'},
      now: a.clock.asDateTime,
    );
    await workspace.syncAll();
    await expectTableConverges('focus_session_dispositions');
    final row = await b.domain
        .customSelect('SELECT id, disposition FROM focus_session_dispositions')
        .getSingle();
    expect(row.read<String>('id'),
        focusSessionDispositionIdFor(sessionId, _id('offplan-1')));
    expect(row.read<String>('disposition'), 'leave');
  });

  test('user_preferences round-trip through the DAO', () async {
    await a.domain.userPreferencesDao.set(_userId, 'theme', '"dark"');
    await workspace.syncAll();
    expect(await b.domain.userPreferencesDao.get(_userId, 'theme'), '"dark"');
    await expectTableConverges('user_preferences');
  });

  group('tombstones and dangling references', () {
    test('a hard-deleted Outcome never resurrects from a replayed op', () async {
      final id = await outcomeOnA();
      await workspace.syncAll();
      a.clock.advance(1000);
      await a.domain.todoDao.deleteOutcome(id);
      await workspace.syncAll();

      for (final device in [a, b]) {
        expect(await device.domain.todoDao.getTodo(id), isNull);
      }
      // Replay from zero: the tombstone is in the log, so it cannot revive.
      await b.client.resetCursorForReplay();
      await b.sync();
      expect(await b.domain.todoDao.getTodo(id), isNull);
    });

    test('a TimeLog outlives its hard-deleted Outcome and renders as elsewhere',
        () async {
      final id = await outcomeOnA();
      await a.domain.todoDao
          .setCurrentActionText(id, 'Draft', now: a.clock.asDateTime);
      await a.domain.timeLogDao
          .openLog(taskId: id, userId: _userId, now: a.clock.asDateTime);
      a.clock.advance(60000);
      await a.domain.timeLogDao.closeLog(taskId: id, now: a.clock.asDateTime);
      await workspace.syncAll();
      a.clock.advance(1000);
      await a.domain.todoDao.deleteOutcome(id);
      await workspace.syncAll();

      for (final device in [a, b]) {
        final log = await device.domain.select(device.domain.timeLogs).getSingle();
        // Time data is never destroyed: SET NULL on the Action, Outcome-grain
        // attribution kept, and the dangling `task_id` renders as *elsewhere*.
        expect(log.actionId, isNull);
        expect(log.taskId, id);
        expect(await device.domain.todoDao.getTodo(id), isNull);
      }
      await expectTableConverges('time_logs');
    });

    test('a junction arriving before its parent is held back, then resolves',
        () async {
      // B authors the Outcome while offline; A authors nothing about it. The
      // junction op therefore reaches A before its parent could — the projector
      // must not error, and the row must appear once the parent arrives.
      final id = await outcomeOnA();
      final tagId =
          await a.domain.tagDao.findOrCreateTag('errand', 'context', _userId);
      await workspace.syncAll();

      b.goOffline();
      await b.domain.tagDao.assignTag(id, tagId, _userId);
      b.goOnline();
      await workspace.syncAll();
      await expectTableConverges('todo_tags');
    });

    test('an unassigned junction stays gone and revives on re-assignment',
        () async {
      final id = await outcomeOnA();
      final tagId =
          await a.domain.tagDao.findOrCreateTag('errand', 'context', _userId);
      await a.domain.tagDao.assignTag(id, tagId, _userId);
      await workspace.syncAll();
      a.clock.advance(1000);
      await a.domain.todoDao.setPersonTagsForTodo(id, const {}, _userId);
      // Person-tag replacement leaves a context tag alone, so unassign directly.
      await a.domain.tagDao.merge(tagId, await a.domain.tagDao
          .findOrCreateTag('other', 'context', _userId));
      await workspace.syncAll();
      for (final device in [a, b]) {
        final rows = await device.domain
            .customSelect('SELECT tag_id FROM todo_tags')
            .get();
        expect(rows.map((r) => r.read<String>('tag_id')), isNot(contains(tagId)));
      }
      await expectTableConverges('todo_tags');

      // The revival half. The junction entity was tombstoned, so re-assigning
      // the same pair has to bring the row back on both devices rather than
      // losing to the tombstone. A link names a Tag that exists (#1428), so
      // the Tag comes back first — the merged-away Tag row is gone, and a
      // link to a Tag that is not there is not written at all.
      a.clock.advance(1000);
      await a.domain.tagDao.upsertTag(TagsCompanion(
        id: Value(tagId),
        name: const Value('errand'),
        type: const Value('context'),
        userId: Value(_userId),
      ));
      await a.domain.tagDao.assignTag(id, tagId, _userId);
      await workspace.syncAll();
      for (final device in [a, b]) {
        final rows = await device.domain
            .customSelect('SELECT tag_id FROM todo_tags')
            .get();
        expect(rows.map((r) => r.read<String>('tag_id')), contains(tagId));
      }
      await expectTableConverges('todo_tags');
    });
  });

  test('reduced state is byte-identical across devices', () async {
    final id = await outcomeOnA();
    await a.domain.todoDao.applyRouting(id,
        to: RoutingKind.nextAction, actionText: 'Draft', now: a.clock.asDateTime);
    await workspace.syncAll();
    expect(
      await canonicalReducedState(b.database),
      await canonicalReducedState(a.database),
    );
  });

  // A push arrives while the phone is offline, and the tablet never receives
  // it at all. The tablet has to build the Capture from the phone's create
  // alone — including the `clarified_at` that create deliberately leaves out,
  // which is what keeps the Capture in the Inbox on a device that only ever saw
  // the ops.
  test('a push drained on offline A arrives on B after sync', () async {
    final filesA = await Directory.systemTemp.createTemp('push_offline_a');
    addTearDown(() async => filesA.delete(recursive: true));

    a.goOffline();
    final inbox = Directory(p.join(filesA.path, 'share_inbox'))
      ..createSync(recursive: true);
    File('test/fixtures/share_inbox/pushed_full.json')
        .copySync(p.join(inbox.path, 'push-com.example.mailwatcher-1.json'));
    expect(
      await drainShareInbox(
          db: a.domain, filesDirectory: filesA, userId: _userId),
      1,
    );

    final captureId = pushedCaptureIdFor('com.example.mailwatcher', 'm-123');
    expect(await b.domain.captureDao.getCapture(captureId), isNull,
        reason: 'the tablet never received the push');

    a.goOnline();
    await workspace.syncAll();

    final onB = await b.domain.captureDao.getCapture(captureId);
    expect(onB, isNotNull);
    expect(onB!.title, 'Reply to Priya about the lease');
    expect(onB.notes, 'She needs an answer by Friday');
    expect(onB.sourceLink, 'https://mail.example.com/m/123');
    expect(onB.sourceAppName, 'Mail Watcher');
    expect(onB.captureSource, 'app_push');
    expect(onB.clarifiedAt, isNull,
        reason: 'the create left clarified_at out, so nothing stamps it');
    await expectTableConverges('captures');
  });

  // A push arrives while the phone is offline, and the tablet drains the same
  // item after the phone's user has already clarified it. The tablet's create
  // must not undo the clarification: a Capture is never rewritten, and a
  // create asserting `clarified_at = null` under the later clock would win
  // last-writer-wins and put the Capture back in the Inbox.
  test('a pushed Capture drained on a second device does not undo the '
      'clarification the first device made', () async {
    final filesA = await Directory.systemTemp.createTemp('push_a');
    final filesB = await Directory.systemTemp.createTemp('push_b');
    addTearDown(() async {
      await filesA.delete(recursive: true);
      await filesB.delete(recursive: true);
    });

    Future<void> queue(Directory files) async {
      final inbox = Directory(p.join(files.path, 'share_inbox'))
        ..createSync(recursive: true);
      File('test/fixtures/share_inbox/pushed_full.json')
          .copySync(p.join(inbox.path, 'push-com.example.mailwatcher-1.json'));
    }

    // The phone is offline when the push arrives, so nothing has left it.
    a.goOffline();
    await queue(filesA);
    expect(
      await drainShareInbox(
          db: a.domain, filesDirectory: filesA, userId: _userId),
      1,
    );

    final captureId = pushedCaptureIdFor('com.example.mailwatcher', 'm-123');
    await a.domain.captureDao
        .stampClarified(captureId, at: a.clock.asDateTime);

    // The phone pushes both ops. The tablet has pulled neither.
    a.goOnline();
    await a.client.flushOutbox();
    expect(await b.domain.captureDao.getCapture(captureId), isNull);

    // The tablet drains the same item and pushes its own create.
    await queue(filesB);
    expect(
      await drainShareInbox(
          db: b.domain, filesDirectory: filesB, userId: _userId),
      1,
    );
    await b.client.flushOutbox();

    await workspace.syncAll();

    expect(await a.domain.select(a.domain.captures).get(), hasLength(1));
    expect(await b.domain.select(b.domain.captures).get(), hasLength(1));
    final onA = await a.domain.captureDao.getCapture(captureId);
    final onB = await b.domain.captureDao.getCapture(captureId);
    expect(onA!.clarifiedAt, isNotNull,
        reason: 'the phone clarified it, and nothing may undo that');
    expect(onB!.clarifiedAt, onA.clarifiedAt,
        reason: 'the tablet created the same Capture, already clarified');
    expect(onB.sourceAppName, 'Mail Watcher');
    expect(onB.sourceLink, 'https://mail.example.com/m/123');
  });
}
