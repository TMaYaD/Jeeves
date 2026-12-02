/// The energy and time-estimate filters of the filter sidebar (issues #1216
/// and #1217), over a real in-memory store.
///
/// The time-estimate filter is a ceiling: an Outcome shows if its estimate is
/// at or under it, and an Outcome with no estimate is hidden while it is set.
///
/// The filter narrows the lists the way the Label filter does: an Outcome
/// shows if its energy is any selected level, and an Outcome with no energy
/// matches no level at all. The energy read is the effective one — the
/// current Action's energy, or the Outcome's own when it has no Action.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/outcome_filter_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/providers/tag_filter_provider.dart';

import '../test_helpers.dart';

const _userId = 'local';

/// The Outcome ids of the seeded set, in the order the lists answer.
const _nextIds = ['n-low', 'n-medium', 'n-high', 'n-none'];
const _waitingIds = ['w-low', 'w-medium', 'w-high', 'w-none'];
const _somedayIds = ['s-low', 's-medium', 's-high', 's-none'];
const _doneIds = ['d-low', 'd-medium', 'd-high', 'd-none'];
const _trashIds = ['t-low', 't-medium', 't-high', 't-none'];

Future<void> _insertTag(
  GtdDatabase db,
  String id,
  String name,
  String type,
) =>
    db.tagDao.upsertTag(TagsCompanion(
      id: Value(id),
      name: Value(name),
      type: Value(type),
      userId: const Value(_userId),
    ));

/// Seeds an Outcome with an optional energy level, Label and person tag.
Future<void> _insertOutcome(
  GtdDatabase db,
  String id, {
  String intent = 'next',
  String? energyLevel,
  int? timeEstimate,
  String? label,
  String? person,
}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(id),
        intent: Value(intent),
        energyLevel: Value(energyLevel),
        timeEstimate: Value(timeEstimate),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  if (label != null) {
    await db.tagDao.assignTag(id, label, _userId);
  }
  if (person != null) {
    await db.tagDao.assignTag(id, person, _userId);
  }
}

