import 'dart:async';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/models/follow_up_change.dart';
import 'package:jeeves/models/action_draft.dart' show ActionDraft;
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/clarify_retention_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/services/clarification_service.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/hosted_capture.dart';
import 'package:jeeves/widgets/clarify_retention.dart';
import 'package:jeeves/models/sublist_choice.dart';
import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

/// Pumps the event loop until [predicate] holds or [timeout] elapses. Async
/// preloads scheduled from a notifier's build() (the rollover pre-selection DAO
/// read) can take more than one microtask to settle, so a single
/// `Future.delayed(Duration.zero)` races them — poll for the expected state.
Future<void> _settleUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

ProviderContainer _container(
  GtdDatabase db, {
  List<Override> extraOverrides = const [],
}) =>
    ProviderContainer(
      overrides: [
        ...pinAllOnOneScreen,
        ...extraOverrides,
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
      ],
    );

/// The real service, except that the Capture row is hard-deleted immediately
/// before the real write runs — the window between the notifier's read and
/// the write. The write and the database stay real.
class _CaptureVanishesBeforeWriteService extends DaoClarificationService {
  _CaptureVanishesBeforeWriteService(this._db) : super(_db);
  final GtdDatabase _db;

  Future<void> _vanish(String captureId) =>
      (_db.delete(_db.captures)..where((c) => c.id.equals(captureId))).go();

  @override
  Future<String> clarifyCaptureToOutcome(
    String captureId, {
    required RoutingKind to,
    required String userId,
    required String title,
    String? notes,
    DateTime? dueDate,
    OutcomePriority? priority,
    ActionDraft? action,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    Set<String> tagIds = const {},
    SublistChoice? sublist,
    String? outcomeId,
    DateTime? now,
  }) async {
    await _vanish(captureId);
    return super.clarifyCaptureToOutcome(
      captureId,
      to: to,
      userId: userId,
      title: title,
      notes: notes,
      dueDate: dueDate,
      priority: priority,
      action: action,
      personTagIds: personTagIds,
      followUp: followUp,
      tagIds: tagIds,
      sublist: sublist,
      outcomeId: outcomeId,
      now: now,
    );
  }

  @override
  Future<void> discardCapture(String captureId, {DateTime? now}) async {
    await _vanish(captureId);
    return super.discardCapture(captureId, now: now);
  }
}

/// An Inbox item is a Capture with `clarified_at IS NULL` (ADR-0006).
Future<void> _insertInboxItem(
  GtdDatabase db, {
  required String id,
  DateTime? createdAt,
}) async {
  final now = createdAt ?? DateTime.now();
  await db.captureDao.insertCapture(CapturesCompanion(
    id: Value(id),
    title: Value('Item $id'),
    userId: const Value('local'),
    createdAt: Value(now),
    updatedAt: Value(now),
  ));
}

/// The Outcome a Capture was clarified into, or null if it produced none
/// (a discard). Clarifying creates a *new* row, so assertions read through
/// the provenance link rather than re-reading the Capture's id.
Future<Todo?> _outcomeOf(GtdDatabase db, String captureId) async {
  final ids = await db.captureDao.outcomeIdsForCapture(captureId);
  if (ids.isEmpty) return null;
  return db.todoDao.getTodo(ids.single);
}

/// The sync host's outbox drain, held open by the test.
///
/// Production's capture binding asks the host to drain after the commit, and
/// Start Day waits for that drain. Holding it open makes the window between
/// the committed session row and the finished Start Day deterministic instead
/// of timing-dependent.
class _HeldDrainer implements OutboxDrainer {
  Completer<void>? _held;

  /// Holds the next drain open. A drain asked for while no hold is in place
  /// returns at once.
  void hold() => _held = Completer<void>();

  /// Releases a held drain. Safe to call more than once.
  void release() {
    final held = _held;
    _held = null;
    if (held != null && !held.isCompleted) held.complete();
  }

  @override
  Future<void> drain() async {
    final held = _held;
    if (held == null) return;
    await held.future;
  }
}

