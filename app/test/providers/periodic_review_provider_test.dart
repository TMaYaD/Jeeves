import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clarify_retention_provider.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/periodic_review_settings_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/widgets/clarify_retention.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/periodic_review_test_helpers.dart';
import '../test_helpers.dart';

/// An Inbox item is a Capture with `clarified_at IS NULL` (ADR-0006).
Future<void> _insertInbox(GtdDatabase db, String id) async {
  final now = DateTime.now();
  await db.captureDao.insertCapture(CapturesCompanion(
    id: Value(id),
    title: Value('Item $id'),
    userId: const Value('local'),
    createdAt: Value(now),
    updatedAt: Value(now),
  ));
}

Future<void> _insertMaybe(GtdDatabase db, String id) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Maybe $id'),
        userId: const Value('local'),
        intent: const Value('maybe'),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
}

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('PeriodicReviewNotifier', () {
    late GtdDatabase db;
    late ProviderContainer container;

    setUp(() {
      db = GtdDatabase(NativeDatabase.memory());
      container = createPeriodicReviewTestContainer(db);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test('loadInboxSnapshot populates inboxNav with todo ids', () async {
      await _insertInbox(db, 'a');
      await _insertInbox(db, 'b');

      await container
          .read(periodicReviewProvider.notifier)
          .loadInboxSnapshot();

      final nav = container.read(periodicReviewProvider).inboxNav;
      expect(nav.isLoaded, isTrue);
      expect(nav.length, equals(2));
    });

    test('loadInboxSnapshot leaves inboxNav empty when there is no inbox',
        () async {
      await container
          .read(periodicReviewProvider.notifier)
          .loadInboxSnapshot();

      final nav = container.read(periodicReviewProvider).inboxNav;
      expect(nav.isLoaded, isTrue);
      expect(nav.isEmpty, isTrue);
    });

    test('loadSomedaySnapshot populates somedayNav from somedayMaybeProvider',
        () async {
      await _insertMaybe(db, 's1');
      await _insertMaybe(db, 's2');

      await container
          .read(periodicReviewProvider.notifier)
          .loadSomedaySnapshot();

      final nav = container.read(periodicReviewProvider).somedayNav;
      expect(nav.isLoaded, isTrue);
      expect(nav.length, equals(2));
    });

    test('completeReview persists timestamp and resets in-session state',
        () async {
      await _insertInbox(db, 'a');
      await container.read(syncedPreferencesProvider.future);
      final notifier = container.read(periodicReviewProvider.notifier);

      // Walk the wizard far enough to populate state, then complete.
      await notifier.loadInboxSnapshot();
      notifier.advanceInbox();
      await notifier.goToStep(PeriodicReviewNotifier.kStepSummary);

      await notifier.completeReview();
      // Allow the syncedPreferences listener (which re-derives settings) to run.
      await Future<void>.delayed(Duration.zero);

      final last =
          container.read(periodicReviewLastCompletedProvider);
      expect(last, isNotNull);

      // State must be back to its initial form so the next ceremony does not
      // resume the previous one.
      final state = container.read(periodicReviewProvider);
      expect(state.currentStep, equals(0));
      expect(state.inboxNav.isLoaded, isFalse);
    });

    test('completeReview discards retained clarify drafts', () async {
      // A retained draft is in-session working memory, exactly like the
      // snapshots and cursors above. One that outlived the review would seed a
      // card in the next one, with typing the user has forgotten writing.
      await container.read(syncedPreferencesProvider.future);
      final retention = container.read(clarifyRetentionProvider);
      retention.stash(
        'a',
        const RetainedClarifyDraft(
          title: 'typed title',
          notes: '',
          baselineTitle: 'Item a',
          baselineNotes: '',
        ),
      );
      expect(retention.read('a'), isNotNull,
          reason: 'the stash must land, or the clear below proves nothing');

      await container.read(periodicReviewProvider.notifier).completeReview();

      expect(retention.read('a'), isNull);
    });

    test('per-step nav advance/previous mutate the matching nav only', () async {
      await _insertMaybe(db, 'm1');
      await _insertMaybe(db, 'm2');

      final notifier = container.read(periodicReviewProvider.notifier);
      await notifier.loadSomedaySnapshot();
      notifier.advanceSomeday();
      expect(container.read(periodicReviewProvider).somedayNav.index, 1);
      notifier.previousSomeday();
      expect(container.read(periodicReviewProvider).somedayNav.index, 0);
    });

    test('skipInbox sets the rest of the snapshot aside without a routing',
        () async {
      await _insertInbox(db, 'a');
      await _insertInbox(db, 'b');
      await _insertInbox(db, 'c');

      final notifier = container.read(periodicReviewProvider.notifier);
      await notifier.loadInboxSnapshot();
      notifier.advanceInbox();
      expect(container.read(periodicReviewProvider).inboxNav.index, 1);

      notifier.skipInbox();

      final state = container.read(periodicReviewProvider);
      expect(state.inboxNav.index, 3,
          reason: 'Skip jumps the cursor to the end of the snapshot');
      expect(state.inboxNav.isComplete, isTrue);
      expect(state.inboxNav.skippedFromIndex, 1,
          reason: 'Back returns to the Capture the user skipped from');
      expect(state.inboxRoutings, isEmpty,
          reason: 'a set-aside Capture is not a routed one');
    });

    test('advanceInbox still advances one Capture at a time', () async {
      await _insertInbox(db, 'a');
      await _insertInbox(db, 'b');
      await _insertInbox(db, 'c');

      final notifier = container.read(periodicReviewProvider.notifier);
      await notifier.loadInboxSnapshot();

      notifier.advanceInbox();

      expect(container.read(periodicReviewProvider).inboxNav.index, 1);
      expect(container.read(periodicReviewProvider).inboxNav.isComplete, isFalse);
    });
  });
}
