import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/clarify_retention_provider.dart';
import 'package:jeeves/providers/ceremony_item_costs_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/periodic_review_settings_provider.dart';
import 'package:jeeves/providers/sublist_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/time_context_provider.dart' show localDayOf;
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/clarify_retention.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/periodic_review_test_helpers.dart';
import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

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

/// A wait: an Outcome on Next, blocked on a Person, whose current Action
/// carries a from-date of [from].
Future<void> _insertWait(
  GtdDatabase db,
  String id, {
  DateTime? from,
}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Wait $id'),
        intent: const Value('next'),
        userId: const Value('local'),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  await db.into(db.tags).insert(TagsCompanion(
        id: Value('ptag-$id'),
        name: Value('Person $id'),
        type: const Value('person'),
        userId: const Value('local'),
      ));
  await db.into(db.todoTags).insert(TodoTagsCompanion(
        id: Value('tt-$id'),
        todoId: Value(id),
        tagId: Value('ptag-$id'),
        userId: const Value('local'),
      ));
  await seedCurrentAction(
      db, outcomeId: id, text: 'Chase $id', userId: 'local');
  final action = (await db.actionDao.getCurrentAction(id))!;
  await db.actionDao.setTimeContext(
      action.id, TimeContext.create(fromDate: from ?? DateTime(2026, 12, 15)));
}

