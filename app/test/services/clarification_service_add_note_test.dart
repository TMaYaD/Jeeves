/// Behaviour tests for [ClarificationService.addCaptureAsNote] — the write
/// that puts a Capture's text into the notes of an Outcome that already
/// exists, and the data-loss fix that goes with it (#1191).
///
/// Real Drift database, no fakes: what is asserted is what production writes.
///
/// The data-loss half matters as much as the write itself. Re-routing or
/// discarding a Capture retracts every Outcome it claims, and used to delete
/// any of them no other Capture claimed — which is right for an Outcome the
/// Capture carved and catastrophic for one that existed first. Adding a note to
/// an existing Outcome makes the second case easy to reach, so the retraction
/// now deletes only what the Capture created.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/services/clarification_service.dart';

import '../test_helpers.dart';

const _userId = 'test-user';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

/// An instant well before any write under test, so an Outcome seeded with it
/// can never accidentally share a timestamp with the link that claims it.
final _seededAt = DateTime.utc(2026, 1, 1, 9);

Future<void> _insertCapture(
  GtdDatabase db, {
  required String id,
  String title = 'Raw fragment',
  String? notes,
}) async {
  final now = DateTime.utc(2026, 1, 1, 8);
  await db.captureDao.insertCapture(CapturesCompanion(
    id: Value(id),
    title: Value(title),
    notes: notes != null ? Value(notes) : const Value.absent(),
    captureSource: const Value('manual'),
    userId: const Value(_userId),
    createdAt: Value(now),
    updatedAt: Value(now),
  ));
}

/// An Outcome that existed *before* this Capture ever touched it.
Future<void> _insertExistingOutcome(
  GtdDatabase db, {
  required String id,
  String title = 'Floor the hallway',
  String? notes,
}) =>
    db.todoDao.insertOutcome(
      id: id,
      title: title,
      userId: _userId,
      notes: notes,
      now: _seededAt,
    );