/// Lets the notifier's background database work finish before a test closes
/// its database.
///
/// The notifier schedules its preloads in microtasks when it is built, and
/// Start Day's follow-up writes are deliberately not awaited. Each of those
/// reads opens the database before it runs, and closing the database while
/// one is still opening makes the read fail on the closed database instead of
/// on what the test means to pin.
Future<void> _settleDatabaseWork(GtdDatabase db) async {
  // A timer callback runs once the microtask queue has drained and the event
  // loop has moved on, so a read that was still opening has opened, and a
  // read that was queued behind a transaction has been issued.
  await Future<void>.delayed(Duration.zero);
  // A read issued after that one completes only after it has.
  await db.focusSessionDao.getActiveSession();
}

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('FocusSessionPlanningNotifier', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    group('available time default (#825)', () {
      Future<String?> storedValue() => db.userPreferencesDao
          .get('local', 'focus_session_planning_last_session_available_minutes');

      Future<void> store(String json) => db.userPreferencesDao.set('local',
          'focus_session_planning_last_session_available_minutes', json);

      test('no stored value falls back to 8 hours, flag unset', () async {
        final notifier = container.read(focusSessionPlanningProvider.notifier);
        await notifier.ensureAvailableTimePreload();
        final state = container.read(focusSessionPlanningProvider);
        expect(state.availableMinutes, 480);
        expect(state.availableTimeSet, isFalse);
      });

      test('stored value is applied without setting the flag', () async {
        await store('330');
        final notifier = container.read(focusSessionPlanningProvider.notifier);
        await notifier.ensureAvailableTimePreload();
        final state = container.read(focusSessionPlanningProvider);
        expect(state.availableMinutes, 330);
        expect(state.availableTimeSet, isFalse);
      });

      test('startDay writes the key; unchanged value is not rewritten',
          () async {
        final notifier = container.read(focusSessionPlanningProvider.notifier);
        notifier.setAvailableTime(300);
        await notifier.startDay();
        await notifier.preferenceWriteSettled;
        expect(await storedValue(), '300');
        final firstUpdatedAt = (await db.customSelect(
          'SELECT updated_at FROM user_preferences WHERE "key" = ?',
          variables: [
            Variable('focus_session_planning_last_session_available_minutes')
          ],
        ).getSingle())
            .data['updated_at'];
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await db.focusSessionDao.closeSession(
          sessionId: (await db.focusSessionDao.getActiveSession())!.id,
        );
        await notifier.startDay();
        await notifier.preferenceWriteSettled;
        final secondUpdatedAt = (await db.customSelect(
          'SELECT updated_at FROM user_preferences WHERE "key" = ?',
          variables: [
            Variable('focus_session_planning_last_session_available_minutes')
          ],
        ).getSingle())
            .data['updated_at'];
        expect(secondUpdatedAt, firstUpdatedAt);
      });

      test(
          'startDay keeps the opened session when remembering the available '
          'time fails', () async {
        final notifier = container.read(focusSessionPlanningProvider.notifier);
        await notifier.ensureAvailableTimePreload();
        notifier.setAvailableTime(300);
        // A real store failure after the session opens: the preference table
        // is gone, so the read inside startDay throws.
        await db.customStatement('DROP TABLE user_preferences');
        await notifier.startDay();
        await notifier.preferenceWriteSettled;
        expect(await db.focusSessionDao.getActiveSession(), isNotNull);
        expect(container.read(focusSessionPlanningProvider).startedSessionId,
            isNotNull);
      });

      test('the user edit in the current draft survives a preload', () async {
        await store('330');
        final notifier = container.read(focusSessionPlanningProvider.notifier);
        notifier.setAvailableTime(90);
        await notifier.ensureAvailableTimePreload();
        expect(
            container.read(focusSessionPlanningProvider).availableMinutes, 90);
      });

      test('an empty edit marks the time edited so a preload leaves it', () async {
        await store('330');
        final notifier = container.read(focusSessionPlanningProvider.notifier);
        notifier.markAvailableTimeEdited();
        await notifier.ensureAvailableTimePreload();
        final state = container.read(focusSessionPlanningProvider);
        expect(state.availableTimeSet, isTrue);
        expect(state.availableMinutes, 480);
      });

      test('a preload whose read began before the draft reset does not apply',
          () async {
        final notifier = container.read(focusSessionPlanningProvider.notifier);
        // Let the build() microtask preload settle so it cannot interfere.
        await notifier.ensureAvailableTimePreload();
        notifier.setAvailableTime(300);
        // Nothing stored: a stale read would apply the 8-hour fallback.
        final stalePreload = notifier.ensureAvailableTimePreload();
        // Synchronously resets the draft (flag released, minutes preserved).
        final replan = notifier.reEnterPlanning();
        await stalePreload;
        expect(container.read(focusSessionPlanningProvider).availableMinutes,
            300,
            reason: 'a read begun in the finished performance must not '
                'overwrite the preserved minutes');
        await replan;
      });

      for (final garbage in ['"abc"', '0', '5000', '-5', '1.5']) {
        test('stored $garbage falls back to 8 hours', () async {
          await store(garbage);
          final notifier =
              container.read(focusSessionPlanningProvider.notifier);
          await notifier.ensureAvailableTimePreload();
          expect(container.read(focusSessionPlanningProvider).availableMinutes,
              480);
        });
      }
    });

    test('a time set during planning is written with the Plan row at startDay',
        () async {
      for (final id in ['pinned-1', 'free-1', 'dropped-1']) {
        await db.todoDao.insertOutcome(id: id, title: id, userId: 'local');
      }
      final notifier = container.read(focusSessionPlanningProvider.notifier);
      notifier.selectTasks(['pinned-1', 'free-1', 'dropped-1']);
      final nineThirty = DateTime.utc(2026, 11, 16, 9, 30);
      notifier.setPinnedStart('pinned-1', nineThirty);
      notifier.setPinnedStart('dropped-1', DateTime.utc(2026, 11, 16, 11));
      // Taking an Outcome out of the plan takes its time with it.
      notifier.undoTaskReview('dropped-1');
      // A task that was never selected cannot hold a time.
      notifier.setPinnedStart('never-selected', nineThirty);
      expect(container.read(focusSessionPlanningProvider).pinnedStartByTaskId,
          {'pinned-1': nineThirty});

      await notifier.startDay();

      final rows = await db.select(db.focusSessionTasks).get();
      final pinnedByTask = {for (final r in rows) r.taskId: r.pinnedStartAt};
      expect(pinnedByTask.keys.toSet(), {'pinned-1', 'free-1'});
      expect(pinnedByTask['pinned-1']?.toUtc(), nineThirty);
      expect(pinnedByTask['free-1'], isNull);
      expect(container.read(focusSessionPlanningProvider).pinnedStartByTaskId,
          isEmpty,
          reason: 'the draft is spent once the session is open');
    });

    test('clearing a time during planning leaves the entry to Jeeves',
        () async {
      await db.todoDao.insertOutcome(id: 'o1', title: 'o1', userId: 'local');
      final notifier = container.read(focusSessionPlanningProvider.notifier);
      notifier.selectTask('o1');
      notifier.setPinnedStart('o1', DateTime.utc(2026, 11, 16, 9));
      notifier.setPinnedStart('o1', null);

      await notifier.startDay();

      final row = await db.select(db.focusSessionTasks).getSingle();
      expect(row.pinnedStartAt, isNull);
    });

    test('startDay preserves energyLevel and availableMinutes', () async {
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      notifier.setEnergyLevel('medium');
      notifier.setAvailableTime(300); // 5 hours

      await notifier.startDay();

      final stateAfterStart = container.read(focusSessionPlanningProvider);
      expect(stateAfterStart.energyLevel, 'medium',
          reason: 'startDay should not clear energy level');
      expect(stateAfterStart.availableMinutes, 300,
          reason: 'startDay should not clear available minutes');
      expect(stateAfterStart.availableTimeSet, isFalse,
          reason: 'startDay releases the explicit-edit flag so the next '
              'planning re-reads the stored default');
    });

    test('reEnterPlanning restores energy and time after startDay', () async {
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      notifier.setEnergyLevel('high');
      notifier.setAvailableTime(360); // 6 hours

      await notifier.startDay();
      await notifier.reEnterPlanning();

      final state = container.read(focusSessionPlanningProvider);
      expect(state.energyLevel, 'high',
          reason: 'reEnterPlanning should restore energy from before startDay');
      expect(state.availableMinutes, 360,
          reason: 'reEnterPlanning should restore available minutes');
      expect(state.availableTimeSet, isFalse,
          reason: 'reEnterPlanning releases the explicit-edit flag');
      expect(state.currentStep, 0,
          reason: 'reEnterPlanning should reset to step 0');
    });

    // A retained clarify draft belongs to the performance that produced it,
    // the same as the inbox snapshot and its cursor. Both entry points that
    // begin a fresh performance drop it; one that survived would seed a card
    // in the next performance with typing the user has forgotten writing.
    for (final (label, reset)
        in <(String, Future<void> Function(FocusSessionPlanningNotifier))>[
      ('startDay', (n) => n.startDay()),
      ('reEnterPlanning', (n) => n.reEnterPlanning()),
    ]) {
      test('$label discards retained clarify drafts', () async {
        final retention = container.read(clarifyRetentionProvider);
        retention.stash(
          'c1',
          const RetainedClarifyDraft(
            title: 'typed title',
            notes: '',
            baselineTitle: 'Buy milk',
            baselineNotes: '',
          ),
        );
        expect(retention.read('c1'), isNotNull,
            reason: 'the stash must land, or the clear below proves nothing');

        await reset(container.read(focusSessionPlanningProvider.notifier));

        expect(retention.read('c1'), isNull);
      });
    }

    test('startDay resets step and snapshot navigation', () async {
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      notifier.advanceStep();
      notifier.advanceStep();

      await notifier.startDay();

      final state = container.read(focusSessionPlanningProvider);
      expect(state.currentStep, 0);
      expect(state.inboxNav.items, isNull);
      expect(state.inboxNav.index, 0);
      expect(state.inboxRoutings, isEmpty);
    });
  });

  // The session Start Day opens is named before its row commits, so the
  // open-session stream never shows it as a session left open from before
  // (#1302). The stream is the real database's; the window it needs is the
  // one production opens, so the drain is held rather than raced.
  group('FocusSessionPlanningNotifier — the session Start Day opens (#1302)',
      () {
    late GtdDatabase db;
    late ProviderContainer container;
    late _HeldDrainer drainer;

    setUp(() {
      drainer = _HeldDrainer();
      final capture = HostedDomainOpCapture(
        clock: HlcClock(memberIdHex: '0' * 32, nowMs: () => 0),
      )..attach(drainer);
      db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
      container = _container(db);
    });

    tearDown(() async {
      drainer.release();
      container.dispose();
      await db.close();
    });

    test('names the session in state before the open-session stream can see '
        'it', () async {
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      // The drain is held: the row has committed, but startDay() has not
      // returned.
      drainer.hold();
      final start = notifier.startDay();

      final session = await db.focusSessionDao
          .watchActiveSession()
          .firstWhere((s) => s != null);
      expect(session, isNotNull);
      expect(container.read(focusSessionPlanningProvider).startedSessionId,
          session!.id,
          reason: 'the id must be in state before the stream carries the '
              'session, or the gate reads it as a blocker');

      drainer.release();
      await start;
      expect(container.read(focusSessionPlanningProvider).startedSessionId,
          session.id);

      await _settleDatabaseWork(db);
    });

    test('a start that cannot open a session leaves no started session and '
        'keeps the draft', () async {
      await db.todoDao.insertOutcome(id: 'o1', title: 'o1', userId: 'local');
      // A session left open from before: the invariant's backstop refuses to
      // open a second one.
      await db.focusSessionDao.openSession(userId: 'local', taskIds: []);
      final notifier = container.read(focusSessionPlanningProvider.notifier);
      notifier.selectTask('o1');

      await expectLater(notifier.startDay(), throwsA(isA<StateError>()));

      final state = container.read(focusSessionPlanningProvider);
      expect(state.startedSessionId, isNull,
          reason: 'no session was opened, so none may be named');
      expect(state.pendingSelectedTaskIds, ['o1'],
          reason: 'the draft survives a failed start, so the user can retry');

      await _settleDatabaseWork(db);
    });

    test('leaving the screen while Start Day is still opening keeps the '
        'draft', () async {
      await db.todoDao.insertOutcome(id: 'o1', title: 'o1', userId: 'local');
      // A session left open from before: the invariant's backstop refuses to
      // open a second one, so this Start Day fails.
      await db.focusSessionDao.openSession(userId: 'local', taskIds: []);
      final notifier = container.read(focusSessionPlanningProvider.notifier);
      notifier.selectTask('o1');

      // The user taps Start Day and leaves the planning screen before the
      // write has finished: the screen's dispose forgets the started session
      // while the session it names has not opened yet.
      final start = notifier.startDay();
      notifier.clearStartedSession();

      await expectLater(start, throwsA(isA<StateError>()));

      final state = container.read(focusSessionPlanningProvider);
      expect(state.startedSessionId, isNull,
          reason: 'no session was opened, so none may be named');
      expect(state.pendingSelectedTaskIds, ['o1'],
          reason: 'the draft survives a failed start, so the user can retry');

      await _settleDatabaseWork(db);
    });

    test('a failed start does not clear a newer start that is still opening',
        () async {
      await db.todoDao.insertOutcome(id: 'o1', title: 'o1', userId: 'local');
      // A session left open from before: the invariant's backstop refuses to
      // open a second one, so the first Start Day fails.
      await db.focusSessionDao.openSession(userId: 'local', taskIds: []);
      final open = await db.focusSessionDao.getActiveSession();
      final notifier = container.read(focusSessionPlanningProvider.notifier);
      notifier.selectTask('o1');

      // The user taps Start Day; the drain is held, so the writes that
      // follow stay in flight.
      drainer.hold();
      final first = notifier.startDay();
      // The session that was open closes between the two writes, so the
      // second one opens its session and waits in the drain.
      final closed = db.focusSessionDao.closeSession(sessionId: open!.id);
      final second = notifier.startDay();

      await expectLater(first, throwsA(isA<StateError>()));

      // The screen leaves the tree while the second Start Day is still
      // opening: the cleanup must leave the draft alone, because the marker
      // in the state belongs to that second start, not to the failed one.
      notifier.clearStartedSession();

      final state = container.read(focusSessionPlanningProvider);
      expect(state.startedSessionId, isNull,
          reason: 'the failed start named no session that is open');
      expect(state.pendingSelectedTaskIds, ['o1'],
          reason: 'the failed start must not take the draft with it: the '
              'second Start Day is still opening and owns the marker');

      drainer.release();
      await closed;
      await second;
      await _settleDatabaseWork(db);
    });
  });

  // Banner-dismissal tests removed: dismiss state now lives in the Nudge
  // module's NudgeState (synced-prefs `<prefix>_nudge_dismissed_at`) and is
  // covered by nudge_provider_test.dart's visibility-predicate tests.

  group('FocusSessionPlanningNotifier — inbox double-process guard', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test('processInboxItem twice concurrently updates DB only once',
        () async {
      // The re-entrancy guard is routing-agnostic: exercising it through the
      // Next Action path covers the Maybe/Done/WaitingFor paths, which share it.
      await _insertInboxItem(db, id: 'item-1');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();

      // Fire both without awaiting the first so they race.
      final first = notifier.processInboxItem('item-1', title: 'Test item');
      final second = notifier.processInboxItem('item-1', title: 'Test item');
      await Future.wait([first, second]);

      final state = container.read(focusSessionPlanningProvider);
      expect(state.inboxRoutings[0], equals(RoutingKind.nextAction),
          reason: 'Routing recorded exactly once for index 0');
      expect(state.inboxNav.index, equals(1),
          reason: 'Index advanced exactly once');

      expect(await db.captureDao.outcomeIdsForCapture('item-1'), hasLength(1),
          reason: 'a raced double-tap must not carve two Outcomes');
      expect(await _outcomeOf(db, 'item-1'), isNotNull);
    });
  });

  group('Inbox snapshot navigation', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test('loadInboxSnapshot populates state from DB in FIFO order', () async {
      // Insert oldest first, newest last. watchInbox orders DESC by createdAt,
      // so reversed gives oldest-first (FIFO).
      final t1 = DateTime(2025, 1, 1);
      final t2 = DateTime(2025, 1, 2);
      await _insertInboxItem(db, id: 'old', createdAt: t1);
      await _insertInboxItem(db, id: 'new', createdAt: t2);

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();

      final state = container.read(focusSessionPlanningProvider);
      expect(state.inboxNav.items, isNotNull);
      expect(state.inboxNav.items, equals(['old', 'new']),
          reason: 'oldest item first (FIFO order)');
    });

    test('loadInboxSnapshot is idempotent', () async {
      await _insertInboxItem(db, id: 'item-1');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();

      // Insert a new item; second load should not pick it up.
      await _insertInboxItem(db, id: 'item-2');
      await notifier.loadInboxSnapshot();

      final state = container.read(focusSessionPlanningProvider);
      expect(state.inboxNav.items!.length, equals(1),
          reason: 'second load is a no-op; snapshot stays frozen');
    });

    test('nextInboxItem increments index', () async {
      await _insertInboxItem(db, id: 'item-1');
      await _insertInboxItem(db, id: 'item-2');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();

      expect(container.read(focusSessionPlanningProvider).inboxNav.index, 0);
      notifier.nextInboxItem();
      expect(container.read(focusSessionPlanningProvider).inboxNav.index, 1);
    });

    test('previousInboxItem decrements index, clamped at 0', () async {
      await _insertInboxItem(db, id: 'item-1');
      await _insertInboxItem(db, id: 'item-2');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();
      notifier.nextInboxItem(); // index = 1

      notifier.previousInboxItem(); // index = 0
      expect(container.read(focusSessionPlanningProvider).inboxNav.index, 0);

      // Already at 0 — must stay at 0.
      notifier.previousInboxItem();
      expect(container.read(focusSessionPlanningProvider).inboxNav.index, 0);
    });

    test('skipInboxItem sets the rest of the snapshot aside without a DB '
        'write and without adding to inboxRoutings', () async {
      await _insertInboxItem(db, id: 'item-1');
      await _insertInboxItem(db, id: 'item-2');
      await _insertInboxItem(db, id: 'item-3');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();

      notifier.skipInboxItem();

      final state = container.read(focusSessionPlanningProvider);
      expect(state.inboxNav.isComplete, isTrue,
          reason: 'Skip ends the walk, wherever the cursor was');
      expect(state.inboxNav.index, 3);
      expect(state.inboxRoutings, isEmpty);

      for (final id in ['item-1', 'item-2', 'item-3']) {
        expect(await _outcomeOf(db, id), isNull,
            reason: 'skip must not mint an Outcome');
        expect((await db.captureDao.getCapture(id))!.clarifiedAt, isNull,
            reason: 'skip leaves the Capture in the Inbox');
      }
    });

    test('Back from a skipped walk returns to the Capture the user skipped '
        'from', () async {
      await _insertInboxItem(db, id: 'item-1');
      await _insertInboxItem(db, id: 'item-2');
      await _insertInboxItem(db, id: 'item-3');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();

      // Skip from the second Capture.
      notifier.nextInboxItem();
      notifier.skipInboxItem();
      expect(container.read(focusSessionPlanningProvider).inboxNav.isComplete,
          isTrue);

      notifier.previousInboxItem();

      final state = container.read(focusSessionPlanningProvider);
      expect(state.inboxNav.index, 1,
          reason: 'Back returns to the skipped-from Capture, not to the last '
              'one in the snapshot');
      expect(state.inboxNav.current, 'item-2');
    });

    test('the n-m completion path advances one Capture; only Skip ends the '
        'walk', () async {
      await _insertInboxItem(db, id: 'item-1');
      await _insertInboxItem(db, id: 'item-2');
      await _insertInboxItem(db, id: 'item-3');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();

      // The n-m "Done with this Capture" verdict advances one Capture: the
      // Capture was completed, not set aside, so the walk continues.
      notifier.nextInboxItem();

      var state = container.read(focusSessionPlanningProvider);
      expect(state.inboxNav.index, 1);
      expect(state.inboxNav.isComplete, isFalse);

      // Skip is the one that sets the rest aside.
      notifier.skipInboxItem();
      state = container.read(focusSessionPlanningProvider);
      expect(state.inboxNav.isComplete, isTrue);
    });

    test('processInboxItem writes to DB, advances index, and records routing',
        () async {
      await _insertInboxItem(db, id: 'item-1');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();
      await notifier.processInboxItem('item-1', title: 'Test item');

      final state = container.read(focusSessionPlanningProvider);
      expect(state.inboxNav.index, 1);
      expect(state.inboxRoutings[0], equals(RoutingKind.nextAction));

      final row = (await _outcomeOf(db, 'item-1'))!;
      expect((await db.actionDao.getCurrentAction(row.id))?.actionText,
          'Test item',
          reason: 'the routed title becomes the Outcome next action');
    });

    test('processInboxItemToMaybe writes to DB, advances index, and records routing',
        () async {
      await _insertInboxItem(db, id: 'item-1');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();
      await notifier.processInboxItemToMaybe('item-1');

      final state = container.read(focusSessionPlanningProvider);
      expect(state.inboxNav.index, 1);
      expect(state.inboxRoutings[0], equals(RoutingKind.maybe));

      final row = (await _outcomeOf(db, 'item-1'))!;
      expect(row.intent, 'maybe');
    });

    test('processInboxItemToDone writes to DB, advances index, and records routing',
        () async {
      await _insertInboxItem(db, id: 'item-1');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();
      await notifier.processInboxItemToDone('item-1');

      final state = container.read(focusSessionPlanningProvider);
      expect(state.inboxNav.index, 1);
      expect(state.inboxRoutings[0], equals(RoutingKind.done));

      final row = (await _outcomeOf(db, 'item-1'))!;
      expect(row.doneAt, isNotNull);
    });

    test('Back is pure navigation; re-route reverts and re-applies', () async {
      await _insertInboxItem(db, id: 'item-1');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();

      await notifier.processInboxItemToMaybe('item-1');
      notifier.previousInboxItem(); // pure nav: DB stays in maybe state

      // After Back, the prior routing remains in DB and in inboxRoutings so
      // the "previously selected" affordance can render.
      final afterBack = (await _outcomeOf(db, 'item-1'))!;
      expect(afterBack.lastClarifiedAt, isNotNull,
          reason: 'Back must not revert DB state');
      expect(afterBack.intent, 'maybe');
      var state = container.read(focusSessionPlanningProvider);
      expect(state.inboxRoutings[0], equals(RoutingKind.maybe));

      // Re-tapping a different destination triggers the revert + re-apply.
      await notifier.processInboxItem('item-1', title: 'Test item');

      final row = (await _outcomeOf(db, 'item-1'))!;
      expect(row.intent, 'next',
          reason: 'revert restored prior intent before re-routing');
      expect(row.doneAt, isNull);
      state = container.read(focusSessionPlanningProvider);
      expect(state.inboxRoutings[0], equals(RoutingKind.nextAction));
    });

    test('revert does not modify the Capture-carried title and notes',
        () async {
      final now = DateTime.now();
      await db.captureDao.insertCapture(CapturesCompanion(
        id: const Value('rich-item'),
        title: const Value('My task'),
        notes: const Value('some notes'),
        userId: const Value('local'),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();
      await notifier.processInboxItem('rich-item', title: 'Test item');
      notifier.previousInboxItem();
      await notifier.processInboxItemToMaybe('rich-item');

      final row = (await _outcomeOf(db, 'rich-item'))!;
      expect(row.title, 'My task');
      expect(row.notes, 'some notes');
      // Energy and time estimate are deliberately absent: they are Outcome
      // attributes a Capture has no column for (ADR-0006). The clarify card
      // supplies them in its draft; this provider-level path carries only
      // what the Capture itself holds.
    });

    test('re-routing Done → Next Action clears done_at', () async {
      await _insertInboxItem(db, id: 'item-1');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();

      await notifier.processInboxItemToDone('item-1');
      notifier.previousInboxItem();
      await notifier.processInboxItem('item-1', title: 'Test item');

      final row = (await _outcomeOf(db, 'item-1'))!;
      expect(row.doneAt, isNull);
    });

    test('re-tapping the same destination is a net no-op on routing flags',
        () async {
      await _insertInboxItem(db, id: 'item-1');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();

      await notifier.processInboxItem('item-1', title: 'Test item');
      final beforeRow = (await _outcomeOf(db, 'item-1'))!;

      notifier.previousInboxItem();
      await notifier.processInboxItem('item-1', title: 'Test item'); // same destination

      final afterRow = (await _outcomeOf(db, 'item-1'))!;
      expect(afterRow.intent, equals(beforeRow.intent));
      expect(afterRow.doneAt, equals(beforeRow.doneAt));

      final state = container.read(focusSessionPlanningProvider);
      expect(state.inboxRoutings[0], equals(RoutingKind.nextAction));
    });

    test('progress fraction is inboxIndex / inboxSnapshot.length', () async {
      await _insertInboxItem(db, id: 'item-1');
      await _insertInboxItem(db, id: 'item-2');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();

      var state = container.read(focusSessionPlanningProvider);
      expect(state.inboxNav.index / state.inboxNav.items!.length, equals(0.0));

      notifier.nextInboxItem();
      state = container.read(focusSessionPlanningProvider);
      expect(state.inboxNav.index / state.inboxNav.items!.length, equals(0.5));
    });

    test('isInboxComplete is true when inboxIndex >= inboxSnapshot.length',
        () async {
      await _insertInboxItem(db, id: 'item-1');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();

      var state = container.read(focusSessionPlanningProvider);
      expect(state.inboxNav.index >= state.inboxNav.items!.length, isFalse);

      await notifier.processInboxItem('item-1', title: 'Test item');
      state = container.read(focusSessionPlanningProvider);
      expect(state.inboxNav.index >= state.inboxNav.items!.length, isTrue);
    });

    test('snapshot does not drift when DB changes mid-session', () async {
      await _insertInboxItem(db, id: 'item-1');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();

      // Insert a new inbox item after loading.
      await _insertInboxItem(db, id: 'item-2');

      final state = container.read(focusSessionPlanningProvider);
      expect(state.inboxNav.items!.length, equals(1),
          reason: 'snapshot frozen at load time');
    });

    test(
        'a person tag hint survives re-routing (no data loss from import/sync)',
        () async {
      // A Nirvana import records a WAITINGFOR person as a Capture tag *hint*
      // (REQUIREMENTS.md), so the delegate must ride through clarification —
      // and through a re-route, which discards the first Outcome and carves a
      // fresh one.
      await _insertInboxItem(db, id: 'item-1');
      await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('alice'),
        name: Value('Alice'),
        type: Value('person'),
        userId: Value('local'),
      ));
      await db.captureDao.assignTagHint('item-1', 'alice', 'local');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();

      await notifier.processInboxItemToMaybe('item-1');
      notifier.previousInboxItem();
      await notifier.processInboxItem('item-1', title: 'Test item');

      // Read through the provenance link: the re-route minted a new Outcome,
      // so asserting against the Capture's id would pass without testing
      // anything.
      final outcome = (await _outcomeOf(db, 'item-1'))!;
      final tagIds = await db.todoDao.getPersonTagIdsForTodo(outcome.id);
      expect(tagIds, contains('alice'),
          reason: 'the delegate hint must survive onto the re-routed Outcome');
    });

    test('Waiting For carries the picker\'s delegates onto the new Outcome',
        () async {
      await _insertInboxItem(db, id: 'item-1');
      await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('bob'),
        name: Value('Bob'),
        type: Value('person'),
        userId: Value('local'),
      ));

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();
      await notifier.processInboxItemToWaitingFor(
        'item-1',
        title: 'Chase the invoice',
        personTagIds: {'bob'},
      );

      // No Outcome exists before this call, so the delegates cannot have been
      // assigned beforehand — routing without them would land the Outcome on
      // Next and never on Waiting For.
      final outcome = (await _outcomeOf(db, 'item-1'))!;
      expect(await db.todoDao.getPersonTagIdsForTodo(outcome.id),
          contains('bob'));
      expect(outcome.intent, 'next');
    });

    test('routing bails out when the snapshot row was deleted before apply',
        () async {
      await _insertInboxItem(db, id: 'item-1');

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.loadInboxSnapshot();

      // External delete lands AFTER snapshot load but BEFORE routing
      // (simulates a sync-download removing the row).
      await (db.delete(db.captures)..where((c) => c.id.equals('item-1'))).go();

      // Routing must not advance the cursor or record a phantom routing.
      await notifier.processInboxItem('item-1', title: 'Test item');

      final state = container.read(focusSessionPlanningProvider);
      expect(state.inboxNav.index, equals(0),
          reason: 'cursor must not advance when row no longer exists');
      expect(state.inboxRoutings, isEmpty,
          reason: 'no routing record for a missing row');
    });

    for (final (label, run) in <(
      String,
      Future<void> Function(FocusSessionPlanningNotifier)
    )>[
      ('Next Action', (n) => n.processInboxItem('item-1', title: 'T')),
      ('Trash', (n) => n.processInboxItemToTrash('item-1')),
    ]) {
      test('routing to $label skips silently when the Capture vanishes '
          'mid-write', () async {
        container.dispose();
        container = _container(db, extraOverrides: [
          clarificationServiceProvider
              .overrideWithValue(_CaptureVanishesBeforeWriteService(db)),
        ]);
        await _insertInboxItem(db, id: 'item-1');
        final notifier = container.read(focusSessionPlanningProvider.notifier);
        await notifier.loadInboxSnapshot();

        await run(notifier); // must not throw

        final state = container.read(focusSessionPlanningProvider);
        expect(state.inboxNav.index, equals(0));
        expect(state.inboxRoutings, isEmpty);
        expect(await db.select(db.todos).get(), isEmpty);
        expect(await db.select(db.captureOutcomes).get(), isEmpty);
      });
    }
  });

  // ---------------------------------------------------------------------------
  // Step advancement — no auto-skip, no double-advance (issue #180, Gap 3)
  // ---------------------------------------------------------------------------

  group('FocusSessionPlanningNotifier — step advancement (review step)', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test(
        'advanceStep lands on Review Tasks (step 2) with an empty snapshot '
        'when no items need review (steps do not auto-skip, CONTEXT.md '
        '§ Wizard)', () async {
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      await notifier.advanceStep(); // intro (0) → Clarify Inbox (1)
      await notifier.advanceStep(); // Clarify Inbox (1) → Review Tasks (2)

      final state = container.read(focusSessionPlanningProvider);
      expect(state.currentStep, 2,
          reason: 'the step always renders; an empty snapshot shows the '
              'empty-state view and the user clicks Next to advance');
      expect(state.reviewNav.isLoaded, isTrue);
      expect(state.reviewNav.isEmpty, isTrue);
    });

    test('concurrent double-invocation of advanceStep from step 0 advances '
        'exactly one step', () async {
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      final first = notifier.advanceStep();
      final second = notifier.advanceStep();
      await Future.wait([first, second]);

      final state = container.read(focusSessionPlanningProvider);
      expect(state.currentStep, 1,
          reason: 'the re-entrant guard drops the overlapping call');
    });

    test('rapid double-invocation on the synchronous branch advances exactly '
        'one step', () async {
      final notifier = container.read(focusSessionPlanningProvider.notifier);
      notifier.goToStep(2);

      // Two calls in the same synchronous burst — a double-tap.
      final first = notifier.advanceStep();
      final second = notifier.advanceStep();
      await Future.wait([first, second]);

      final state = container.read(focusSessionPlanningProvider);
      expect(state.currentStep, 3,
          reason: 'the re-entrant guard drops the second call of the burst');
    });

    test('sequential awaited advanceStep calls each advance one step',
        () async {
      final notifier = container.read(focusSessionPlanningProvider.notifier);
      notifier.goToStep(2);

      await notifier.advanceStep();
      await notifier.advanceStep();

      final state = container.read(focusSessionPlanningProvider);
      expect(state.currentStep, 4,
          reason: 'intentional sequential advances are not debounced');
    });

    test('advanceStep lands on Review Tasks (step 2) when review items exist',
        () async {
      final now = DateTime.now();
      await db.into(db.todos).insert(TodosCompanion(
        id: const Value('actionless-1'),
        title: const Value('Actionless task'),
        userId: const Value('local'),
        createdAt: Value(now),
        // no Action row seeded → Actionless
      ));
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      await notifier.advanceStep(); // intro (0) → Clarify Inbox (1)
      await notifier.advanceStep(); // Clarify Inbox (1) → Review Tasks (2)

      final state = container.read(focusSessionPlanningProvider);
      expect(state.currentStep, 2,
          reason: 'Review Tasks should not be skipped when items exist');
      expect(state.reviewNav.items, hasLength(1));
      expect(state.reviewNav.index, 0);
    });

    test(
        'Review Tasks (step 2) snapshot excludes an inbox item clarified '
        'with a next action during Clarify Inbox (step 1), but still '
        'surfaces a genuinely actionless task — the snapshot is loaded on '
        'entry into step 2, never earlier', () async {
      final now = DateTime.now();
      // Genuinely needs-review: Actionless (no current Action, no person
      // tag). Never touched during Clarify Inbox — must still surface, so
      // this test cannot pass vacuously.
      await db.into(db.todos).insert(TodosCompanion(
        id: const Value('actionless-1'),
        title: const Value('Actionless task'),
        userId: const Value('local'),
        createdAt: Value(now),
        // no Action row seeded → Actionless
      ));
      // An inbox Capture that, clarified without a next action, would also
      // land in needs-review (Actionless). It is clarified *with* a next
      // action below, during Clarify Inbox — it must never surface here.
      await _insertInboxItem(db, id: 'cap-1', createdAt: now);

      final notifier = container.read(focusSessionPlanningProvider.notifier);

      await notifier.advanceStep(); // intro (0) → Clarify Inbox (1)
      await notifier.loadInboxSnapshot();
      await notifier.processInboxItem('cap-1', title: 'Draft the proposal');
      await notifier.advanceStep(); // Clarify Inbox (1) → Review Tasks (2)

      final state = container.read(focusSessionPlanningProvider);
      expect(state.currentStep, 2);

      final clarifiedOutcome = (await _outcomeOf(db, 'cap-1'))!;
      expect(
          (await db.actionDao.getCurrentAction(clarifiedOutcome.id))?.actionText,
          'Draft the proposal',
          reason: 'sanity check: the capture really was clarified with a '
              'next action before Review Tasks was entered');

      final reviewIds =
          state.reviewNav.items!.map((todo) => todo.id).toSet();
      expect(reviewIds, contains('actionless-1'),
          reason: 'a genuinely actionless task not touched during Clarify '
              'Inbox must still surface in the Review Tasks snapshot');
      expect(reviewIds, isNot(contains(clarifiedOutcome.id)),
          reason: 'an item clarified with a next action during Clarify '
              'Inbox must not appear in the Review Tasks snapshot, which is '
              'taken on entry into that step, not earlier');
    });

    test('advanceStep from Review Tasks (step 2) lands on Energy (step 3)',
        () async {
      final now = DateTime.now();
      await db.into(db.todos).insert(TodosCompanion(
        id: const Value('actionless-2'),
        title: const Value('Actionless task'),
        userId: const Value('local'),
        createdAt: Value(now),
      ));
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      notifier.goToStep(2);
      await notifier.advanceStep(); // from Review Tasks (2) → Energy (3)

      final state = container.read(focusSessionPlanningProvider);
      expect(state.currentStep, 3);
    });
  });

  // ---------------------------------------------------------------------------
  // Review step actions
  // ---------------------------------------------------------------------------

  group('FocusSessionPlanningNotifier — review step actions', () {
    late GtdDatabase db;
    late ProviderContainer container;

    const userId = 'local';

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    Future<String> insertStaleTask() async {
      final now = DateTime.now();
      final id = 'stale-${now.microsecondsSinceEpoch}';
      final clarifiedAt = now.subtract(const Duration(hours: 2)).toUtc();
      final completedAt = now.subtract(const Duration(hours: 1)).toUtc();
      await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: const Value('Stale task'),
        userId: const Value(userId),
        createdAt: Value(now),
        lastClarifiedAt: Value(clarifiedAt),
      ));
      // Stale means an Action was completed after the last clarification.
      await db.into(db.actions).insert(ActionsCompanion(
        id: Value('done-$id'),
        outcomeId: Value(id),
        userId: const Value(userId),
        actionText: const Value('Earlier step'),
        role: const Value('done'),
        createdAt: Value(completedAt),
        doneAt: Value(completedAt),
      ));
      // The Action row is the grain the re-clarify predicate reads
      // (ADR-0001 story 3).
      await seedCurrentAction(
        db,
        outcomeId: id,
        text: 'Do the thing',
        userId: userId,
        createdAt: now,
      );
      return id;
    }

    Future<String> insertActionlessTask() async {
      final now = DateTime.now();
      final id = 'actionless-${now.microsecondsSinceEpoch}';
      await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: const Value('Actionless task'),
        userId: const Value(userId),
        createdAt: Value(now),
        // no Action row seeded → Actionless
      ));
      return id;
    }

    for (final (label, run) in <(
      String,
      Future<void> Function(FocusSessionPlanningNotifier, String)
    )>[
      ('confirmReviewItemRelevant', (n, id) => n.confirmReviewItemRelevant(id)),
      ('markReviewItemWaitingFor', (n, id) => n.markReviewItemWaitingFor(id)),
      ('markReviewItemDone', (n, id) => n.markReviewItemDone(id)),
      ('deferReviewItemToSomeday', (n, id) => n.deferReviewItemToSomeday(id)),
      ('trashReviewItem', (n, id) => n.trashReviewItem(id)),
    ]) {
      test('$label records nothing when the Outcome was deleted', () async {
        final id = await insertStaleTask();
        final notifier = container.read(focusSessionPlanningProvider.notifier);
        await db.todoDao.deleteOutcome(id);

        await run(notifier, id);

        final state = container.read(focusSessionPlanningProvider);
        expect(state.reviewNav.index, equals(0));
        expect(state.reviewActions, isEmpty);
      });
    }

    test('confirmReviewItemRelevant: stamps lastClarifiedAt; task leaves the needs-review queue; reviewIndex advances',
        () async {
      final id = await insertStaleTask();
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      expect(
          await db.todoDao.getNeedsReview(actionlessReviewCutoff: actionlessGateOpenCutoff), hasLength(1));

      await notifier.confirmReviewItemRelevant(id);

      expect(
          await db.todoDao.getNeedsReview(actionlessReviewCutoff: actionlessGateOpenCutoff), isEmpty);
      final state = container.read(focusSessionPlanningProvider);
      expect(state.reviewNav.index, 1);
    });

    test('recordNextActionReviewAndAdvance records the saved phrase and '
        'advances', () async {
      final id = await insertStaleTask();
      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.advanceStep(); // intro (0) → Clarify Inbox (1)
      await notifier.advanceStep(); // Clarify Inbox (1) → Review Tasks (2)

      // The route has landed: the user saved a new phrase.
      await db.todoDao.setCurrentActionText(id, 'Write the report');

      await notifier.recordNextActionReviewAndAdvance(id);

      final state = container.read(focusSessionPlanningProvider);
      expect(state.reviewNav.index, 1);
      expect(state.reviewActions[0]?.kind, ReviewActionKind.updateNextAction);
      expect(state.reviewActions[0]?.actionText, 'Write the report');
    });

    test('advancing into Review Tasks records which snapshot items are Stale',
        () async {
      final staleId = await insertStaleTask();
      final actionlessId = await insertActionlessTask();
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      await notifier.advanceStep(); // intro (0) → Clarify Inbox (1)
      await notifier.advanceStep(); // Clarify Inbox (1) → Review Tasks (2)

      final state = container.read(focusSessionPlanningProvider);
      expect(state.reviewNav.items!.map((t) => t.id),
          containsAll([staleId, actionlessId]));
      expect(state.reviewStaleIds, {staleId});
    });

    test('"Still relevant" on an Actionless item leaves it Actionless but '
        'out of the queue for the review interval', () async {
      final id = await insertActionlessTask();
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      await notifier.confirmReviewItemRelevant(id);

      expect(await db.actionDao.getCurrentAction(id), isNull);
      expect(
        await db.todoDao.getNeedsReview(
            actionlessReviewCutoff:
                container.read(actionlessReviewCutoffProvider)()),
        isEmpty,
      );
    });

    test('markReviewItemDone: task doneAt set; not in result; reviewIndex advances',
        () async {
      final id = await insertStaleTask();
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      await notifier.markReviewItemDone(id);

      expect(
          await db.todoDao.getNeedsReview(actionlessReviewCutoff: actionlessGateOpenCutoff), isEmpty);

      final todo = await db.todoDao.getTodo(id);
      expect(todo?.doneAt, isNotNull);

      final state = container.read(focusSessionPlanningProvider);
      expect(state.reviewNav.index, 1);
    });

    test('deferReviewItemToSomeday: stale task intent=maybe; leaves result; reviewIndex advances',
        () async {
      final id = await insertStaleTask();
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      await notifier.deferReviewItemToSomeday(id);

      expect(
          await db.todoDao.getNeedsReview(actionlessReviewCutoff: actionlessGateOpenCutoff), isEmpty);

      final todo = await db.todoDao.getTodo(id);
      expect(todo?.intent, 'maybe');

      final state = container.read(focusSessionPlanningProvider);
      expect(state.reviewNav.index, 1);
    });

    test('trashReviewItem: task intent=trash; not in result; reviewIndex advances',
        () async {
      final id = await insertStaleTask();
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      await notifier.trashReviewItem(id);

      expect(
          await db.todoDao.getNeedsReview(actionlessReviewCutoff: actionlessGateOpenCutoff), isEmpty);

      final todo = await db.todoDao.getTodo(id);
      expect(todo?.intent, 'trash');

      final state = container.read(focusSessionPlanningProvider);
      expect(state.reviewNav.index, 1);
    });

    test('deferReviewItemToSomeday on actionless task: leaves result; reviewIndex advances',
        () async {
      // intent=maybe is excluded from the review predicate, so the task leaves
      // the queue even when the Outcome is Actionless.
      final id = await insertActionlessTask();
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      await notifier.deferReviewItemToSomeday(id);

      expect(
          await db.todoDao.getNeedsReview(actionlessReviewCutoff: actionlessGateOpenCutoff), isEmpty);

      final state = container.read(focusSessionPlanningProvider);
      expect(state.reviewNav.index, 1);
    });

    test('markReviewItemWaitingFor on stale task: task leaves result; reviewIndex advances',
        () async {
      final id = await insertStaleTask();
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      expect(await db.todoDao.getNeedsReview(actionlessReviewCutoff: actionlessGateOpenCutoff), hasLength(1));

      await notifier.markReviewItemWaitingFor(id);

      expect(await db.todoDao.getNeedsReview(actionlessReviewCutoff: actionlessGateOpenCutoff), isEmpty);

      final state = container.read(focusSessionPlanningProvider);
      expect(state.reviewNav.index, 1);
    });

    test('markReviewItemWaitingFor on actionless task: mints no Action; task remains in needs-review',
        () async {
      // Routing is intent-only; per the orthogonality model, the
      // user-action axis (the current Action) is not touched by a route
      // to waitingFor. An actionless task therefore stays in the
      // re-clarification queue until the dialog records a phrase.
      final id = await insertActionlessTask();
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      expect(await db.todoDao.getNeedsReview(actionlessReviewCutoff: actionlessGateOpenCutoff), hasLength(1));

      await notifier.markReviewItemWaitingFor(id);

      expect(await db.actionDao.getCurrentAction(id), isNull,
          reason: 'orthogonality: routing must not mint a current Action');

      final state = container.read(focusSessionPlanningProvider);
      expect(state.reviewNav.index, 1);
    });

    // ---- Re-selection (back + different action) --------------------------------

    test('markDone then back then deferToSomeday: done_at cleared, intent=maybe',
        () async {
      final id = await insertStaleTask();
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      // Load review items the same way the UI does.
      await notifier.advanceStep(); // intro (0) → Clarify Inbox (1)
      await notifier.advanceStep(); // Clarify Inbox (1) → Review Tasks (2)
      expect(container.read(focusSessionPlanningProvider).reviewNav.items, hasLength(1));

      await notifier.markReviewItemDone(id);

      final afterDone = await db.todoDao.getTodo(id);
      expect(afterDone?.doneAt, isNotNull);

      notifier.reviewBack();

      await notifier.deferReviewItemToSomeday(id);

      final afterSomeday = await db.todoDao.getTodo(id);
      expect(afterSomeday?.doneAt, isNull, reason: 'done_at must be cleared');
      expect(afterSomeday?.intent, 'maybe');
    });

    test('trashReviewItem then back then markDone: done_at set (intent left as-is)',
        () async {
      final id = await insertStaleTask();
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      await notifier.advanceStep(); // intro (0) → Clarify Inbox (1)
      await notifier.advanceStep(); // Clarify Inbox (1) → Review Tasks (2)
      expect(container.read(focusSessionPlanningProvider).reviewNav.items, hasLength(1));

      await notifier.trashReviewItem(id);

      final afterTrash = await db.todoDao.getTodo(id);
      expect(afterTrash?.intent, 'trash');

      notifier.reviewBack();

      await notifier.markReviewItemDone(id);

      final afterDone = await db.todoDao.getTodo(id);
      // intent is irrelevant for done tasks — it is left as-is, not reset.
      expect(afterDone?.doneAt, isNotNull);
    });

    test('trash then back then confirmRelevant: intent reset to next',
        () async {
      final id = await insertStaleTask();
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      await notifier.advanceStep(); // intro (0) → Clarify Inbox (1)
      await notifier.advanceStep(); // Clarify Inbox (1) → Review Tasks (2)

      await notifier.trashReviewItem(id);

      notifier.reviewBack();

      await notifier.confirmReviewItemRelevant(id);

      final task = await db.todoDao.getTodo(id);
      expect(task?.intent, 'next',
          reason: 'stamp actions expect an active task; intent must be restored');
      expect(task?.doneAt, isNull);
    });

    test('set an Action then back then deferToSomeday: the Action is preserved',
        () async {
      final id = await insertActionlessTask();
      final notifier = container.read(focusSessionPlanningProvider.notifier);

      await notifier.advanceStep(); // intro (0) → Clarify Inbox (1)
      await notifier.advanceStep(); // Clarify Inbox (1) → Review Tasks (2)

      // The Action write itself is not the subject here — re-selection is —
      // so it goes straight to the DAO rather than through a review helper.
      await db.todoDao.setCurrentActionText(id, 'Draft the brief');

      notifier.reviewBack();

      await notifier.deferReviewItemToSomeday(id);

      final task = await db.todoDao.getTodo(id);
      expect(task?.intent, 'maybe');
      expect((await db.actionDao.getCurrentAction(id))?.actionText,
          'Draft the brief',
          reason: 'the current Action must not be reverted going to someday');
    });
  });

  // ---------------------------------------------------------------------------
  // 'rollover' Disposition → next-session pre-selection
  //
  // CONTEXT.md (Engagement, Disposition):
  //   rollover — pre-select this Outcome for the next FocusSession's
  //   Planning (user can deselect there).
  //
  // The build() of FocusSessionPlanningNotifier schedules a microtask that
  // reads the most-recently-closed session's rollover task IDs and prepends
  // them to pendingSelectedTaskIds.
  // ---------------------------------------------------------------------------

  group("FocusSessionPlanningNotifier — 'rollover' pre-selection", () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    Future<void> insertTodo(String id) async {
      final now = DateTime.now();
      await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Task $id'),
        userId: const Value('local'),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
    }

    test(
        'pendingSelectedTaskIds includes IDs from the most-recently-closed '
        "session's 'rollover' disposition", () async {
      await insertTodo('X');
      await insertTodo('Y');

      // Close a session with X dispositioned 'rollover'; Y dispositioned 'leave'.
      final sid = await db.focusSessionDao.openSession(
        userId: 'local',
        taskIds: ['X', 'Y'],
        now: DateTime(2026, 5, 1, 9, 0),
      );
      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sid,
        dispositions: {'X': 'rollover', 'Y': 'leave'},
        now: DateTime(2026, 5, 1, 17, 0),
      );

      // Read the provider — build() schedules the rollover preload via a
      // microtask that awaits a DAO read. Poll for the expected state so we
      // don't assert before the async preload settles.
      container.read(focusSessionPlanningProvider);
      await _settleUntil(() => container
          .read(focusSessionPlanningProvider)
          .pendingSelectedTaskIds
          .contains('X'));

      final state = container.read(focusSessionPlanningProvider);
      expect(state.pendingSelectedTaskIds, contains('X'),
          reason:
              "rollover-dispositioned Outcomes pre-select for the next session's Planning.");
      expect(state.pendingSelectedTaskIds, isNot(contains('Y')),
          reason: 'leave-dispositioned Outcomes do not pre-select.');
    });

    test(
        'pendingSelectedTaskIds is empty when the prior session had no '
        'rollover dispositions', () async {
      await insertTodo('Y');
      final sid = await db.focusSessionDao.openSession(
        userId: 'local',
        taskIds: ['Y'],
        now: DateTime(2026, 5, 1, 9, 0),
      );
      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sid,
        dispositions: {'Y': 'leave'},
        now: DateTime(2026, 5, 1, 17, 0),
      );

      // Empty is also the initial state, so there's no positive signal to poll
      // for; drain the event queue fully to let the preload run, then assert.
      container.read(focusSessionPlanningProvider);
      await pumpEventQueue();

      final state = container.read(focusSessionPlanningProvider);
      expect(state.pendingSelectedTaskIds, isEmpty);
    });
  });

  // ---------------------------------------------------------------------------
  // Rollover pre-selection is recomputed on every planning ENTRY, not once per
  // notifier build (#461).
  //
  // build()'s microtask fires once per process. Every in-process replan path —
  // the sequenced Shutdown → Planning gate (reEnterPlanning) and a warm-process
  // return to the planning screen (mount hook) — bypassed it, so carried-over
  // tasks arrived unselected. ensureRolloverPreload() closes the gap: idempotent,
  // skipped while a session is open, and its merge respects both the pending and
  // the reviewed lists so a deselected task is never resurrected.
  // ---------------------------------------------------------------------------

  group("FocusSessionPlanningNotifier — rollover preload on replan", () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = _container(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    Future<void> insertTodo(String id) async {
      final now = DateTime.now();
      await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Task $id'),
        userId: const Value('local'),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
    }

    /// Seeds an Outcome that waits on a Person, whose current Action carries a
    /// **Follow-up** of [from].
    ///
    /// A wait is on Next only once that Follow-up is due (CONTEXT.md § Next),
    /// so the date decides whether the Outcome is carried over.
    Future<void> insertWait(String id, DateTime from) async {
      final now = DateTime.now();
      await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Outcome $id'),
        intent: const Value('next'),
        userId: const Value('local'),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
      await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('alice'),
        name: Value('Alice'),
        type: Value('person'),
        userId: Value('local'),
      ));
      await db.tagDao.assignTag(id, 'alice', 'local');
      await seedCurrentAction(
        db,
        outcomeId: id,
        text: 'Chase $id',
        userId: 'local',
      );
      final action = (await db.actionDao.getCurrentAction(id))!;
      await db.actionDao
          .setTimeContext(action.id, TimeContext.create(fromDate: from)!);
    }

    /// A container whose clock stands still, so the follow-up day the provider
    /// reads is the day the test means.
    ProviderContainer containerAt(DateTime now) {
      final c = ProviderContainer(overrides: [
        ...pinAllOnOneScreen,
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
      ]);
      addTearDown(c.dispose);
      return c;
    }

    test(
        'reEnterPlanning pre-selects the just-closed session\'s rollover tasks '
        '(same-process replan — primary repro)', () async {
      await insertTodo('A');
      await insertTodo('B');

      // Open a session (A, B). build()'s preload skips while it is open.
      final sid = await db.focusSessionDao.openSession(
        userId: 'local',
        taskIds: ['A', 'B'],
        now: DateTime(2026, 5, 1, 9, 0),
      );
      container.read(focusSessionPlanningProvider);
      await pumpEventQueue();
      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        isEmpty,
        reason: 'no rollover preload while a session is open',
      );

      // Close it with A rollover, B leave — the sequenced-gate close.
      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sid,
        dispositions: {'A': 'rollover', 'B': 'leave'},
        now: DateTime(2026, 5, 1, 17, 0),
      );

      // The in-process replan path. build() will NOT run again this process.
      await container
          .read(focusSessionPlanningProvider.notifier)
          .reEnterPlanning();

      final state = container.read(focusSessionPlanningProvider);
      expect(state.pendingSelectedTaskIds, contains('A'),
          reason:
              'carried-over tasks arrive pre-selected on the in-process replan (AC1).');
      expect(state.pendingSelectedTaskIds, isNot(contains('B')),
          reason: 'leave-dispositioned tasks do not pre-select.');
    });

    test(
        'a cold start with a session open does not preload a prior period\'s '
        'rollovers; the next replan preloads the correct session', () async {
      await insertTodo('X');
      await insertTodo('Y');
      await insertTodo('Z');

      // Period 1: close a session carrying X over.
      final s1 = await db.focusSessionDao.openSession(
        userId: 'local',
        taskIds: ['X'],
        now: DateTime(2026, 5, 1, 9, 0),
      );
      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: s1,
        dispositions: {'X': 'rollover'},
        now: DateTime(2026, 5, 1, 17, 0),
      );
      // Period 2: a session is now open (the plan built from X already consumed
      // that rollover; Y is a fresh member of this plan).
      final s2 = await db.focusSessionDao.openSession(
        userId: 'local',
        taskIds: ['X', 'Y', 'Z'],
        now: DateTime(2026, 5, 2, 9, 0),
      );

      // Fresh cold start while s2 is open: build()'s preload must NOT drag X's
      // stale rollover into the draft.
      container.read(focusSessionPlanningProvider);
      await pumpEventQueue();
      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        isEmpty,
        reason: 'the skip-while-open guard prevents a stale preload.',
      );

      // Close s2 carrying Y over; the replan preloads s2 (Y), not s1 (X).
      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: s2,
        dispositions: {'X': 'leave', 'Z': 'leave', 'Y': 'rollover'},
        now: DateTime(2026, 5, 2, 17, 0),
      );
      await container
          .read(focusSessionPlanningProvider.notifier)
          .reEnterPlanning();

      final state = container.read(focusSessionPlanningProvider);
      expect(state.pendingSelectedTaskIds, ['Y'],
          reason: 'only the most-recently-closed session\'s rollovers preload.');
    });

    test(
        'ensureRolloverPreload is idempotent and respects the reviewed list '
        '(warm-process mount hook + deselect + undo)', () async {
      await insertTodo('A');

      // build() runs while there is no closed session → empty preload.
      final notifier =
          container.read(focusSessionPlanningProvider.notifier);
      await pumpEventQueue();
      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        isEmpty,
      );

      // A session closes carrying A over — WITHOUT routing through
      // reEnterPlanning (the warm-process return-to-screen case).
      final sid = await db.focusSessionDao.openSession(
        userId: 'local',
        taskIds: ['A'],
        now: DateTime(2026, 5, 1, 9, 0),
      );
      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sid,
        dispositions: {'A': 'rollover'},
        now: DateTime(2026, 5, 1, 17, 0),
      );

      // The mount hook fires ensureRolloverPreload() directly.
      await notifier.ensureRolloverPreload();
      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        ['A'],
        reason: 'the mount hook pre-selects the rollover on a warm process.',
      );

      // Idempotent — a repeated call adds no duplicate.
      await notifier.ensureRolloverPreload();
      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        ['A'],
      );

      // Deselect A (skipTask records it as reviewed). A later preload must not
      // resurrect a task the user deliberately skipped.
      notifier.skipTask('A');
      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        isNot(contains('A')),
      );
      await notifier.ensureRolloverPreload();
      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        isNot(contains('A')),
        reason: 'the reviewed-ids merge guard keeps a skipped task out (AC2).',
      );

      // Undo the review: undoTaskReview clears A from BOTH lists, returning it
      // to the unreviewed pool. A subsequent preload then legitimately restores
      // it as the rollover default — the intended default-restoration edge.
      notifier.undoTaskReview('A');
      await notifier.ensureRolloverPreload();
      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        ['A'],
        reason:
            'undoTaskReview returns A to the unreviewed pool, so the rollover '
            'default is restored on the next preload.',
      );
    });

    test(
        'a pre-selected wait leaves the draft when its Follow-up is no longer '
        'due', () async {
      final container = containerAt(DateTime(2026, 12, 13, 22, 0));

      // A wait whose Follow-up is due today, carried over from a closed
      // session.
      await insertWait('W', DateTime(2026, 12, 13));
      final sid = await db.focusSessionDao.openSession(
        userId: 'local',
        taskIds: ['W'],
        now: DateTime(2026, 5, 1, 9, 0),
      );
      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sid,
        dispositions: {'W': 'rollover'},
        now: DateTime(2026, 5, 1, 17, 0),
      );

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.ensureRolloverPreload();
      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        ['W'],
        reason: 'a wait whose Follow-up is due is carried over.',
      );

      // The Follow-up moves to tomorrow: the wait leaves Next.
      final action = (await db.actionDao.getCurrentAction('W'))!;
      await db.actionDao.setTimeContext(
        action.id,
        TimeContext.create(fromDate: DateTime(2026, 12, 14))!,
      );

      await notifier.ensureRolloverPreload();
      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        isEmpty,
        reason:
            'the wait left Next, so the pre-selection that carried it over is '
            'withdrawn — Start Day must not commit it.',
      );
    });

    test(
        'a wait whose Follow-up moves in place is not committed by Start Day',
        () async {
      final container = containerAt(DateTime(2026, 12, 13, 22, 0));

      // A wait whose Follow-up is due today, carried over from a closed
      // session: the pre-selection adds it to the draft.
      await insertWait('W', DateTime(2026, 12, 13));
      final sid = await db.focusSessionDao.openSession(
        userId: 'local',
        taskIds: ['W'],
        now: DateTime(2026, 5, 1, 9, 0),
      );
      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sid,
        dispositions: {'W': 'rollover'},
        now: DateTime(2026, 5, 1, 17, 0),
      );

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.ensureRolloverPreload();
      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        ['W'],
        reason: 'a wait whose Follow-up is due is carried over.',
      );

      // The in-place edit: the user opens the wait from Today's Plan and
      // moves its Follow-up to tomorrow. The peek editor writes through the
      // task detail notifier — no preload runs and planning does not
      // remount — so the draft still holds the id.
      final action = (await db.actionDao.getCurrentAction('W'))!;
      await db.actionDao.setTimeContext(
        action.id,
        TimeContext.create(fromDate: DateTime(2026, 12, 14))!,
      );

      await notifier.startDay();

      // The plan members of the session this Start Day opened: the setup's
      // closed session carries its own member rows.
      final startedSessionId =
          container.read(focusSessionPlanningProvider).startedSessionId!;
      final sessionTasks = await db.select(db.focusSessionTasks).get();
      expect(
        sessionTasks
            .where((t) => t.focusSessionId == startedSessionId)
            .map((t) => t.taskId),
        isNot(contains('W')),
        reason:
            'the wait left Next, so the day must not commit it: the Follow-up '
            'gates the Outcome it belongs to.',
      );
      await _settleDatabaseWork(db);
    });

    test(
        'an Outcome the user picked is committed even when its Follow-up moved',
        () async {
      final container = containerAt(DateTime(2026, 12, 13, 22, 0));

      // A wait whose Follow-up is tomorrow: it is not on Next yet.
      await insertWait('V', DateTime(2026, 12, 14));
      final sid = await db.focusSessionDao.openSession(
        userId: 'local',
        taskIds: ['V'],
        now: DateTime(2026, 5, 1, 9, 0),
      );
      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sid,
        dispositions: {'V': 'rollover'},
        now: DateTime(2026, 5, 1, 17, 0),
      );

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.ensureRolloverPreload();
      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        isEmpty,
        reason: 'a wait whose Follow-up is not due is not carried over.',
      );

      // The user picks it from the plan search anyway: the search may find a
      // wait that is not due.
      notifier.selectTasks(['V']);

      // Its Follow-up moves further out: still not on Next.
      final action = (await db.actionDao.getCurrentAction('V'))!;
      await db.actionDao.setTimeContext(
        action.id,
        TimeContext.create(fromDate: DateTime(2026, 12, 15))!,
      );

      await notifier.startDay();

      // The plan members of the session this Start Day opened: the setup's
      // closed session carries its own member rows.
      final startedSessionId =
          container.read(focusSessionPlanningProvider).startedSessionId!;
      final sessionTasks = await db.select(db.focusSessionTasks).get();
      expect(
        sessionTasks
            .where((t) => t.focusSessionId == startedSessionId)
            .map((t) => t.taskId),
        contains('V'),
        reason:
            "the user's own pick is theirs: only the pre-selection's defaults "
            'are withdrawn.',
      );
      await _settleDatabaseWork(db);
    });

    test(
        'reconcileRolloverSelections withdraws a default that has left Next',
        () async {
      final container = containerAt(DateTime(2026, 12, 13, 22, 0));

      await insertWait('W', DateTime(2026, 12, 13));
      final sid = await db.focusSessionDao.openSession(
        userId: 'local',
        taskIds: ['W'],
        now: DateTime(2026, 5, 1, 9, 0),
      );
      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sid,
        dispositions: {'W': 'rollover'},
        now: DateTime(2026, 5, 1, 17, 0),
      );

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.ensureRolloverPreload();
      expect(
        container.read(focusSessionPlanningProvider).rolloverSelectedTaskIds,
        ['W'],
        reason: 'the pre-selection added the wait as its own default.',
      );

      // The in-place edit, with no preload and no remount behind it.
      final action = (await db.actionDao.getCurrentAction('W'))!;
      await db.actionDao.setTimeContext(
        action.id,
        TimeContext.create(fromDate: DateTime(2026, 12, 14))!,
      );

      await notifier.reconcileRolloverSelections();

      final state = container.read(focusSessionPlanningProvider);
      expect(
        state.pendingSelectedTaskIds,
        isEmpty,
        reason: 'the wait left Next, so the default is withdrawn.',
      );
      expect(
        state.rolloverSelectedTaskIds,
        isEmpty,
        reason: 'a withdrawn default is no longer the pre-selection\'s.',
      );
    });

    test(
        'an Outcome the user picked stays in the draft when it is not on Next',
        () async {
      final container = containerAt(DateTime(2026, 12, 13, 22, 0));

      // A wait whose Follow-up is tomorrow: it is not on Next yet.
      await insertWait('V', DateTime(2026, 12, 14));
      final sid = await db.focusSessionDao.openSession(
        userId: 'local',
        taskIds: ['V'],
        now: DateTime(2026, 5, 1, 9, 0),
      );
      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sid,
        dispositions: {'V': 'rollover'},
        now: DateTime(2026, 5, 1, 17, 0),
      );

      final notifier = container.read(focusSessionPlanningProvider.notifier);
      await notifier.ensureRolloverPreload();
      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        isEmpty,
        reason: 'a wait whose Follow-up is not due is not carried over.',
      );

      // The user picks it from the plan search anyway: the search may find a
      // wait that is not due.
      notifier.selectTasks(['V']);
      await notifier.ensureRolloverPreload();
      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        ['V'],
        reason:
            "the user's own pick is theirs: the pre-selection never added it, "
            'so it is not withdrawn.',
      );
    });

    test(
        'cold start with no open session preloads the last closed session\'s '
        'rollover (characterization — works-case pinned)', () async {
      await insertTodo('X');
      final sid = await db.focusSessionDao.openSession(
        userId: 'local',
        taskIds: ['X'],
        now: DateTime(2026, 5, 1, 9, 0),
      );
      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sid,
        dispositions: {'X': 'rollover'},
        now: DateTime(2026, 5, 1, 17, 0),
      );

      // Fresh container, no open session: build()'s microtask preloads X.
      container.read(focusSessionPlanningProvider);
      await _settleUntil(() => container
          .read(focusSessionPlanningProvider)
          .pendingSelectedTaskIds
          .contains('X'));

      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        contains('X'),
      );
    });

    test(
        'overlapping ensureRolloverPreload calls pre-select each rollover '
        'exactly once', () async {
      await insertTodo('A');
      final sid = await db.focusSessionDao.openSession(
        userId: 'local',
        taskIds: ['A'],
        now: DateTime(2026, 5, 1, 9, 0),
      );
      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sid,
        dispositions: {'A': 'rollover'},
        now: DateTime(2026, 5, 1, 17, 0),
      );

      // The real overlap: reading the notifier schedules build()'s microtask
      // preload, and the planning screen's mount hook fires its own
      // ensureRolloverPreload() without awaiting. Fire both explicit calls
      // unawaited so all three interleave over the async DAO reads.
      final notifier = container.read(focusSessionPlanningProvider.notifier);
      final first = notifier.ensureRolloverPreload();
      final second = notifier.ensureRolloverPreload();
      await Future.wait([first, second]);
      // Let build()'s microtask preload land too.
      await _settleUntil(() => container
          .read(focusSessionPlanningProvider)
          .pendingSelectedTaskIds
          .contains('A'));

      expect(
        container.read(focusSessionPlanningProvider).pendingSelectedTaskIds,
        ['A'],
        reason:
            'the merge reads pendingSelectedTaskIds and commits in the same '
            'synchronous run after the last await, so overlapping preloads '
            'cannot double-insert a rollover id.',
      );
    });
  });

  group('actionlessReviewCutoffProvider', () {
    const userId = 'local';
    late GtdDatabase db;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      db = GtdDatabase(NativeDatabase.memory());
    });

    tearDown(() async => db.close());

    ProviderContainer containerAt(DateTime now) {
      final container = ProviderContainer(overrides: [
        ...pinAllOnOneScreen,
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
      ]);
      addTearDown(container.dispose);
      return container;
    }

    test('is the Evening Shutdown anchor opening the current period, stepped '
        'back interval − 1 calendar days', () {
      // Default shutdown time is 18:00. After today's anchor, the period
      // opened at 18:00 today.
      expect(
        containerAt(DateTime(2026, 7, 15, 20, 0))
            .read(actionlessReviewCutoffProvider)(),
        DateTime(2026, 7, 9, 18, 0),
      );
      // Planning before the anchor belongs to the period opened yesterday.
      expect(
        containerAt(DateTime(2026, 7, 15, 7, 30))
            .read(actionlessReviewCutoffProvider)(),
        DateTime(2026, 7, 8, 18, 0),
      );
    });

    // The runner's timezone is process-wide, so this does not cross a real DST
    // transition on CI; it pins the calendar-step arithmetic (the wall-clock
    // time survives the step) in whatever zone the runner uses.
    test('keeps the wall-clock time when stepping back whole calendar days',
        () {
      expect(
        containerAt(DateTime(2026, 11, 4, 20, 0))
            .read(actionlessReviewCutoffProvider)(),
        DateTime(2026, 10, 29, 18, 0),
      );
    });

    test('recomputes the cutoff on each call, so a persistent container '
        'follows the clock across the Evening Shutdown boundary', () {
      var now = DateTime(2026, 7, 15, 17, 59);
      final container = ProviderContainer(overrides: [
        ...pinAllOnOneScreen,
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
      ]);
      addTearDown(container.dispose);
      final cutoff = container.read(actionlessReviewCutoffProvider);

      expect(cutoff(), DateTime(2026, 7, 8, 18, 0));
      now = DateTime(2026, 7, 15, 18, 1);
      expect(cutoff(), DateTime(2026, 7, 9, 18, 0));
      // A fresh read of the provider hands out the same live function.
      expect(container.read(actionlessReviewCutoffProvider)(),
          DateTime(2026, 7, 9, 18, 0));
    });

    test('an Actionless Outcome kept on Monday returns on the seventh '
        'planning day, not before', () async {
      final keptAt = DateTime(2026, 7, 6, 8, 15);
      await db.into(db.todos).insert(TodosCompanion(
        id: const Value('kept'),
        title: const Value('Kept Actionless'),
        userId: const Value(userId),
        createdAt: Value(keptAt),
        lastClarifiedAt: Value(keptAt.toUtc()),
      ));

      Future<bool> surfacesAt(DateTime planningTime) async {
        final cutoff =
            containerAt(planningTime).read(actionlessReviewCutoffProvider)();
        final queue =
            await db.todoDao.getNeedsReview(actionlessReviewCutoff: cutoff);
        return queue.any((t) => t.id == 'kept');
      }

      for (var day = 7; day <= 12; day++) {
        expect(await surfacesAt(DateTime(2026, 7, day, 8, 15)), isFalse,
            reason: 'July $day is inside the interval');
      }
      expect(await surfacesAt(DateTime(2026, 7, 13, 8, 15)), isTrue);
    });
  });
}
