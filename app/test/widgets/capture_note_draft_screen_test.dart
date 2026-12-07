/// Widget tests for [CaptureNoteDraftScreen] — the editable draft a Capture's
/// text joins an existing Outcome's notes through (#1191).
///
/// Real Drift database and the real write path; the only stand-in is a service
/// subclass that fails or holds a save open, so the failure and in-flight
/// states are observable.
library;

import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/services/clarification_service.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';
import 'package:jeeves/widgets/capture_note_draft_screen.dart';

import '../test_helpers.dart';

const _userId = 'local';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

/// A fixed instant, so an Outcome seeded with it can never share a timestamp
/// with the link that later claims it.
final _seededAt = DateTime.utc(2026, 1, 1, 9);

/// The real service whose note write fails, so the page's failure state is
/// observable. Every other write on it is still the production one.
class _FailingNoteService extends DaoClarificationService {
  _FailingNoteService(super.db);

  var failNext = true;

  @override
  Future<void> addCaptureAsNote(
    String captureId,
    String outcomeId, {
    required String outcomeNotes,
    required bool completesClarification,
    required String userId,
    DateTime? now,
    String? expectedOutcomeNotes,
    bool checkOutcomeNotes = false,
  }) async {
    if (failNext) {
      failNext = false;
      throw StateError('write failed');
    }
    return super.addCaptureAsNote(
      captureId,
      outcomeId,
      outcomeNotes: outcomeNotes,
      completesClarification: completesClarification,
      userId: userId,
      now: now,
      expectedOutcomeNotes: expectedOutcomeNotes,
      checkOutcomeNotes: checkOutcomeNotes,
    );
  }
}

/// The real service with the note write parked on a gate, so a test can look
/// at the page while a save is in flight.
class _GatedNoteService extends DaoClarificationService {
  _GatedNoteService(super.db);

  final gate = Completer<void>();

