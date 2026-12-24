/// The Weekly Review's Someday/Maybe step, grouped by Sublist (issue #1305).
///
/// The step walks the Someday/Maybe Outcomes list by list: the default list
/// first, then each Sublist in the order the user put them in. A Keep leaves
/// the Outcome where it is, so it stays in its Sublist.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/sublist_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/services/clarification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;
  final now = DateTime.utc(2026, 12, 14, 12);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => now),
    ]);
    await container.read(syncedPreferencesProvider.future);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> sublist(String id, String name) => db.tagDao.upsertTag(
        TagsCompanion(
          id: Value(id),
          name: Value(name),
          type: const Value('sublist'),
          userId: const Value('local'),
        ),
      );

  /// An Outcome, created [minutesAgo] minutes ago: the review ranks the
  /// oldest first, so the age decides which a short session keeps.
  Future<void> outcome(String id, {int minutesAgo = 0}) =>
      db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(id),
        userId: const Value('local'),
        intent: const Value('maybe'),
        createdAt: Value(now.subtract(Duration(minutes: minutesAgo))),
        updatedAt: Value(now),
      ));

  Future<void> order(List<String> ids) => container
      .read(syncedPreferencesProvider.notifier)
      .set(kSublistOrderPrefKey, ids);

  Future<List<String>> snapshotIds() async {
    final notifier = container.read(periodicReviewProvider.notifier);
    await notifier.loadSomedaySnapshot();
    return container
        .read(periodicReviewProvider)
        .somedayNav
        .items!
        .map((todo) => todo.id)
        .toList();
  }

  group('the Someday/Maybe step', () {
    test('walks the default list first, then each Sublist in order',
        () async {
      await sublist('s1', 'Books');
      await sublist('s2', 'Trips');
      await outcome('inBooks', minutesAgo: 3);
      await outcome('loose', minutesAgo: 2);
      await outcome('inTrips', minutesAgo: 1);
      await db.tagDao.setSublistOfOutcome('inBooks', 'local', 's1');
      await db.tagDao.setSublistOfOutcome('inTrips', 'local', 's2');
      // The order the user put them in: Trips before Books.
      await order(['s2', 's1']);

      expect(await snapshotIds(), ['loose', 'inTrips', 'inBooks']);
    });

    test('holds every Sublist\'s items', () async {
      await sublist('s1', 'Books');
      await sublist('s2', 'Trips');
      await outcome('inBooks', minutesAgo: 3);
      await outcome('alsoInBooks', minutesAgo: 2);
      await outcome('inTrips', minutesAgo: 1);
      await outcome('loose');
      await db.tagDao.setSublistOfOutcome('inBooks', 'local', 's1');
      await db.tagDao.setSublistOfOutcome('alsoInBooks', 'local', 's1');
      await db.tagDao.setSublistOfOutcome('inTrips', 'local', 's2');

      expect(await snapshotIds(),
          ['loose', 'inBooks', 'alsoInBooks', 'inTrips']);
    });

    test('names the Sublist each Outcome waits in', () async {
      await sublist('s1', 'Books');
      await outcome('inBooks');
      await outcome('loose');
      await db.tagDao.setSublistOfOutcome('inBooks', 'local', 's1');

      await snapshotIds();

      final names = container.read(periodicReviewProvider).somedaySublistNames;
      expect(names['inBooks'], 'Books');
      expect(names.containsKey('loose'), isFalse);
    });

    test('a short session keeps the group order', () async {
      await sublist('s1', 'Books');
      await sublist('s2', 'Trips');
      // Oldest first, and interleaved: the lists are what groups them.
      await outcome('loose', minutesAgo: 5);
      await outcome('inBooks', minutesAgo: 4);
      await outcome('inTrips', minutesAgo: 3);
      await outcome('alsoLoose', minutesAgo: 2);
      await outcome('newest', minutesAgo: 1);
      await db.tagDao.setSublistOfOutcome('inBooks', 'local', 's1');
      await db.tagDao.setSublistOfOutcome('inTrips', 'local', 's2');

      final notifier = container.read(periodicReviewProvider.notifier);
      await notifier.loadAllSnapshots();
      // Five Outcomes at half a minute each: a two-minute session holds four.
      await notifier.startSession(budgetMinutes: 2);

      final selected = container.read(periodicReviewProvider);
      expect(selected.isFinalSession, isFalse);
      expect(selected.somedayNav.items!.map((todo) => todo.id),
          ['loose', 'alsoLoose', 'inBooks', 'inTrips'],
          reason: 'the kept subset is still grouped, list by list');
    });

    test('Keep on Someday leaves the membership', () async {
      await sublist('s1', 'Books');
      await outcome('inBooks');
      await db.tagDao.setSublistOfOutcome('inBooks', 'local', 's1');

      await snapshotIds();

      // The Keep on this step: it stamps the Outcome and leaves it where it
      // is.
      await DaoClarificationService(db).stampClarified('inBooks');

      final links = await db.tagDao.sublistOfOutcomes({'inBooks'});
      expect(links['inBooks'], 's1');
      final inSublist = await db.todoDao.watchSublistOutcomes('s1').first;
      expect(inSublist.map((todo) => todo.id), contains('inBooks'));
    });
  });

  group('an Outcome left in two Sublists by a pending repair', () {
    test('appears once, under the first of its Sublists, naming both',
        () async {
      await sublist('s1', 'Books');
      await sublist('s2', 'Trips');
      await outcome('both', minutesAgo: 2);
      await outcome('inTrips', minutesAgo: 1);
      await db.tagDao.assignTag('both', 's1', 'local');
      await db.tagDao.assignTag('both', 's2', 'local');
      await db.tagDao.setSublistOfOutcome('inTrips', 'local', 's2');
      await order(['s1', 's2']);

      expect(await snapshotIds(), ['both', 'inTrips']);
      final names = container.read(periodicReviewProvider).somedaySublistNames;
      expect(names['both'], 'Books, Trips');
      expect(names['inTrips'], 'Trips');
    });

    test('names its Sublists in the order the user put them in', () async {
      await sublist('s1', 'Books');
      await sublist('s2', 'Trips');
      await outcome('both');
      await db.tagDao.assignTag('both', 's1', 'local');
      await db.tagDao.assignTag('both', 's2', 'local');
      await order(['s2', 's1']);

      await snapshotIds();

      expect(container.read(periodicReviewProvider).somedaySublistNames['both'],
          'Trips, Books');
    });

    test('is in the sitting when any of its Sublists is due', () async {
      await sublist('s1', 'Books');
      await sublist('s2', 'Trips');
      await outcome('both');
      await db.tagDao.assignTag('both', 's1', 'local');
      await db.tagDao.assignTag('both', 's2', 'local');
      // Books was reviewed a week ago and is reviewed every four weeks: not
      // due. Trips has the default frequency: due.
      final preferences = container.read(syncedPreferencesProvider.notifier);
      await setSublistReviewEveryWeeks(preferences, 's1', 4);
      await preferences.set(sublistLastReviewedAtKey('s1'),
          now.subtract(const Duration(days: 7)).toIso8601String());

      expect(await snapshotIds(), ['both']);
    });
  });
}
