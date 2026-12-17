/// The all-done close refuses while the session's Review surface holds an
/// Outcome that is not completed (issue #1349).
///
/// Every non-completed Outcome on the Review surface leaves the session with a
/// Disposition (CONTEXT.md § Disposition). The all-done close has no review to
/// give one, so it can only close a session whose surface holds nothing
/// unfinished — and the check has to run inside the transaction that closes
/// the session, or an Outcome that joins the surface in between would be left
/// behind without its Disposition.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/domain_op_capture.dart';

import '../test_helpers.dart';

const _userId = 'surface-user';
final _t0 = DateTime.utc(2026, 7, 1, 9);
final _close = DateTime.utc(2026, 7, 1, 17);

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late RecordingDomainOpCapture capture;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    capture = RecordingDomainOpCapture();
    db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
  });
  tearDown(() => db.close());

  /// Seeds an Outcome with a current Action, completed or not.
  Future<void> seedOutcome(String id, {bool done = false}) async {
    await db.todoDao.insertOutcome(
      id: id,
      title: 'Outcome $id',
      userId: _userId,
      now: _t0,
    );
    await db.actionDao.setCurrentAction(
      id,
      'the next move for $id',
      now: _t0,
    );
    if (done) {
      await db.customUpdate(
        'UPDATE todos SET done_at = ? WHERE id = ?',
        variables: [Variable(_t0.toIso8601String()), Variable(id)],
        updates: {db.todos},
      );
    }
  }

  /// Opens a session whose Plan holds [planIds].
  Future<String> openSession(List<String> planIds) =>
      db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: planIds,
        now: _t0,
      );

  Future<List<TimeLog>> logs() => db.select(db.timeLogs).get();

  Future<List<FocusSessionDisposition>> dispositions() =>
      db.select(db.focusSessionDispositions).get();

  /// The session, as it stands.
  Future<FocusSession> session(String sessionId) =>
      (db.select(db.focusSessions)..where((s) => s.id.equals(sessionId)))
          .getSingle();

  group('a close that requires a completed surface', () {
    test('refuses while the Review surface holds an unfinished Outcome, and '
        'nothing is committed', () async {
      await seedOutcome('A');
      final sessionId = await openSession(['A']);
      final opsBefore = capture.recorded.length;

      await expectLater(
        db.focusSessionDao.reviewAndCloseSession(
          sessionId: sessionId,
          dispositions: const {},
          requireCompletedSurface: true,
          now: _close,
        ),
        throwsA(isA<UnfinishedSurfaceRefused>()
            .having((refusal) => refusal.outcomeIds, 'outcomeIds', {'A'})),
      );

      expect(await logs(), isEmpty);
      expect(await dispositions(), isEmpty);
      expect((await session(sessionId)).endedAt, isNull,
          reason: 'the close rolled back: the session is still open');
      expect(capture.recorded.length, opsBefore,
          reason: 'the captured operations match their pre-call baseline');
    });

    test('an Outcome that joins the surface after the check is caught too',
        () async {
      // The caller's check: the surface holds nothing unfinished.
      await seedOutcome('A', done: true);
      final sessionId = await openSession(['A']);
      final surface = await db.focusSessionDao.getReviewSurface(sessionId);
      expect(surface.every((outcome) => outcome.doneAt != null), isTrue);

      // A stint arrives through sync: the Outcome it engaged is not done, and
      // it is on the Review surface from now on.
      await seedOutcome('X');
      await db.capturing(() async {
        await db.timeLogDao.applyManualTimeLog(
          outcomeId: 'X',
          minutes: 10,
          ts: _t0.add(const Duration(minutes: 30)),
          focusSessionId: sessionId,
        );
      });
      final opsBefore = capture.recorded.length;

      await expectLater(
        db.focusSessionDao.reviewAndCloseSession(
          sessionId: sessionId,
          dispositions: const {},
          requireCompletedSurface: true,
          now: _close,
        ),
        throwsA(isA<UnfinishedSurfaceRefused>()
            .having((refusal) => refusal.outcomeIds, 'outcomeIds', {'X'})),
      );

      expect(await dispositions(), isEmpty);
      expect((await session(sessionId)).endedAt, isNull,
          reason: 'the close rolled back: the session is still open');
      expect(capture.recorded.length, opsBefore,
          reason: 'the captured operations match their pre-call baseline');
    });

    test('closes when every Outcome on the surface is completed', () async {
      await seedOutcome('A', done: true);
      final sessionId = await openSession(['A']);

      await db.focusSessionDao.reviewAndCloseSession(
        sessionId: sessionId,
        dispositions: const {'A': 'leave'},
        requireCompletedSurface: true,
        now: _close,
      );

      expect((await session(sessionId)).endedAt, _close.toIso8601String());
    });
  });
}
