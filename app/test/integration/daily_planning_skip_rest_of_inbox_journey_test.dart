/// The Daily Planning journey where Skip sets the rest of the inbox aside
/// (#1164), over a real in-memory store.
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
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/services/notification_service.dart';

import '../test_helpers.dart';

const _userId = 'local';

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

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
    ]);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  test('Skip on the first Capture sets the rest of the inbox aside', () async {
    await _insertCapture(db, 'c1');
    await _insertCapture(db, 'c2');
    await _insertCapture(db, 'c3');

    final notifier = container.read(focusSessionPlanningProvider.notifier);
    // Step 0 is the duration-estimate intro; the Clarify Inbox is step 1.
    await notifier.advanceStep();
    await notifier.loadInboxSnapshot();
    expect(container.read(focusSessionPlanningProvider).inboxNav.length, 3);

    notifier.skipInboxItem();

    final state = container.read(focusSessionPlanningProvider);
    expect(state.inboxNav.isComplete, isTrue,
        reason: 'Skip ends the walk wherever the cursor was');
    expect(state.inboxRoutings, isEmpty,
        reason: 'a skipped Capture is not a routed one');

    // The tally the step's last page shows: nothing clarified, three set aside.
    final tally =
        await db.captureDao.watchClarifyTally(state.inboxNav.items!).first;
    expect(tally.clarifiedCount, 0);
    expect(tally.skippedCount, 3);

    // And all three are still in the Inbox — they come back at the next sitting.
    final inbox = await db.captureDao.watchInbox().first;
    expect(inbox.map((c) => c.id).toSet(), {'c1', 'c2', 'c3'});
  });

  test('a routed and a discarded Capture count as clarified; the rest is '
      'skipped', () async {
    await _insertCapture(db, 'c1');
    await _insertCapture(db, 'c2');
    await _insertCapture(db, 'c3');

    final notifier = container.read(focusSessionPlanningProvider.notifier);
    // Step 0 is the duration-estimate intro; the Clarify Inbox is step 1.
    await notifier.advanceStep();
    await notifier.loadInboxSnapshot();

    // Route the first, discard the second.
    await notifier.processInboxItem('c1', title: 'Call the broker');
    await notifier.processInboxItemToTrash('c2');

    // Skip on the third.
    notifier.skipInboxItem();

    final state = container.read(focusSessionPlanningProvider);
    expect(state.inboxNav.isComplete, isTrue);

    final tally =
        await db.captureDao.watchClarifyTally(state.inboxNav.items!).first;
    expect(tally.clarifiedCount, 2);
    expect(tally.skippedCount, 1);

    // The skipped one is the only Capture left in the Inbox.
    final inbox = await db.captureDao.watchInbox().first;
    expect(inbox.map((c) => c.id), ['c3']);
  });

  test('Next step from the last page crosses into Review Tasks', () async {
    await _insertCapture(db, 'c1');
    await _insertCapture(db, 'c2');

    final notifier = container.read(focusSessionPlanningProvider.notifier);
    // Step 0 is the duration-estimate intro; the Clarify Inbox is step 1.
    await notifier.advanceStep();
    await notifier.loadInboxSnapshot();

    notifier.skipInboxItem();
    expect(container.read(focusSessionPlanningProvider).inboxNav.isComplete,
        isTrue);

    await notifier.advanceStep();

    expect(container.read(focusSessionPlanningProvider).currentStep, 2,
        reason: 'step 2 is Review Tasks');
  });

  test('Back from the last page returns to the Capture the user skipped from',
      () async {
    await _insertCapture(db, 'c1');
    await _insertCapture(db, 'c2');
    await _insertCapture(db, 'c3');

    final notifier = container.read(focusSessionPlanningProvider.notifier);
    // Step 0 is the duration-estimate intro; the Clarify Inbox is step 1.
    await notifier.advanceStep();
    await notifier.loadInboxSnapshot();

    // Move to the second Capture, then skip from there.
    notifier.nextInboxItem();
    notifier.skipInboxItem();
    expect(container.read(focusSessionPlanningProvider).inboxNav.isComplete,
        isTrue);

    notifier.previousInboxItem();

    final state = container.read(focusSessionPlanningProvider);
    expect(state.inboxNav.index, 1,
        reason: 'Back returns to the Capture the user skipped from, not to '
            'the last one in the snapshot');
    expect(state.inboxNav.current, isNotNull);
  });
}
