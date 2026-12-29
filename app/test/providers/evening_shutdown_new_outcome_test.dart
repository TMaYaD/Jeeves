/// Tests for the work the user typed a title for at the Evening Shutdown
/// question (#1350).
///
/// A title becomes a real Outcome at Close Day, through the usual capture
/// path, and the minutes the user stated are logged against it: one closed
/// stint on the session being closed, one `leave` Disposition, and no Plan
/// row. Nothing is written before Close Day.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/habit_commitment.dart' show habitDayKey;
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/evening_shutdown_provider.dart';
import 'package:jeeves/services/notification_service.dart';

import '../test_helpers.dart';

const _uid = 'local';

ProviderContainer _container(GtdDatabase db) => ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
      ],
    );

Future<String> _openSessionWith(GtdDatabase db, List<String> taskIds) =>
    db.focusSessionDao.openSession(userId: _uid, taskIds: taskIds);

/// The Outcomes carrying [title].
Future<List<Todo>> _outcomesTitled(GtdDatabase db, String title) async =>
    (await db.select(db.todos).get())
        .where((outcome) => outcome.title == title)
        .toList();

/// The Captures carrying [title].
Future<List<Capture>> _capturesTitled(GtdDatabase db, String title) async =>
    (await db.select(db.captures).get())
        .where((capture) => capture.title == title)
        .toList();

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Held typed-in work', () {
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

    /// The local calendar day the session started on — the day
    /// [EveningShutdownNotifier.closeAfterAllDone] is given.
    Future<String> closingDayOfSession(String sessionId) async {
      final session = await db.focusSessionDao.getSessionById(sessionId);
      return habitDayKey(DateTime.parse(session!.startedAt).toLocal());
    }

    test('holding a title holds it, and writes nothing', () async {
      final notifier = container.read(eveningShutdownProvider.notifier);

      await notifier.holdNewOutcomeTime('Call the plumber', 45);

      final held = container.read(eveningShutdownProvider).heldNewOutcomeTimes;
      expect(held, hasLength(1));
      final entry = held.values.single;
      expect(entry.title, 'Call the plumber');
      expect(entry.minutes, 45);
      expect(entry.captureId, isNotEmpty);
      expect(entry.outcomeId, isNotEmpty);
      expect(await db.select(db.todos).get(), isEmpty);
      expect(await db.select(db.captures).get(), isEmpty);
    });

    test('the same title twice is one entry with the minutes added up',
        () async {
      final notifier = container.read(eveningShutdownProvider.notifier);

      await notifier.holdNewOutcomeTime('Call the plumber', 45);
      await notifier.holdNewOutcomeTime('  call the plumber  ', 15);

      final held = container.read(eveningShutdownProvider).heldNewOutcomeTimes;
      expect(held, hasLength(1));
      expect(held.values.single.minutes, 60);
    });

    test('a blank title or no minutes is ignored', () async {
      final notifier = container.read(eveningShutdownProvider.notifier);

      await notifier.holdNewOutcomeTime('   ', 45);
      await notifier.holdNewOutcomeTime('Call the plumber', 0);

      expect(container.read(eveningShutdownProvider).heldNewOutcomeTimes, isEmpty);
    });

    test('removing an entry drops it', () async {
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.holdNewOutcomeTime('Call the plumber', 45);
      final key = container.read(eveningShutdownProvider)
          .heldNewOutcomeTimes
          .keys
          .single;

      notifier.removeNewOutcomeTime(key);

      expect(container.read(eveningShutdownProvider).heldNewOutcomeTimes, isEmpty);
    });

    test('a new session resets the question and the held titles', () async {
      final notifier = container.read(eveningShutdownProvider.notifier);
      await _openSessionWith(db, []);
      await notifier.markStarted();
      notifier.finishAnythingElseStep();
      await notifier.holdNewOutcomeTime('Call the plumber', 45);
      expect(container.read(eveningShutdownProvider).anythingElseStepDone, isTrue);

      // A different session is a new performance: the question is owed again,
      // and yesterday's work must not be written on today's session.
      await db.focusSessionDao
          .closeSession(sessionId: (await db.focusSessionDao.getActiveSession())!.id);
      await _openSessionWith(db, []);
      await notifier.markStarted();

      expect(container.read(eveningShutdownProvider).anythingElseStepDone, isFalse);
      expect(container.read(eveningShutdownProvider).heldNewOutcomeTimes, isEmpty);
    });

    test('closeDay makes the Outcome and logs the time against the session',
        () async {
      final sessionId = await _openSessionWith(db, []);
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.holdNewOutcomeTime('Call the plumber', 45);
      final outcomeId = container.read(eveningShutdownProvider)
          .heldNewOutcomeTimes
          .values
          .single
          .outcomeId;

      await notifier.closeDay();

      // The Outcome, made through the capture path: on Next, with the title
      // as its current Action.
      final outcome = await db.todoDao.getTodo(outcomeId);
      expect(outcome, isNotNull);
      expect(outcome!.title, 'Call the plumber');
      expect(outcome.intent, 'next');
      expect(outcome.doneAt, isNull);
      expect((await db.actionDao.getCurrentAction(outcomeId))?.actionText,
          'Call the plumber');

      // The Capture is the record of it, and it is not left in the Inbox.
      final captures = await db.select(db.captures).get();
      expect(captures, hasLength(1));
      expect(captures.single.title, 'Call the plumber');
      expect(captures.single.clarifiedAt, isNotNull);
      expect(await db.captureDao.outcomeIdsForCapture(captures.single.id),
          [outcomeId]);

      // The time: one closed stint on that Action, on the session that
      // closed.
      final logs = await db.select(db.timeLogs).get();
      expect(logs, hasLength(1));
      expect(logs.single.taskId, outcomeId);
      expect(logs.single.focusSessionId, sessionId);
      final started = DateTime.parse(logs.single.startedAt);
      final ended = DateTime.parse(logs.single.endedAt!);
      expect(ended.difference(started), const Duration(minutes: 45));

      // Off the Plan, and disposed of: it was never planned.
      expect(await db.select(db.focusSessionTasks).get(), isEmpty);
      final dispositions = await db.select(db.focusSessionDispositions).get();
      expect(dispositions, hasLength(1));
      expect(dispositions.single.taskId, outcomeId);
      expect(dispositions.single.disposition, 'leave');

      // The state is reset: the ritual is over.
      expect(container.read(eveningShutdownProvider).heldNewOutcomeTimes, isEmpty);
    });

    test('a successful close names no typed title as unsaved', () async {
      await _openSessionWith(db, []);
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.holdNewOutcomeTime('Call the plumber', 45);

      final result = await notifier.closeDay();

      expect(
        result.unsavedDurations,
        isEmpty,
        reason: 'the minutes the user stated were written, so nothing is '
            'named as not saved',
      );
    });

    test('a title the close did not write is named as unsaved', () async {
      // The entry belongs to the session it was stated in. Another session
      // is closed, so the close never made its Outcome and never wrote its
      // stint: the minutes are named as not saved.
      final stated = await _openSessionWith(db, []);
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.holdNewOutcomeTime('Call the plumber', 45);
      await db.focusSessionDao.closeSession(sessionId: stated);
      await _openSessionWith(db, []);

      final result = await notifier.closeDay();

      expect(result.unsavedDurations.values, ['Call the plumber']);
      expect(await db.select(db.timeLogs).get(), isEmpty,
          reason: 'the stint belonged to the session that was closed before');
    });

    test('a refused close writes no Outcome, and a retry writes none either',
        () async {
      // An Outcome with no Action and no title: there is nothing to put the
      // minutes on, and none can be minted for it. Its stint refuses the
      // close, which is the failure the retry has to survive.
      final now = DateTime.now();
      await db.into(db.todos).insert(TodosCompanion(
            id: const Value('X'),
            title: const Value(''),
            intent: const Value('next'),
            userId: const Value(_uid),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
      final sessionId = await _openSessionWith(db, []);
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.holdOffPlanTime((await db.todoDao.getTodo('X'))!, 30);
      await notifier.holdNewOutcomeTime('Call the plumber', 45);

      await expectLater(
        notifier.closeDay(),
        throwsA(isA<ManualTimeLogRefused>()),
      );
      expect((await db.focusSessionDao.getSessionById(sessionId))!.endedAt,
          isNull);

      // The close rolled back, and the Outcome the user typed with it: a
      // refusal leaves nothing behind, so the user is not left with an
      // Outcome they asked for and then took back.
      expect(await _outcomesTitled(db, 'Call the plumber'), isEmpty);
      expect(await _capturesTitled(db, 'Call the plumber'), isEmpty);

      // The retry refuses the same way, and leaves nothing behind either.
      await expectLater(
        notifier.closeDay(),
        throwsA(isA<ManualTimeLogRefused>()),
      );

      expect(await _outcomesTitled(db, 'Call the plumber'), isEmpty);
      expect(await _capturesTitled(db, 'Call the plumber'), isEmpty);
    });

    test('an all-done close that refuses writes no Outcome', () async {
      // An Outcome on the Review surface that is not finished: the all-done
      // close has no review to give it, so it refuses.
      final now = DateTime.now();
      await db.into(db.todos).insert(TodosCompanion(
            id: const Value('A'),
            title: const Value('Task A'),
            intent: const Value('next'),
            userId: const Value(_uid),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
      final sessionId = await _openSessionWith(db, ['A']);
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.holdNewOutcomeTime('Call the plumber', 45);

      final close = await notifier
          .closeAfterAllDone(await closingDayOfSession(sessionId));

      expect(close.closed, isFalse);
      expect(await db.focusSessionDao.getActiveSession(), isNotNull,
          reason: 'the session is still open: the close refused');
      expect(await _outcomesTitled(db, 'Call the plumber'), isEmpty,
          reason: 'the refused close rolled the creation back with it');
      expect(await _capturesTitled(db, 'Call the plumber'), isEmpty);
      expect(await db.select(db.timeLogs).get(), isEmpty);
      expect(container.read(eveningShutdownProvider).heldNewOutcomeTimes,
          hasLength(1),
          reason: 'the typed title is still held for a close that can finish');
    });

    test('closeAfterAllDone with only a typed entry closes and writes',
        () async {
      final sessionId = await _openSessionWith(db, []);
      final notifier = container.read(eveningShutdownProvider.notifier);
      await notifier.holdNewOutcomeTime('Call the plumber', 45);
      final outcomeId = container.read(eveningShutdownProvider)
          .heldNewOutcomeTimes
          .values
          .single
          .outcomeId;

      final close = await notifier
          .closeAfterAllDone(await closingDayOfSession(sessionId));
      expect(close.closed, isTrue);
      expect(await db.focusSessionDao.getActiveSession(), isNull);

      final logs = await db.select(db.timeLogs).get();
      expect(logs, hasLength(1));
      expect(logs.single.taskId, outcomeId);
    });
  });
}