/// Seeds a `current` Action carrying its own energy level and time estimate,
/// without touching the Outcome's own columns — so they can disagree.
Future<void> _insertActionWithEffort(
  GtdDatabase db,
  String outcomeId, {
  String? energyLevel,
  int? timeEstimate,
}) async {
  final now = DateTime.now();
  await db.into(db.actions).insert(ActionsCompanion(
        id: Value('action-$outcomeId'),
        outcomeId: Value(outcomeId),
        userId: const Value(_userId),
        actionText: Value('work on $outcomeId'),
        role: const Value('current'),
        energyLevel: Value(energyLevel),
        timeEstimate: Value(timeEstimate),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;

  setUp(() async {
    db = GtdDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);

    // Hold a listener on every provider under test, so the streams stay
    // subscribed across the filter changes.
    for (final provider in <ProviderListenable<AsyncValue<List<Todo>>>>[
      nextProvider,
      nextBeforeHidingProvider,
      waitingForProvider,
      somedayMaybeProvider,
      doneProvider,
      trashProvider,
      unfilteredNextProvider,
    ]) {
      addTearDown(container.listen(provider, (_, _) {}).close);
    }
    addTearDown(
        container.listen(waitingListGroupedProvider, (_, _) {}).close);

    // A context Label, and one person tag per waiting Outcome.
    await _insertTag(db, 'home', 'Home', 'context');
    for (final (id, name) in const [
      ('alice', 'Alice'),
      ('bob', 'Bob'),
      ('carol', 'Carol'),
      ('dave', 'Dave'),
    ]) {
      await _insertTag(db, id, name, 'person');
    }

    // Next: no person tag, so every one of them is on Next.
    for (final (id, level, estimate) in const [
      ('n-low', 'low', 5),
      ('n-medium', 'medium', 15),
      ('n-high', 'high', 60),
      ('n-none', null, null),
    ]) {
      await _insertOutcome(db, id, energyLevel: level, timeEstimate: estimate);
    }

    // Waiting For: a person tag each, so each is on Waiting For and, being
    // Actionless, off Next.
    for (final (id, level, estimate, person) in const [
      ('w-low', 'low', 5, 'alice'),
      ('w-medium', 'medium', 15, 'bob'),
      ('w-high', 'high', 60, 'carol'),
      ('w-none', null, null, 'dave'),
    ]) {
      await _insertOutcome(db, id,
          energyLevel: level, timeEstimate: estimate, person: person);
    }

    // Someday/Maybe, Done and Trash.
    for (final (id, level, estimate) in const [
      ('s-low', 'low', 5),
      ('s-medium', 'medium', 15),
      ('s-high', 'high', 60),
      ('s-none', null, null),
    ]) {
      await _insertOutcome(db, id,
          intent: 'maybe', energyLevel: level, timeEstimate: estimate);
    }
    for (final (id, level, estimate) in const [
      ('d-low', 'low', 5),
      ('d-medium', 'medium', 15),
      ('d-high', 'high', 60),
      ('d-none', null, null),
    ]) {
      await _insertOutcome(db, id, energyLevel: level, timeEstimate: estimate);
      await db.todoDao.markDone(id);
    }
    for (final (id, level, estimate) in const [
      ('t-low', 'low', 5),
      ('t-medium', 'medium', 15),
      ('t-high', 'high', 60),
      ('t-none', null, null),
    ]) {
      await _insertOutcome(db, id,
          intent: 'trash', energyLevel: level, timeEstimate: estimate);
    }
  });

  /// Waits for [provider] to answer with [expected], then returns the ids it
  /// answered with. Drift streams deliver on real async turns, so a short
  /// delay lets re-subscription settle.
  ///
  /// [ordered] is false for the lists that order by a timestamp the fixtures
  /// share, where only the membership is fixed.
  Future<List<String>> expectIds(
    ProviderListenable<AsyncValue<List<Todo>>> provider,
    List<String> expected, {
    bool ordered = true,
  }) async {
    List<String>? actual;
    Object? error;
    bool same(List<String> ids) => ordered
        ? ids.join(',') == expected.join(',')
        : ids.length == expected.length &&
            ids.toSet().containsAll(expected.toSet());
    for (var attempt = 0; attempt < 100; attempt++) {
      final value = container.read(provider);
      error = value.error;
      actual = value.value?.map((t) => t.id).toList();
      if (actual != null && same(actual)) return actual;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(actual, expected,
        reason: 'the provider answered with the error $error');
    return actual ?? const <String>[];
  }

  test('toggling adds a level, toggling it again removes it', () {
    final notifier = container.read(energyFilterProvider.notifier);

    notifier.toggle('low');
    expect(container.read(energyFilterProvider), {'low'});

    notifier.toggle('medium');
    expect(container.read(energyFilterProvider), {'low', 'medium'});

    notifier.toggle('low');
    expect(container.read(energyFilterProvider), {'medium'});

    notifier.clear();
    expect(container.read(energyFilterProvider), isEmpty);
  });

  test('a filter is active with only a Label, and with only a level', () {
    expect(container.read(outcomeFilterActiveProvider), isFalse);

    container.read(tagFilterProvider.notifier).toggle('home');
    expect(container.read(outcomeFilterActiveProvider), isTrue);
    container.read(tagFilterProvider.notifier).clear();
    expect(container.read(outcomeFilterActiveProvider), isFalse);

    container.read(energyFilterProvider.notifier).toggle('low');
    expect(container.read(outcomeFilterActiveProvider), isTrue);
  });

  test('the Next list narrows by the selected energy levels', () async {
    await expectIds(nextProvider, _nextIds);

    container.read(energyFilterProvider.notifier).toggle('low');
    await expectIds(nextProvider, ['n-low']);

    container.read(energyFilterProvider.notifier).toggle('medium');
    await expectIds(nextProvider, ['n-low', 'n-medium']);

    container.read(energyFilterProvider.notifier).clear();
    await expectIds(nextProvider, _nextIds);
  });

  test('the Next list before hiding narrows by the selected energy levels',
      () async {
    await expectIds(nextBeforeHidingProvider, _nextIds);

    container.read(energyFilterProvider.notifier).toggle('high');
    await expectIds(nextBeforeHidingProvider, ['n-high']);

    container.read(energyFilterProvider.notifier).clear();
    await expectIds(nextBeforeHidingProvider, _nextIds);
  });

  test('the Waiting For list narrows by the selected energy levels', () async {
    await expectIds(waitingForProvider, _waitingIds);

    container.read(energyFilterProvider.notifier).toggle('medium');
    await expectIds(waitingForProvider, ['w-medium']);

    container.read(energyFilterProvider.notifier).clear();
    await expectIds(waitingForProvider, _waitingIds);
  });

  test('a person whose Outcomes are all filtered out has no group', () async {
    Map<Tag, List<Todo>>? grouped;
    for (var attempt = 0; attempt < 100; attempt++) {
      grouped = container.read(waitingListGroupedProvider).value;
      if (grouped != null && grouped.isNotEmpty) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(grouped?.keys.map((t) => t.name).toList(),
        ['Alice', 'Bob', 'Carol', 'Dave']);

    container.read(energyFilterProvider.notifier).toggle('low');
    for (var attempt = 0; attempt < 100; attempt++) {
      grouped = container.read(waitingListGroupedProvider).value;
      if (grouped != null && grouped.length == 1) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(grouped?.keys.map((t) => t.name).toList(), ['Alice']);
  });

  test('the Someday/Maybe list narrows by the selected energy levels',
      () async {
    await expectIds(somedayMaybeProvider, _somedayIds);

    container.read(energyFilterProvider.notifier).toggle('high');
    await expectIds(somedayMaybeProvider, ['s-high']);

    container.read(energyFilterProvider.notifier).clear();
    await expectIds(somedayMaybeProvider, _somedayIds);
  });

  test('the Done list narrows by the selected energy levels', () async {
    await expectIds(doneProvider, _doneIds, ordered: false);

    container.read(energyFilterProvider.notifier).toggle('low');
    await expectIds(doneProvider, ['d-low']);

    container.read(energyFilterProvider.notifier).clear();
    await expectIds(doneProvider, _doneIds, ordered: false);
  });

  test('the Trash list narrows by the selected energy levels', () async {
    await expectIds(trashProvider, _trashIds, ordered: false);

    container.read(energyFilterProvider.notifier).toggle('medium');
    await expectIds(trashProvider, ['t-medium']);

    container.read(energyFilterProvider.notifier).clear();
    await expectIds(trashProvider, _trashIds, ordered: false);
  });

  test('the unfiltered Next list keeps everything while a level is selected',
      () async {
    container.read(energyFilterProvider.notifier).toggle('low');
    await expectIds(unfilteredNextProvider, _nextIds);
  });

  group('energy and Labels together', () {
    setUp(() async {
      // Three Outcomes on Next: one carrying both, one only the Label, one
      // only the energy.
      await _insertOutcome(db, 'both', energyLevel: 'low', label: 'home');
      await _insertOutcome(db, 'label-only', label: 'home');
      await _insertOutcome(db, 'energy-only', energyLevel: 'low');
    });

    test('only the Outcome carrying both shows', () async {
      container.read(tagFilterProvider.notifier).toggle('home');
      container.read(energyFilterProvider.notifier).toggle('low');

      await expectIds(
        nextProvider,
        ['both'],
      );
    });
  });

  test("an Outcome's current Action carries the energy that counts", () async {
    // The Outcome's own energy is low, but its current Action's is high.
    await _insertOutcome(db, 'acted', energyLevel: 'low');
    await _insertActionWithEffort(db, 'acted', energyLevel: 'high');

    container.read(energyFilterProvider.notifier).toggle('low');
    await expectIds(nextProvider, ['n-low']);

    container.read(energyFilterProvider.notifier).clear();
    container.read(energyFilterProvider.notifier).toggle('high');
    await expectIds(nextProvider, ['n-high', 'acted']);
  });

  group('the time-estimate ceiling', () {
    final ceiling = timeEstimateCeilingMinutesProvider;

    test('toggling sets it, replaces it, and clears it on the same value', () {
      final notifier = container.read(ceiling.notifier);
      expect(container.read(ceiling), isNull);

      notifier.toggle(15);
      expect(container.read(ceiling), 15);

      notifier.toggle(30);
      expect(container.read(ceiling), 30);

      notifier.toggle(30);
      expect(container.read(ceiling), isNull);

      notifier.toggle(15);
      notifier.clear();
      expect(container.read(ceiling), isNull);
    });

    test('a filter is active with only a ceiling', () {
      expect(container.read(outcomeFilterActiveProvider), isFalse);
      container.read(ceiling.notifier).toggle(15);
      expect(container.read(outcomeFilterActiveProvider), isTrue);
    });

    test('Next and Next before hiding keep estimates at or under it',
        () async {
      container.read(ceiling.notifier).toggle(15);
      await expectIds(nextProvider, ['n-low', 'n-medium']);
      await expectIds(nextBeforeHidingProvider, ['n-low', 'n-medium']);

      container.read(ceiling.notifier).clear();
      await expectIds(nextProvider, _nextIds);
      await expectIds(nextBeforeHidingProvider, _nextIds);
    });

    test('Waiting For narrows, and a person with none left has no group',
        () async {
      container.read(ceiling.notifier).toggle(15);
      await expectIds(waitingForProvider, ['w-low', 'w-medium']);

      Map<Tag, List<Todo>>? grouped;
      for (var attempt = 0; attempt < 100; attempt++) {
        grouped = container.read(waitingListGroupedProvider).value;
        if (grouped != null && grouped.length == 2) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(grouped?.keys.map((t) => t.name).toList(), ['Alice', 'Bob']);

      container.read(ceiling.notifier).clear();
      await expectIds(waitingForProvider, _waitingIds);
    });

    test('Someday/Maybe, Done and Trash narrow', () async {
      container.read(ceiling.notifier).toggle(15);
      await expectIds(somedayMaybeProvider, ['s-low', 's-medium']);
      await expectIds(doneProvider, ['d-low', 'd-medium'], ordered: false);
      await expectIds(trashProvider, ['t-low', 't-medium'], ordered: false);

      container.read(ceiling.notifier).clear();
      await expectIds(somedayMaybeProvider, _somedayIds);
      await expectIds(doneProvider, _doneIds, ordered: false);
      await expectIds(trashProvider, _trashIds, ordered: false);
    });

    test('the unfiltered Next list keeps everything', () async {
      container.read(ceiling.notifier).toggle(15);
      await expectIds(unfilteredNextProvider, _nextIds);
    });

    test('ceiling, energy and a Label all have to match', () async {
      await _insertOutcome(db, 'all-three',
          energyLevel: 'low', timeEstimate: 15, label: 'home');
      await _insertOutcome(db, 'wrong-energy',
          energyLevel: 'high', timeEstimate: 15, label: 'home');
      await _insertOutcome(db, 'too-long',
          energyLevel: 'low', timeEstimate: 60, label: 'home');
      await _insertOutcome(db, 'no-label', energyLevel: 'low', timeEstimate: 15);

      container.read(tagFilterProvider.notifier).toggle('home');
      container.read(energyFilterProvider.notifier).toggle('low');
      container.read(ceiling.notifier).toggle(15);

      await expectIds(nextProvider, ['all-three']);
    });

    test("an Outcome's current Action carries the estimate that counts",
        () async {
      // The Outcome's own estimate is 5, but its current Action's is 60.
      await _insertOutcome(db, 'acted', timeEstimate: 5);
      await _insertActionWithEffort(db, 'acted', timeEstimate: 60);

      container.read(ceiling.notifier).toggle(15);
      await expectIds(nextProvider, ['n-low', 'n-medium']);

      container.read(ceiling.notifier).toggle(60);
      await expectIds(nextProvider, ['n-low', 'n-medium', 'n-high', 'acted']);
    });
  });
}
