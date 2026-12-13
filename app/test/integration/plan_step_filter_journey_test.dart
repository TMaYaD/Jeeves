/// Journey: the filter sidebar narrows Daily Planning (#1345).
///
/// The Label, energy and time-estimate filters narrow Up Next, the Skipped
/// list and both groups of the plan search, and never widen the Day Check
/// energy cut. Today's Plan and the capacity bar are left alone.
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
import 'package:jeeves/providers/outcome_filter_provider.dart';
import 'package:jeeves/providers/tag_filter_provider.dart';
import 'package:jeeves/services/notification_service.dart';

import '../test_helpers.dart';

const _userId = 'local';

/// An Outcome, its current Action and its Labels.
///
/// [actionEnergyLevel] puts an energy on the current Action, which wins over
/// the Outcome's own energy on read (the D2 read rule).
Future<void> _outcome(
  GtdDatabase db,
  String id, {
  String intent = 'next',
  bool withAction = true,
  String? energyLevel,
  int? timeEstimate,
  List<String> labels = const [],
  String? actionEnergyLevel,
}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Outcome $id'),
        intent: Value(intent),
        energyLevel: Value(energyLevel),
        timeEstimate: Value(timeEstimate),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  if (withAction) {
    await seedCurrentAction(db,
        outcomeId: id, text: 'work on $id', userId: _userId);
    if (actionEnergyLevel != null) {
      await (db.update(db.actions)..where((a) => a.id.equals('action-$id')))
          .write(ActionsCompanion(energyLevel: Value(actionEnergyLevel)));
    }
  }
  for (final tagId in labels) {
    await db.tagDao.assignTag(id, tagId, _userId);
  }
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

    for (final (id, name) in const [('home', 'Home'), ('phone', 'Phone')]) {
      await db.tagDao.upsertTag(TagsCompanion(
        id: Value(id),
        name: Value(name),
        type: const Value('context'),
        userId: const Value(_userId),
      ));
    }

    // Every Next Outcome below carries a current Action, so it sits on Up
    // Next until it is skipped.
    await _outcome(db, 'both',
        labels: ['home', 'phone'], energyLevel: 'medium', timeEstimate: 30);
    await _outcome(db, 'home-only',
        labels: ['home'], energyLevel: 'low', timeEstimate: 15);
    await _outcome(db, 'phone-only',
        labels: ['phone'], energyLevel: 'low', timeEstimate: 15);
    await _outcome(db, 'unlabelled', energyLevel: 'low', timeEstimate: 15);
    await _outcome(db, 'unestimated', energyLevel: 'low');
    await _outcome(db, 'heavy',
        labels: ['home'], energyLevel: 'high', timeEstimate: 120);
    // The Action says High, the Outcome says Low: the Action wins on read.
    await _outcome(db, 'action-heavy',
        energyLevel: 'low', timeEstimate: 15, actionEnergyLevel: 'high');
    // Two Someday Outcomes carrying a Label, so the plan search can offer
    // them outside Up Next.
    await _outcome(db, 'someday-home',
        intent: 'maybe', withAction: false, labels: ['home']);
    await _outcome(db, 'someday-phone',
        intent: 'maybe', withAction: false, labels: ['phone']);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Set<String> idsOf(List<Todo> rows) => {for (final t in rows) t.id};

  Set<String> candidateIds(List<OffUpNextCandidate> rows) =>
      {for (final c in rows) c.todo.id};

  bool sameIds(Set<String> ids, Set<String> expected) =>
      ids.length == expected.length && ids.containsAll(expected);

  /// The Up Next rows, once they are exactly [expected].
  Future<List<Todo>> upNextIds(Set<String> expected, {String? reason}) async {
    final sub = container.listen(nextForFocusSessionPlanningProvider, (_, _) {});
    addTearDown(sub.close);
    for (var i = 0; i < 300; i++) {
      final rows = sub.read().value;
      if (rows != null && sameIds(idsOf(rows), expected)) return rows;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('Up Next never reached $expected${reason == null ? '' : ' ($reason)'}');
  }

  /// The Skipped rows, once they are exactly [expected].
  Future<List<Todo>> skippedIds(Set<String> expected) async {
    final sub =
        container.listen(skippedNextForFocusSessionPlanningProvider, (_, _) {});
    addTearDown(sub.close);
    for (var i = 0; i < 300; i++) {
      final rows = sub.read().value;
      if (rows != null && sameIds(idsOf(rows), expected)) return rows;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('the Skipped list never reached $expected');
  }

  /// The Outcomes the plan search offers outside Up Next, once they are
  /// exactly [expected].
  Future<List<OffUpNextCandidate>> offUpNextIds(Set<String> expected) async {
    final sub = container.listen(
        offUpNextForFocusSessionPlanningProvider, (_, _) {});
    addTearDown(sub.close);
    Set<String> seen = const {};
    for (var i = 0; i < 300; i++) {
      final rows = sub.read();
      seen = candidateIds(rows);
      if (sameIds(seen, expected)) return rows;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('the "Not in Up Next" group never reached $expected (last: $seen)');
  }

  void selectLabels(Set<String> labelIds) {
    final notifier = container.read(tagFilterProvider.notifier);
    notifier.clear();
    for (final id in labelIds) {
      notifier.toggle(id);
    }
  }

  void selectEnergy(Set<String> levels) {
    final notifier = container.read(energyFilterProvider.notifier);
    notifier.clear();
    for (final level in levels) {
      notifier.toggle(level);
    }
  }

  test('several Labels narrow Up Next with AND semantics', () async {
    selectLabels({'home', 'phone'});
    await upNextIds({'both'});

    selectLabels({'home'});
    await upNextIds({'both', 'home-only', 'heavy'});
  });

  test('a Label-filtered Outcome can be planned and lands in the session',
      () async {
    selectLabels({'home', 'phone'});
    await upNextIds({'both'});

    final notifier = container.read(focusSessionPlanningProvider.notifier);
    notifier.selectTask('both');
    await notifier.startDay();

    final planned = await db.focusSessionDao.watchActiveSessionTasks().first;
    expect(planned.map((t) => t.id), contains('both'));
  });

  test("Today's Plan is never filtered", () async {
    final notifier = container.read(focusSessionPlanningProvider.notifier);
    notifier.selectTask('unlabelled');

    final sub = container.listen(
        focusSessionPlanningSelectedTasksProvider, (_, _) {});
    addTearDown(sub.close);
    for (var i = 0; i < 300; i++) {
      final rows = sub.read().value;
      if (rows != null && rows.isNotEmpty) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    // A Label filter that excludes the Outcome does not take it off the Plan.
    selectLabels({'home'});
    await Future<void>.delayed(const Duration(milliseconds: 100));

    final planned = sub.read().value ?? const <Todo>[];
    expect(idsOf(planned), {'unlabelled'});
  });

  test('the filters cannot widen the Day Check energy cut', () async {
    container.read(focusSessionPlanningProvider.notifier).setEnergyLevel('medium');

    // High would fit a High filter, but the day says Medium.
    selectEnergy({'high'});
    await upNextIds({});

    // Low fits the day, and the Low Outcomes are listed.
    selectEnergy({'low'});
    await upNextIds({'home-only', 'phone-only', 'unlabelled', 'unestimated'});
  });

  test("the current Action's energy wins over the Outcome's", () async {
    selectEnergy({'high'});
    await upNextIds({'heavy', 'action-heavy'},
        reason: 'the Action says High, so the Outcome reads High');

    selectEnergy({'low'});
    await upNextIds({'home-only', 'phone-only', 'unlabelled', 'unestimated'},
        reason: 'the Outcome says Low, but its Action says High');
  });

  test('an Outcome with no estimate is hidden under a ceiling', () async {
    container.read(timeEstimateCeilingMinutesProvider.notifier).toggle(30);
    await upNextIds({'both', 'home-only', 'phone-only', 'unlabelled', 'action-heavy'},
        reason: 'the Outcome with no estimate fits no ceiling');
  });

  test('the Skipped list obeys the Label filters', () async {
    final notifier = container.read(focusSessionPlanningProvider.notifier);
    notifier.skipTask('home-only');
    notifier.skipTask('phone-only');
    await skippedIds({'home-only', 'phone-only'});

    selectLabels({'home'});
    await skippedIds({'home-only'});

    selectLabels({'phone'});
    await skippedIds({'phone-only'});

    selectLabels({});
    await skippedIds({'home-only', 'phone-only'});
  });

  test('the "Not in Up Next" group obeys the Label filters', () async {
    // A Low day: the Outcomes above it are offered outside Up Next.
    container.read(focusSessionPlanningProvider.notifier).setEnergyLevel('low');

    await offUpNextIds(
        {'someday-home', 'someday-phone', 'both', 'heavy', 'action-heavy'});

    selectLabels({'home'});
    await offUpNextIds({'someday-home', 'both', 'heavy'});

    selectLabels({'phone'});
    await offUpNextIds({'someday-phone', 'both'});
  });

  test('clearing the filters restores Up Next', () async {
    selectLabels({'home', 'phone'});
    await upNextIds({'both'});

    selectLabels({});
    await upNextIds({
      'both',
      'home-only',
      'phone-only',
      'unlabelled',
      'unestimated',
      'heavy',
      'action-heavy',
    });
  });
}
