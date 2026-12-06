/// The Weekly Review journey where a Capture is pending exactly while it is
/// unclarified (#1167), over a real in-memory store.
///
/// The review keeps no separate record of a Capture: whether it comes back in
/// Process Inbox depends only on `captures.clarified_at`. Walking past a
/// Capture in a partial session writes nothing, so it is there at the next
/// sitting; clarifying it anywhere — Daily Planning, the Inbox, Inbox too
/// full — stamps `clarified_at`, so it is gone.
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
import 'package:jeeves/providers/periodic_review_settings_provider.dart';
import 'package:jeeves/services/clarification_service.dart';

import '../helpers/periodic_review_test_helpers.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// Outcomes that were last clarified before the review period opened, so the
/// period counts them as uncovered and a 15-minute budget is a partial session.
final _outcomeTime = DateTime.utc(2020, 1, 1, 9);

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

/// Forty Outcomes at 30 seconds each make twenty minutes on their own, so a
/// 15-minute budget never holds the whole review.
Future<void> _seedOutcomes(GtdDatabase db, {int count = 40}) async {
  for (var index = 0; index < count; index++) {
    await db.todoDao.insertOutcome(
      id: 'o$index',
      title: 'Outcome $index',
      userId: _userId,
      now: _outcomeTime,
    );
  }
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

  /// A partial sitting: the budget is shorter than the whole review, so the
  /// period opens and the session is not the final one.
  Future<void> startPartialSession() async {
    await review().loadAllSnapshots();
    await review().startSession(budgetMinutes: 15);
    expect(state().isFinalSession, isFalse,
        reason: 'a 15-minute budget does not hold the whole review');
  }

  test('a Capture walked past in one partial session is in Process Inbox '
      'next session', () async {
    await _seedOutcomes(db);
    await _insertCapture(db, 'c1');
    await _insertCapture(db, 'c2');

    await startPartialSession();
    await review().goToStep(PeriodicReviewNotifier.kStepInbox);

    // Walk past c1 without a verdict — what Keep and the n-m Continue do on a
    // Capture — then set the rest aside and end the sitting.
    review().advanceInbox();
    review().skipInbox();
    expect(state().inboxNav.isComplete, isTrue);
    await review().completeSession();

    expect(container.read(periodicReviewOpenSinceProvider), isNotNull,
        reason: 'the first partial session opens the review period');

    await startPartialSession();
    await review().goToStep(PeriodicReviewNotifier.kStepInbox);

    expect(state().inboxNav.items, unorderedEquals(<String>['c1', 'c2']),
        reason: 'an unclarified Capture comes back once in every session');
  });

  test('a Capture clarified on another surface is gone next session', () async {
    await _seedOutcomes(db);
    for (final id in ['c1', 'c2', 'c3', 'c4']) {
      await _insertCapture(db, id);
    }

    await startPartialSession();
    await review().goToStep(PeriodicReviewNotifier.kStepInbox);
    review().skipInbox();
    await review().completeSession();

    // Clarify three of them the way the other surfaces do, through the one
    // service they share: the 1-1 clarify, the zero-Outcome discard and the
    // n-m "done with this Capture" verdict.
    final clarification = container.read(clarificationServiceProvider);
    await clarification.clarifyCaptureToOutcome(
      'c1',
      to: RoutingKind.nextAction,
      userId: _userId,
      title: 'Outcome from c1',
    );
    await clarification.discardCapture('c2');
    await clarification.completeCaptureClarification('c3');

    await startPartialSession();
    await review().goToStep(PeriodicReviewNotifier.kStepInbox);

    expect(state().inboxNav.items, ['c4'],
        reason: 'a Capture clarified anywhere has left the Inbox');
    expect(await review().remainingItemCount(), 41,
        reason: 'the forty uncovered Outcomes plus the one pending Capture');
  });

  test('a Capture captured mid-period counts and appears', () async {
    await _seedOutcomes(db);
    await _insertCapture(db, 'c1');

    await startPartialSession();
    await review().goToStep(PeriodicReviewNotifier.kStepInbox);
    review().skipInbox();
    await review().completeSession();

    await _insertCapture(db, 'c5');

    await startPartialSession();
    await review().goToStep(PeriodicReviewNotifier.kStepInbox);

    expect(state().inboxNav.items, unorderedEquals(<String>['c1', 'c5']));
    expect(await review().remainingItemCount(), 42,
        reason: 'the forty uncovered Outcomes plus both pending Captures');
  });
}
