/// The Weekly Review journey where Skip on Process Inbox sets the rest of the
/// Captures aside (#1165), over a real in-memory store.
///
/// Skip used to hand the user the next Capture. It now ends the walk: the
/// step jumps to its last page, which reports how many Captures were
/// clarified and how many were set aside. The Captures that were set aside
/// stay in the Inbox and come back at the next sitting.
///
/// Provider plus real DB, no widgets: a live Drift `watch()` hangs under
/// widget-test fake time (docs/TESTING.md).
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/services/clarification_service.dart';

import '../helpers/periodic_review_test_helpers.dart';
import '../test_helpers.dart';

const _userId = 'local';
final _start = DateTime.utc(2030, 1, 10, 9);

/// An Inbox item is a Capture with `clarified_at IS NULL` (ADR-0006).
Future<void> _insertCapture(GtdDatabase db, String id) async {
  final now = DateTime.now();
  await db.captureDao.insertCapture(CapturesCompanion(
    id: Value(id),
    title: Value('Inbox item $id'),
    userId: const Value(_userId),
    createdAt: Value(now),
    updatedAt: Value(now),
  ));
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    container = createPeriodicReviewTestContainer(db);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  PeriodicReviewNotifier review() =>
      container.read(periodicReviewProvider.notifier);
  PeriodicReviewState state() => container.read(periodicReviewProvider);

  /// Enters Process Inbox with every snapshot already loaded.
  Future<void> toProcessInbox() async {
    await review().loadAllSnapshots();
    await review().goToStep(PeriodicReviewNotifier.kStepInbox);
  }

  /// An Outcome that FocusSessions keep passing over, so the session shows
  /// the Decide Bypassed Outcomes step after Process Inbox.
  Future<void> seedBypassedOutcome(GtdDatabase db, String id) async {
    await db.todoDao.insertOutcome(
      id: id,
      title: 'Outcome $id',
      userId: _userId,
      now: _start,
    );
    await seedCurrentAction(db,
        outcomeId: id, text: 'work on $id', userId: _userId);
    for (var i = 0; i < 3; i++) {
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: [],
        skippedTaskIds: {id},
        now: _start.add(Duration(hours: 2 * i + 1)),
      );
      await db.focusSessionDao.closeSession(
          sessionId: sessionId, now: _start.add(Duration(hours: 2 * i + 2)));
    }
  }

  test('Skip on the first Capture sets the rest of the inbox aside', () async {
    await _insertCapture(db, 'c1');
    await _insertCapture(db, 'c2');
    await _insertCapture(db, 'c3');

    await toProcessInbox();
    expect(state().inboxNav.length, 3);

    review().skipInbox();

    expect(state().inboxNav.isComplete, isTrue,
        reason: 'Skip ends the walk wherever the cursor was');
    expect(state().inboxRoutings, isEmpty,
        reason: 'a set-aside Capture is not a routed one');

    // The tally the step's last page shows: nothing clarified, three set aside.
    final tally =
        await db.captureDao.watchClarifyTally(state().inboxNav.items!).first;
    expect(tally.clarifiedCount, 0);
    expect(tally.skippedCount, 3);

    // And all three are still in the Inbox — they come back at the next sitting.
    final inbox = await db.captureDao.watchInbox().first;
    expect(inbox.map((c) => c.id).toSet(), {'c1', 'c2', 'c3'});
  });

  test('skipping partway through leaves the clarified Capture behind', () async {
    await _insertCapture(db, 'c1');
    await _insertCapture(db, 'c2');
    await _insertCapture(db, 'c3');

    await toProcessInbox();

    // Clarify the first Capture the way the step's card does: the discard
    // lands in the database, then the session records the routing and
    // advances one Capture.
    await container
        .read(clarificationServiceProvider)
        .discardCapture(state().inboxNav.current!);
    review().recordInboxRouting(state().inboxNav.index, RoutingKind.trash);
    review().advanceInbox();
    expect(state().inboxNav.index, 1);

    // Skip on the second Capture.
    review().skipInbox();

    expect(state().inboxNav.isComplete, isTrue);
    final tally =
        await db.captureDao.watchClarifyTally(state().inboxNav.items!).first;
    expect(tally.clarifiedCount, 1);
    expect(tally.skippedCount, 2);

    // The two that were set aside are the ones still in the Inbox.
    final inbox = await db.captureDao.watchInbox().first;
    expect(inbox.map((c) => c.id).toSet(), {'c2', 'c3'});
  });

  test('Next step from the last page crosses into Review Waiting For', () async {
    await _insertCapture(db, 'c1');
    await _insertCapture(db, 'c2');

    await toProcessInbox();
    review().skipInbox();
    expect(state().inboxNav.isComplete, isTrue);

    await review().advanceStep();

    expect(state().currentStep, PeriodicReviewNotifier.kStepWaitingFor,
        reason: 'a session with no Bypassed Outcome steps over that step');
  });

  test('Next step from the last page crosses into Decide Bypassed Outcomes '
      'when the session holds one', () async {
    await _insertCapture(db, 'c1');
    await seedBypassedOutcome(db, 'bypassed');

    await toProcessInbox();
    review().skipInbox();

    await review().advanceStep();

    expect(state().currentStep, PeriodicReviewNotifier.kStepBypassed);
  });

  test('Back from the last page returns to the Capture the user skipped from',
      () async {
    await _insertCapture(db, 'c1');
    await _insertCapture(db, 'c2');
    await _insertCapture(db, 'c3');

    await toProcessInbox();

    // Move to the second Capture, then skip from there.
    review().advanceInbox();
    review().skipInbox();
    expect(state().inboxNav.isComplete, isTrue);

    review().previousInbox();

    expect(state().inboxNav.index, 1,
        reason: 'Back returns to the Capture the user skipped from, not to '
            'the last one in the snapshot');
    expect(state().inboxNav.current, isNotNull);

    // A second Back steps back one Capture at a time, as any other.
    review().previousInbox();
    expect(state().inboxNav.index, 0);
  });
}