  @override
  Future<void> addCaptureAsNote(
    String captureId,
    String outcomeId, {
    required String outcomeNotes,
    required bool completesClarification,
    required String userId,
    DateTime? now,
    String? expectedOutcomeNotes,
    bool checkOutcomeNotes = false,
  }) async {
    await gate.future;
    return super.addCaptureAsNote(
      captureId,
      outcomeId,
      outcomeNotes: outcomeNotes,
      completesClarification: completesClarification,
      userId: userId,
      now: now,
      expectedOutcomeNotes: expectedOutcomeNotes,
      checkOutcomeNotes: checkOutcomeNotes,
    );
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late bool? saved;

  setUp(() async {
    db = _openInMemory();
    saved = null;
    final now = DateTime.utc(2026, 1, 1, 8);
    await db.captureDao.insertCapture(CapturesCompanion(
      id: const Value('c1'),
      title: const Value('Try the cork underlay'),
      notes: const Value('6 mm sheet'),
      captureSource: const Value('manual'),
      userId: const Value(_userId),
      createdAt: Value(now),
      updatedAt: Value(now),
    ));
  });

  tearDown(() => db.close());

  Future<void> seedOutcome({String? notes}) => db.todoDao.insertOutcome(
        id: 'o1',
        title: 'Floor the hallway',
        userId: _userId,
        notes: notes,
        now: _seededAt,
      );

  Future<void> settle(WidgetTester tester, {int rounds = 8}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// Mounts a host that opens the draft page and records what it answered.
  Future<void> openDraft(
    WidgetTester tester, {
    bool completesClarification = true,
    ClarificationService? service,
    String captureTitle = 'Try the cork underlay',
    String? captureNotes = '6 mm sheet',
  }) async {
    tester.view.physicalSize = const Size(1200, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        if (service != null)
          clarificationServiceProvider.overrideWithValue(service),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                key: const Key('open_draft'),
                onPressed: () async {
                  saved = await openCaptureNoteDraft(
                    context,
                    captureId: 'c1',
                    outcomeId: 'o1',
                    captureTitle: captureTitle,
                    captureNotes: captureNotes,
                    completesClarification: completesClarification,
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const Key('open_draft')));
    await settle(tester);
  }

  String draftText(WidgetTester tester) =>
      tester.widget<TextField>(find.byKey(const Key('capture_note_draft')))
          .controller!
          .text;

  testWidgets('opens with the Outcome\'s notes, then the Capture\'s text',
      (tester) async {
    await seedOutcome(notes: 'Measured: 12 m2');

    await openDraft(tester);

    expect(find.text('Floor the hallway'), findsOneWidget);
    expect(draftText(tester), 'Measured: 12 m2\n\nTry the cork underlay\n6 mm sheet');
  });

  testWidgets('opens with only the Capture\'s text when notes are empty',
      (tester) async {
    await seedOutcome();

    await openDraft(tester);

    expect(draftText(tester), 'Try the cork underlay\n6 mm sheet');
  });

  testWidgets('saves the reworded draft exactly, links and stamps',
      (tester) async {
    await seedOutcome(notes: 'Measured: 12 m2');

    await openDraft(tester);
    await tester.enterText(
      find.byKey(const Key('capture_note_draft')),
      'Measured: 12 m2\n\nCork underlay, 6 mm',
    );
    await tester.tap(find.text('Save'));
    await settle(tester);

    expect(saved, isTrue);
    final outcome = await db.todoDao.getTodo('o1');
    expect(outcome!.notes, 'Measured: 12 m2\n\nCork underlay, 6 mm');
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);
    expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
    // The Capture keeps its own text (ADR-0023).
    final capture = await db.captureDao.getCapture('c1');
    expect(capture!.title, 'Try the cork underlay');
    expect(capture.notes, '6 mm sheet');
  });

  testWidgets('backing out after an edit writes nothing', (tester) async {
    await seedOutcome(notes: 'Measured: 12 m2');

    await openDraft(tester);
    await tester.enterText(
      find.byKey(const Key('capture_note_draft')),
      'Reworded but never saved',
    );
    await tester.tap(find.byKey(appTitleBarLeadingKey));
    await settle(tester);

    expect(saved, isFalse);
    final outcome = await db.todoDao.getTodo('o1');
    expect(outcome!.notes, 'Measured: 12 m2');
    expect(outcome.lastClarifiedAt, _seededAt);
    expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
  });

  testWidgets('a failed save keeps the text and offers the save again',
      (tester) async {
    await seedOutcome(notes: 'Measured: 12 m2');
    final service = _FailingNoteService(db);

    await openDraft(tester, service: service);
    await tester.enterText(
      find.byKey(const Key('capture_note_draft')),
      'Measured: 12 m2\n\nCork underlay, 6 mm',
    );
    await tester.tap(find.text('Save'));
    await settle(tester);

    expect(find.text("Couldn't save. Nothing was changed."), findsOneWidget);
    expect(draftText(tester), 'Measured: 12 m2\n\nCork underlay, 6 mm');
    expect((await db.todoDao.getTodo('o1'))!.notes, 'Measured: 12 m2');
    expect(saved, isNull, reason: 'the page is still open');

    await tester.tap(find.text('Save'));
    await settle(tester);

    expect(saved, isTrue);
    expect((await db.todoDao.getTodo('o1'))!.notes,
        'Measured: 12 m2\n\nCork underlay, 6 mm');
  });

  testWidgets('the escapes shut while a save is in flight', (tester) async {
    await seedOutcome(notes: 'Measured: 12 m2');
    final service = _GatedNoteService(db);

    await openDraft(tester, service: service);
    await tester.tap(find.text('Save'));
    await tester.pump();

    // The title bar's back arrow is disabled, so tapping it does nothing.
    final leading = tester.widget<IconButton>(
      find.byKey(appTitleBarLeadingKey),
    );
    expect(leading.onPressed, isNull);
    await tester.tap(find.byKey(appTitleBarLeadingKey), warnIfMissed: false);
    await tester.pump();
    expect(find.byKey(const Key('capture_note_draft')), findsOneWidget);

    // Platform back is refused too.
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byKey(const Key('capture_note_draft')), findsOneWidget);

    service.gate.complete();
    await settle(tester);
    expect(saved, isTrue);
  });

  testWidgets('Link only is absent when the save completes the Capture',
      (tester) async {
    await seedOutcome();

    await openDraft(tester, completesClarification: true);

    expect(find.text('Link only'), findsNothing);
  });

  testWidgets('Link only links and leaves the notes alone', (tester) async {
    await seedOutcome(notes: 'Measured: 12 m2');

    await openDraft(tester, completesClarification: false);
    expect(find.text('Link only'), findsOneWidget);

    await tester.tap(find.text('Link only'));
    await settle(tester);

    expect(saved, isTrue);
    final outcome = await db.todoDao.getTodo('o1');
    expect(outcome!.notes, 'Measured: 12 m2');
    expect(outcome.lastClarifiedAt, _seededAt);
    expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
  });

  testWidgets('an Outcome that is gone offers no way to save', (tester) async {
    await openDraft(tester);

    expect(find.text('This Outcome is no longer here'), findsOneWidget);
    expect(find.text('Save'), findsNothing);
  });

  testWidgets('a Capture that is gone leaves the page with no way to save',
      (tester) async {
    await seedOutcome(notes: 'Measured: 12 m2');

    await openDraft(tester);
    // The Capture is removed on another Device while the draft is open.
    await db.customStatement('DELETE FROM captures WHERE id = ?', ['c1']);
    await tester.tap(find.text('Save'));
    await settle(tester);

    // The state is terminal: no retry is offered, because every retry would
    // fail the same way.
    expect(find.text('This item is no longer here'), findsOneWidget);
    expect(find.text('Save'), findsNothing);
    expect(find.text('Save anyway'), findsNothing);
    // Nothing was written.
    expect((await db.todoDao.getTodo('o1'))!.notes, 'Measured: 12 m2');
    expect(saved, isNull, reason: 'the page is still open');
  });

  testWidgets('notes changed elsewhere are not overwritten', (tester) async {
    await seedOutcome(notes: 'Measured: 12 m2');

    await openDraft(tester);
    // Another Device changes the Outcome's notes while the draft is open.
    await db.todoDao.updateFields('o1', notes: 'Measured: 14 m2');
    await tester.tap(find.text('Save'));
    await settle(tester);

    expect(
      find.text('These notes changed on another device. Your text was not saved.'),
      findsOneWidget,
    );
    expect(find.text('Save'), findsNothing);
    expect(find.text('Save anyway'), findsOneWidget);
    // The other Device's text is intact, and nothing was linked or stamped.
    expect((await db.todoDao.getTodo('o1'))!.notes, 'Measured: 14 m2');
    expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);
    expect(saved, isNull, reason: 'the page is still open');
    // The draft keeps the user's text.
    expect(draftText(tester), 'Measured: 12 m2\n\nTry the cork underlay\n6 mm sheet');
  });

  testWidgets('Save anyway overwrites the other change on purpose',
      (tester) async {
    await seedOutcome(notes: 'Measured: 12 m2');

    await openDraft(tester);
    await db.todoDao.updateFields('o1', notes: 'Measured: 14 m2');
    await tester.tap(find.text('Save'));
    await settle(tester);
    await tester.tap(find.text('Save anyway'));
    await settle(tester);

    expect(saved, isTrue);
    expect((await db.todoDao.getTodo('o1'))!.notes,
        'Measured: 12 m2\n\nTry the cork underlay\n6 mm sheet');
  });
}