/// Records the Outcome being passed over often enough to be Bypassed.
Future<void> _passOver(GtdDatabase db, String id) async {
  for (var i = 0; i < 3; i++) {
    final sessionId = await db.focusSessionDao.openSession(
      userId: 'local',
      taskIds: [],
      skippedTaskIds: {id},
      now: DateTime(2026, 12, 10, 9 + i),
    );
    await db.focusSessionDao.closeSession(
        sessionId: sessionId, now: DateTime(2026, 12, 10, 10 + i));
  }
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

    test('a sitting reads one Follow-up day, so a wait lands in one step',
        () async {
      // The wait's Follow-up falls due on the 15th; the sitting reads the
      // 14th. If the two steps read different days, a wait whose day turns
      // between the two loads lands in neither: it is not Bypassed (it was
      // not on Next when that step was read) and it is not Waiting For (it
      // is Bypassed by then).
      var clock = () => DateTime(2026, 12, 14, 23, 50);
      container.dispose();
      container = ProviderContainer(overrides: [
        ...pinAllOnOneScreen,
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubPeriodicReviewNotificationService()),
        clockProvider.overrideWith((ref) => () => clock()),
      ]);

      await _insertWait(db, 'w1');
      await _passOver(db, 'w1');

      final notifier = container.read(periodicReviewProvider.notifier);
      await notifier.loadBypassedSnapshot();
      final bypassed = container.read(periodicReviewProvider).bypassedNav;
      expect(bypassed.isLoaded, isTrue);
      expect(bypassed.length, 0,
          reason: 'the Follow-up is not due on the 14th, so the wait is not '
              'on Next and cannot be Bypassed');

      // The clock crosses midnight into the day the Follow-up falls due.
      clock = () => DateTime(2026, 12, 15, 0, 10);
      await notifier.loadWaitingForSnapshot();

      final waitingFor = container.read(periodicReviewProvider).waitingForNav;
      expect(waitingFor.items?.map((t) => t.id), contains('w1'),
          reason: 'the sitting still reads the 14th, so the wait is Waiting '
              'For and not Bypassed');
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

  group('a Sublist that is not due', () {
    late GtdDatabase db;
    late ProviderContainer container;
    var now = DateTime.utc(2026, 12, 14, 12);

    setUp(() async {
      db = GtdDatabase(NativeDatabase.memory());
      container = ProviderContainer(overrides: [
        ...pinAllOnOneScreen,
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
      ]);
      await container.read(syncedPreferencesProvider.future);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    /// A Sublist the user made.
    Future<void> sublist(String id, String name) => db.tagDao.upsertTag(
          TagsCompanion(
            id: Value(id),
            name: Value(name),
            type: const Value('sublist'),
            userId: const Value('local'),
          ),
        );

    /// An Outcome waiting in Someday/Maybe, [age] old.
    Future<void> maybe(String id, {Duration age = Duration.zero}) =>
        db.into(db.todos).insert(TodosCompanion(
          id: Value(id),
          title: Value(id),
          userId: const Value('local'),
          intent: const Value('maybe'),
          createdAt: Value(now.subtract(age)),
          updatedAt: Value(now),
        ));

    /// Files [outcomeId] under [sublistId].
    Future<void> fileUnder(String outcomeId, String sublistId) =>
        db.tagDao.setSublistOfOutcome(outcomeId, 'local', sublistId);

    /// How often the Sublist is reviewed.
    Future<void> everyWeeks(String sublistId, int weeks) =>
        setSublistReviewEveryWeeks(
          container.read(syncedPreferencesProvider.notifier),
          sublistId,
          weeks,
        );

    /// When the Sublist was last reviewed.
    Future<void> reviewedAt(String sublistId, DateTime at) =>
        container.read(syncedPreferencesProvider.notifier).set(
              sublistLastReviewedAtKey(sublistId),
              at.toUtc().toIso8601String(),
            );

    /// The Outcome ids the Someday/Maybe step holds.
    List<String> somedayIds() => container
        .read(periodicReviewProvider)
        .somedayNav
        .items!
        .map((todo) => todo.id)
        .toList();

    /// A Sublist reviewed every four weeks, last reviewed three weeks ago:
    /// its next review is a week away.
    Future<void> notDueSublist(String id, String name) async {
      await sublist(id, name);
      await everyWeeks(id, 4);
      await reviewedAt(id, now.subtract(const Duration(days: 21)));
    }

    test('is left out of the Someday/Maybe step', () async {
      await notDueSublist('s1', 'Movies');
      await maybe('movie1');
      await maybe('movie2');
      await maybe('loose');
      await fileUnder('movie1', 's1');
      await fileUnder('movie2', 's1');

      await container
          .read(periodicReviewProvider.notifier)
          .loadSomedaySnapshot();

      expect(somedayIds(), ['loose'],
          reason: 'the default list is reviewed in every Weekly Review');
      expect(container.read(periodicReviewProvider).somedayHeldSublistIds,
          isEmpty);
    });

    test('is left out of the estimate and the item count', () async {
      await notDueSublist('s1', 'Movies');
      await maybe('movie1');
      await fileUnder('movie1', 's1');

      await container
          .read(periodicReviewProvider.notifier)
          .loadSomedaySnapshot();

      final state = container.read(periodicReviewProvider);
      final costs = container.read(ceremonyItemCostsProvider);
      expect(state.itemsCostAt(costs), Duration.zero);
      expect(state.itemCount, 0);
      expect(
          await container
              .read(periodicReviewProvider.notifier)
              .remainingItemCount(),
          0);
    });

    test('is counted as neither skipped nor kept', () async {
      await notDueSublist('s1', 'Movies');
      await maybe('movie1');
      await fileUnder('movie1', 's1');

      await container
          .read(periodicReviewProvider.notifier)
          .loadSomedaySnapshot();

      final tally = container.read(periodicReviewProvider).somedayTally;
      expect(tally.totalCount, 0);
      expect(tally.skippedCount, 0);
    });

    test('is not in a short session\'s pool', () async {
      await notDueSublist('s1', 'Movies');
      // The oldest Outcome of all: were it in the pool, it would be first.
      await maybe('movie1', age: const Duration(minutes: 100));
      await fileUnder('movie1', 's1');
      for (var index = 0; index < 5; index++) {
        await maybe('kept$index',
            age: Duration(minutes: 50 - index * 10));
      }

      await container
          .read(periodicReviewProvider.notifier)
          .startSession(budgetMinutes: 2);

      final state = container.read(periodicReviewProvider);
      expect(state.isFinalSession, isFalse);
      expect(state.somedayNav.items!.map((todo) => todo.id),
          isNot(contains('movie1')));
      expect(state.somedayNav.length, 4,
          reason: 'two minutes holds four Outcomes, not the movie');
    });

    test('is stamped as reviewed when a completed review held it', () async {
      await sublist('s1', 'Movies');
      await maybe('movie1');
      await fileUnder('movie1', 's1');
      await notDueSublist('s2', 'Books');
      final notHeldBefore = sublistLastReviewedAtUtc(
          container.read(syncedPreferencesProvider).value!, 's2');

      final notifier = container.read(periodicReviewProvider.notifier);
      await notifier.loadSomedaySnapshot();
      await notifier.completeReview();

      final prefs = container.read(syncedPreferencesProvider).value!;
      expect(sublistLastReviewedAtUtc(prefs, 's1'), isNotNull,
          reason: 'the Sublist the review held is due again in a week');
      expect(sublistLastReviewedAtUtc(prefs, 's2'), notHeldBefore,
          reason: 'the review never held the Sublist that was not due');
    });

    test('is not stamped when a partial session ends', () async {
      await sublist('s1', 'Movies');
      await maybe('movie1');
      await fileUnder('movie1', 's1');
      for (var index = 0; index < 5; index++) {
        await maybe('kept$index', age: Duration(minutes: 50 - index * 10));
      }

      final notifier = container.read(periodicReviewProvider.notifier);
      await notifier.startSession(budgetMinutes: 2);
      await notifier.completeSession();

      final prefs = container.read(syncedPreferencesProvider).value!;
      expect(sublistLastReviewedAtUtc(prefs, 's1'), isNull,
          reason: 'a partial session is not a review of the Sublist');
    });

    test('is not stamped when it falls due after the snapshot loaded',
        () async {
      await sublist('s1', 'Movies');
      await everyWeeks('s1', 4);
      // Three weeks ago: due in a week.
      await reviewedAt('s1', now.subtract(const Duration(days: 21)));

      final notifier = container.read(periodicReviewProvider.notifier);
      await notifier.loadSomedaySnapshot();
      expect(container.read(periodicReviewProvider).somedayHeldSublistIds,
          isEmpty);
      final before = sublistLastReviewedAtUtc(
          container.read(syncedPreferencesProvider).value!, 's1');

      // A week later the Sublist is due, but this review never held it.
      now = now.add(const Duration(days: 7));
      expect(
        dueSublistIds(
          sublistIds: const ['s1'],
          prefs: container.read(syncedPreferencesProvider).value!,
          reviewDayLocal: localDayOf(now),
        ),
        contains('s1'),
        reason: 'four weeks after the last review, the Sublist is due',
      );
      await notifier.completeReview();

      final prefs = container.read(syncedPreferencesProvider).value!;
      expect(sublistLastReviewedAtUtc(prefs, 's1'), before,
          reason: 'the review never held the Sublist, so it stamps nothing');
    });

    test('is held and stamped when it holds no Outcome of its own', () async {
      await sublist('s1', 'Movies');
      await maybe('loose');

      final notifier = container.read(periodicReviewProvider.notifier);
      await notifier.loadSomedaySnapshot();

      expect(container.read(periodicReviewProvider).somedayHeldSublistIds,
          {'s1'},
          reason: 'a Sublist that was due was held, empty or not');

      await notifier.completeReview();
      final prefs = container.read(syncedPreferencesProvider).value!;
      expect(sublistLastReviewedAtUtc(prefs, 's1'), isNotNull);
    });
  });

  group('the review completion', () {
    late GtdDatabase db;
    late ProviderContainer container;
    late _RecordingSyncedPreferences preferences;
    var now = DateTime.utc(2026, 12, 14, 12);

    setUp(() async {
      db = GtdDatabase(NativeDatabase.memory());
      preferences = _RecordingSyncedPreferences();
      container = ProviderContainer(overrides: [
        ...pinAllOnOneScreen,
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
        syncedPreferencesProvider.overrideWith(() => preferences),
      ]);
      await container.read(syncedPreferencesProvider.future);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    /// A Sublist the user made, with one Outcome waiting in it.
    Future<void> sublistWithOutcome() async {
      await db.tagDao.upsertTag(
        TagsCompanion(
          id: Value('s1'),
          name: Value('Movies'),
          type: const Value('sublist'),
          userId: const Value('local'),
        ),
      );
      await db.into(db.todos).insert(TodosCompanion(
            id: Value('movie1'),
            title: Value('movie1'),
            userId: const Value('local'),
            intent: const Value('maybe'),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
      await db.tagDao.setSublistOfOutcome('movie1', 'local', 's1');
    }

    test('is written with the Sublist stamps, in one write', () async {
      await sublistWithOutcome();

      final notifier = container.read(periodicReviewProvider.notifier);
      await notifier.loadSomedaySnapshot();
      await notifier.completeReview();

      expect(preferences.setCalls, isEmpty,
          reason: 'the review is written in one go, not key by key');
      expect(preferences.setManyCalls, hasLength(1));
      final written = preferences.setManyCalls.single;
      expect(
        written.keys,
        containsAll([
          'periodic_review_last_completed_at',
          'periodic_review_last_session_finished_at',
          sublistLastReviewedAtKey('s1'),
        ]),
        reason: 'the Sublist the review held is stamped with the completion',
      );
      expect(written[sublistLastReviewedAtKey('s1')],
          written['periodic_review_last_completed_at'],
          reason: 'the Sublist stamp and the review completion share an instant');
    });
  });
}

/// Synced preferences that remember how they were written, so a test can see
/// that a set of keys went in together.
class _RecordingSyncedPreferences extends SyncedPreferencesNotifier {
  final List<String> setCalls = [];
  final List<Map<String, dynamic>> setManyCalls = [];
  final Map<String, dynamic> values = <String, dynamic>{};

  @override
  Future<SyncedPreferences> build() async => SyncedPreferences(Map.of(values));

  @override
  Future<void> set(String key, dynamic value) async {
    setCalls.add(key);
    values[key] = value;
    state = AsyncData(SyncedPreferences(Map.of(values)));
  }

  @override
  Future<void> setMany(Map<String, dynamic> entries) async {
    setManyCalls.add(Map.of(entries));
    values.addAll(entries);
    state = AsyncData(SyncedPreferences(Map.of(values)));
  }
}