Future<Todo?> _todo(GtdDatabase db, String id) => db.todoDao.getTodo(id);

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ClarificationService service;

  setUp(() {
    db = _openInMemory();
    service = DaoClarificationService(db);
  });

  tearDown(() => db.close());

  group('addCaptureAsNote, completing the clarification (1-1)', () {
    test('writes the saved notes, links and stamps, creating no Outcome',
        () async {
      await _insertCapture(db, id: 'c1', title: 'Try the cork underlay');
      await _insertExistingOutcome(
        db,
        id: 'o1',
        notes: 'Measured: 12 m2',
      );
      final ts = DateTime.utc(2026, 6, 1, 10);

      await service.addCaptureAsNote(
        'c1',
        'o1',
        outcomeNotes: 'Measured: 12 m2\n\nTry the cork underlay',
        completesClarification: true,
        userId: _userId,
        now: ts,
      );

      final outcome = await _todo(db, 'o1');
      expect(outcome!.notes, 'Measured: 12 m2\n\nTry the cork underlay');
      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, ts);
      // No second Outcome: the Capture joined work that already existed.
      expect(await db.select(db.todos).get(), hasLength(1));
    });

    test('leaves the Capture\'s own title and notes untouched', () async {
      await _insertCapture(
        db,
        id: 'c1',
        title: 'Try the cork underlay',
        notes: '6 mm sheet',
      );
      await _insertExistingOutcome(db, id: 'o1');
      final before = await db.captureDao.getCapture('c1');

      await service.addCaptureAsNote(
        'c1',
        'o1',
        outcomeNotes: 'Reworded by the user',
        completesClarification: true,
        userId: _userId,
      );

      final after = await db.captureDao.getCapture('c1');
      expect(after!.title, before!.title);
      expect(after.notes, before.notes);
    });

    test('stamps the Outcome\'s last_clarified_at', () async {
      await _insertCapture(db, id: 'c1');
      await _insertExistingOutcome(db, id: 'o1');
      final ts = DateTime.utc(2026, 6, 1, 10);

      await service.addCaptureAsNote(
        'c1',
        'o1',
        outcomeNotes: 'Measured: 12 m2',
        completesClarification: true,
        userId: _userId,
        now: ts,
      );

      expect((await _todo(db, 'o1'))!.lastClarifiedAt, ts);
    });

    test('stamps last_clarified_at even when the text is unchanged', () async {
      await _insertCapture(db, id: 'c1');
      await _insertExistingOutcome(db, id: 'o1', notes: 'Unchanged');
      final ts = DateTime.utc(2026, 6, 1, 10);

      await service.addCaptureAsNote(
        'c1',
        'o1',
        outcomeNotes: 'Unchanged',
        completesClarification: true,
        userId: _userId,
        now: ts,
      );

      expect((await _todo(db, 'o1'))!.lastClarifiedAt, ts);
    });

    test('trims the saved text', () async {
      await _insertCapture(db, id: 'c1');
      await _insertExistingOutcome(db, id: 'o1');

      await service.addCaptureAsNote(
        'c1',
        'o1',
        outcomeNotes: '  Measured: 12 m2\n',
        completesClarification: true,
        userId: _userId,
      );

      expect((await _todo(db, 'o1'))!.notes, 'Measured: 12 m2');
    });

    test('stores null when the saved text is empty', () async {
      await _insertCapture(db, id: 'c1');
      await _insertExistingOutcome(db, id: 'o1', notes: 'Measured: 12 m2');

      await service.addCaptureAsNote(
        'c1',
        'o1',
        outcomeNotes: '   ',
        completesClarification: true,
        userId: _userId,
      );

      expect((await _todo(db, 'o1'))!.notes, isNull);
    });

    test('leaves Intent, Actions and person tags untouched', () async {
      await _insertCapture(db, id: 'c1');
      await _insertExistingOutcome(db, id: 'o1');
      await db.todoDao.applyRouting(
        'o1',
        to: RoutingKind.nextAction,
        actionText: 'Order the boards',
      );
      await db.actionDao.addPlannedAction('o1', 'Fit the boards');
      final personTag = await db.tagDao.createPersonTag('Dana', _userId);
      await db.todoDao
          .setPersonTagsAndStamp('o1', {personTag}, _userId);
      final currentBefore = await db.actionDao.getCurrentAction('o1');
      final plannedBefore = await db.actionDao.getPlannedActions('o1');

      await service.addCaptureAsNote(
        'c1',
        'o1',
        outcomeNotes: 'Try the cork underlay',
        completesClarification: true,
        userId: _userId,
      );

      final outcome = await _todo(db, 'o1');
      expect(outcome!.intent, 'next');
      expect((await db.actionDao.getCurrentAction('o1'))!.actionText,
          currentBefore!.actionText);
      expect(
        [for (final a in await db.actionDao.getPlannedActions('o1')) a.id],
        [for (final a in plannedBefore) a.id],
      );
      expect(await db.todoDao.getPersonTagIdsForTodo('o1'), {personTag});
    });

    test('refuses a Capture that has vanished, writing nothing', () async {
      await _insertExistingOutcome(db, id: 'o1', notes: 'Measured: 12 m2');

      await expectLater(
        service.addCaptureAsNote(
          'gone',
          'o1',
          outcomeNotes: 'Changed',
          completesClarification: true,
          userId: _userId,
        ),
        throwsA(isA<CaptureNotFoundError>()),
      );

      expect((await _todo(db, 'o1'))!.notes, 'Measured: 12 m2');
      expect(await db.captureDao.outcomeIdsForCapture('gone'), isEmpty);
    });

    test('refuses an Outcome that has vanished, writing nothing', () async {
      await _insertCapture(db, id: 'c1');

      await expectLater(
        service.addCaptureAsNote(
          'c1',
          'gone',
          outcomeNotes: 'Changed',
          completesClarification: true,
          userId: _userId,
        ),
        throwsA(isA<StateError>()),
      );

      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);
    });

    test('names a vanished Outcome, so the screen can call it terminal',
        () async {
      await _insertCapture(db, id: 'c1');

      await expectLater(
        service.addCaptureAsNote(
          'c1',
          'gone',
          outcomeNotes: 'Changed',
          completesClarification: true,
          userId: _userId,
        ),
        throwsA(isA<OutcomeNotFoundError>()),
      );
    });
  });

  group('the notes the draft was opened against', () {
    test('a change made elsewhere stops the write', () async {
      await _insertCapture(db, id: 'c1');
      await _insertExistingOutcome(db, id: 'o1', notes: 'Measured: 12 m2');
      // Another Device changes the notes while the draft is open.
      await db.todoDao.updateFields('o1', notes: 'Measured: 14 m2');

      await expectLater(
        service.addCaptureAsNote(
          'c1',
          'o1',
          outcomeNotes: 'Measured: 12 m2\n\nTry the cork underlay',
          completesClarification: true,
          userId: _userId,
          expectedOutcomeNotes: 'Measured: 12 m2',
          checkOutcomeNotes: true,
        ),
        throwsA(isA<OutcomeNotesConflictError>()),
      );

      // Nothing was written: the other Device's text is intact.
      expect((await _todo(db, 'o1'))!.notes, 'Measured: 14 m2');
      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
    });

    test('an unchanged baseline lets the write through', () async {
      await _insertCapture(db, id: 'c1');
      await _insertExistingOutcome(db, id: 'o1', notes: 'Measured: 12 m2');

      await service.addCaptureAsNote(
        'c1',
        'o1',
        outcomeNotes: 'Measured: 12 m2\n\nTry the cork underlay',
        completesClarification: true,
        userId: _userId,
        expectedOutcomeNotes: 'Measured: 12 m2',
        checkOutcomeNotes: true,
      );

      expect((await _todo(db, 'o1'))!.notes,
          'Measured: 12 m2\n\nTry the cork underlay');
      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
    });

    test('the draft may still be cleared when the baseline is unchanged',
        () async {
      await _insertCapture(db, id: 'c1');
      await _insertExistingOutcome(db, id: 'o1', notes: 'Measured: 12 m2');

      await service.addCaptureAsNote(
        'c1',
        'o1',
        outcomeNotes: '   ',
        completesClarification: true,
        userId: _userId,
        expectedOutcomeNotes: 'Measured: 12 m2',
        checkOutcomeNotes: true,
      );

      expect((await _todo(db, 'o1'))!.notes, isNull);
    });
  });

  group('addCaptureAsNote, without completing (n-m)', () {
    test('writes and links without stamping clarified_at', () async {
      await _insertCapture(db, id: 'c1');
      await _insertExistingOutcome(db, id: 'o1');

      await service.addCaptureAsNote(
        'c1',
        'o1',
        outcomeNotes: 'Try the cork underlay',
        completesClarification: false,
        userId: _userId,
      );

      expect((await _todo(db, 'o1'))!.notes, 'Try the cork underlay');
      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
    });

    test('keeps the Outcomes this Capture already claimed', () async {
      await _insertCapture(db, id: 'c1');
      await _insertExistingOutcome(db, id: 'o1', title: 'First');
      await _insertExistingOutcome(db, id: 'o2', title: 'Second');
      await service.mergeIntoOutcome('c1', 'o1', userId: _userId);

      await service.addCaptureAsNote(
        'c1',
        'o2',
        outcomeNotes: 'Try the cork underlay',
        completesClarification: false,
        userId: _userId,
      );

      expect(
        (await db.captureDao.outcomeIdsForCapture('c1')).toSet(),
        {'o1', 'o2'},
      );
      expect(await _todo(db, 'o1'), isNotNull);
    });
  });

  group('an Outcome the Capture did not create is never deleted', () {
    test('re-routing to Someday keeps it', () async {
      await _insertCapture(db, id: 'c1');
      await _insertExistingOutcome(db, id: 'o1', notes: 'Measured: 12 m2');
      await service.addCaptureAsNote(
        'c1',
        'o1',
        outcomeNotes: 'Measured: 12 m2\n\nTry the cork underlay',
        completesClarification: true,
        userId: _userId,
      );

      await service.clarifyCaptureToOutcome(
        'c1',
        to: RoutingKind.maybe,
        userId: _userId,
        title: 'Try the cork underlay',
      );

      final kept = await _todo(db, 'o1');
      expect(kept, isNotNull);
      expect(kept!.notes, 'Measured: 12 m2\n\nTry the cork underlay');
      expect(await db.captureDao.outcomeIdsForCapture('c1'), isNot(contains('o1')));
    });

    test('discarding the Capture keeps it', () async {
      await _insertCapture(db, id: 'c1');
      await _insertExistingOutcome(db, id: 'o1', notes: 'Measured: 12 m2');
      await service.addCaptureAsNote(
        'c1',
        'o1',
        outcomeNotes: 'Measured: 12 m2\n\nTry the cork underlay',
        completesClarification: true,
        userId: _userId,
      );

      await service.discardCapture('c1');

      final kept = await _todo(db, 'o1');
      expect(kept, isNotNull);
      expect(kept!.notes, 'Measured: 12 m2\n\nTry the cork underlay');
      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);
    });

    test('adding the Capture to a second Outcome keeps the first', () async {
      await _insertCapture(db, id: 'c1');
      await _insertExistingOutcome(db, id: 'o1', title: 'Floor the hallway');
      await _insertExistingOutcome(db, id: 'o2', title: 'Tile the kitchen');
      await service.addCaptureAsNote(
        'c1',
        'o1',
        outcomeNotes: 'Measured: 12 m2',
        completesClarification: true,
        userId: _userId,
      );

      await service.addCaptureAsNote(
        'c1',
        'o2',
        outcomeNotes: 'Try the cork underlay',
        completesClarification: true,
        userId: _userId,
      );

      expect(await _todo(db, 'o1'), isNotNull);
      expect((await _todo(db, 'o1'))!.notes, 'Measured: 12 m2');
      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o2']);
    });

    test('an Outcome this Capture carved is still dropped', () async {
      await _insertCapture(db, id: 'c1');
      await _insertExistingOutcome(db, id: 'o1', title: 'Floor the hallway');
      final carved = await service.clarifyCaptureToOutcome(
        'c1',
        to: RoutingKind.nextAction,
        userId: _userId,
        title: 'Try the cork underlay',
      );

      await service.addCaptureAsNote(
        'c1',
        'o1',
        outcomeNotes: 'Try the cork underlay',
        completesClarification: true,
        userId: _userId,
      );

      expect(await _todo(db, carved), isNull);
      expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
    });

    test('linking the same pair again keeps the carve classification',
        () async {
      await _insertCapture(db, id: 'c1');
      final carved = await service.clarifyCaptureToOutcome(
        'c1',
        to: RoutingKind.nextAction,
        userId: _userId,
        title: 'Try the cork underlay',
      );

      // Linking the pair a second time (a merge, or a note added to the
      // Outcome the Capture carved) must not move the link's timestamp: that
      // timestamp is what says the Capture created the Outcome, and a moved
      // one would leave the carved Outcome behind on the next withdrawal.
      await service.mergeIntoOutcome('c1', carved, userId: _userId);
      expect(await db.captureDao.outcomeIdsCreatedFrom('c1'), [carved]);

      await service.discardCapture('c1');

      expect(await _todo(db, carved), isNull);
    });
  });
}
