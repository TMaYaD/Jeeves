/// Starts after links in the domain store (issue #1334): the writes behind the
/// list and the crosses, what a move between Projects cuts, and their Undo.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/project_dao.dart';
import 'package:jeeves/database/daos/starts_after_dao.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/intent.dart';
import 'package:jeeves/models/outcome_order.dart';
import 'package:jeeves/models/project_placement.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';
import 'package:jeeves/sync/ids.dart';

import '../test_helpers.dart';

const _userId = 'test-user';
final _created = DateTime.utc(2026, 12, 30, 9);
final _t1 = DateTime.utc(2026, 12, 31, 9);
final _t2 = DateTime.utc(2026, 12, 31, 10);
const _house = 'p-house';
const _fete = 'p-fete';

void main() {
  setUpAll(configureSqliteForTests);

  late RecordingDomainOpCapture capture;
  late GtdDatabase db;
  var made = 0;

  Future<void> outcome(String id, {String? projectId = _house}) async {
    made++;
    await db.into(db.todos).insert(TodosCompanion(
          id: Value(id),
          title: Value('Outcome $id'),
          userId: const Value(_userId),
          createdAt: Value(_created.add(Duration(minutes: made))),
          lastClarifiedAt: Value(_created),
          intent: Value(Intent.next.value),
          projectId: Value(projectId),
        ));
  }

  Future<void> project(String id) =>
      db.into(db.projects).insert(ProjectsCompanion(
            id: Value(id),
            userId: const Value(_userId),
            name: Value(id),
            createdAt: Value(_created),
          ));

  /// A link written straight to the table, as sync leaves one: nothing checks
  /// it for a loop.
  Future<void> stored(String later, String earlier, DateTime at) =>
      db.into(db.outcomeStartsAfter).insert(OutcomeStartsAfterCompanion(
            id: Value(startsAfterIdFor(later, earlier)),
            outcomeId: Value(later),
            startsAfterOutcomeId: Value(earlier),
            linkedAt: Value(encodeInstant(at)!),
            userId: const Value(_userId),
          ));

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    capture = RecordingDomainOpCapture();
    db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
    made = 0;
    await project(_house);
    await project(_fete);
    for (final id in ['a', 'b', 'c']) {
      await outcome(id);
    }
  });
  tearDown(() async => db.close());

  Future<Set<String>> links() async => {
        for (final row in await db.select(db.outcomeStartsAfter).get())
          '${row.outcomeId}>${row.startsAfterOutcomeId}@${row.linkedAt}',
      };

  String link(String later, String earlier, DateTime at) =>
      '$later>$earlier@${encodeInstant(at)}';

  Future<StartsAfterChange> change(String id,
      {List<String> add = const [],
      List<String> remove = const [],
      DateTime? now}) async {
    final result = await db.startsAfterDao.changeLinks(
        outcomeId: id, add: add, remove: remove, now: now ?? _t1);
    return (result as LinksChanged).change;
  }

  Future<ProjectOutcomes> page([String projectId = _house]) =>
      db.projectDao.watchProjectOutcomes(projectId).first;

  Future<ProjectPlacement> put(String id, String projectId) async =>
      (await db.projectDao.putOutcomeInProject(
              outcomeId: id, projectId: projectId, now: _t2) as Placed)
          .change;

  Future<ProjectPlacement> takeOut(String id) async =>
      (await db.projectDao.takeOutcomeOut(outcomeId: id) as Placed).change;

  group('changing links', () {
    test('adds and removes in one write, each link whole', () async {
      await change('c', add: ['a']);
      capture.clear();

      await change('c', add: ['b'], remove: ['a'], now: _t2);

      expect(await links(), {link('c', 'b', _t2)});
      final ops = capture.forCollection(outcomeStartsAfterCollection);
      expect(ops.map((op) => op.tombstone), [true, false]);
      expect(ops.last.entityId, startsAfterIdFor('c', 'b'));
      expect(ops.last.fields, {
        'outcome_id': 'c',
        'starts_after_outcome_id': 'b',
        'linked_at': encodeInstant(_t2),
        'user_id': _userId,
      });
    });

    test('a loop is refused and nothing is written', () async {
      await change('b', add: ['a']);
      await change('c', add: ['b']);
      capture.clear();
      final before = await links();

      final result = await db.startsAfterDao
          .changeLinks(outcomeId: 'a', add: ['c'], now: _t2);

      expect(result, isA<LinksRefused>());
      expect(await links(), before);
      expect(capture.recorded, isEmpty);
    });

    test('an Outcome outside the Project is refused', () async {
      await outcome('z', projectId: _fete);

      final result = await db.startsAfterDao
          .changeLinks(outcomeId: 'a', add: ['z'], now: _t1);

      expect(result, isA<LinksRefused>());
      expect(await links(), isEmpty);
    });

    test('a stored loop does not block an unrelated change', () async {
      await stored('b', 'a', _t1);
      await stored('a', 'b', _t2);

      await change('c', add: ['a'], now: _t2);

      expect(await links(), contains(link('c', 'a', _t2)));
    });

    test('a link that arrived while the list was open survives Save', () async {
      // The list showed no link; `b` arrived since, and Save adds `a`.
      await stored('c', 'b', _t1);

      await change('c', add: ['a'], now: _t2);

      expect(await links(), {link('c', 'b', _t1), link('c', 'a', _t2)});
    });

    test('saying what is already said writes nothing', () async {
      await change('b', add: ['a']);
      capture.clear();

      final again = await change('b', add: ['a'], now: _t2);

      expect(again.isEmpty, isTrue);
      expect(capture.recorded, isEmpty);
      expect(await links(), {link('b', 'a', _t1)});
    });

    test('is Organising: last_clarified_at is unchanged', () async {
      await change('b', add: ['a']);

      for (final todo in await db.select(db.todos).get()) {
        expect(todo.lastClarifiedAt!.toUtc(), _created);
      }
    });
  });

  group('undo', () {
    test('of an addition removes it', () async {
      final added = await change('b', add: ['a']);

      await db.startsAfterDao.undoChange(added);

      expect(await links(), isEmpty);
    });

    test('of a removal puts the link back with its time, whole', () async {
      await change('b', add: ['a']);
      final removed = await change('b', remove: ['a'], now: _t2);
      capture.clear();

      await db.startsAfterDao.undoChange(removed);

      expect(await links(), {link('b', 'a', _t1)});
      expect(
          capture.forCollection(outcomeStartsAfterCollection).single.fields,
          hasLength(4));
    });

    test('of removing the older link of a loop gives the first state again',
        () async {
      await stored('b', 'a', _t1);
      await stored('a', 'b', _t2);
      final removed = await change('b', remove: ['a']);
      expect((await page()).ignored, isEmpty);

      await db.startsAfterDao.undoChange(removed);

      expect(await links(), {link('b', 'a', _t1), link('a', 'b', _t2)});
      expect((await page()).ignored.single.link.outcomeId, 'a');
    });

    test('leaves out a link whose Outcome has left the Project', () async {
      await change('b', add: ['a']);
      final removed = await change('b', remove: ['a']);
      await takeOut('a');

      await db.startsAfterDao.undoChange(removed);

      expect(await links(), isEmpty);
    });
  });

  group('leaving a Project cuts both directions, and Undo restores', () {
    setUp(() async {
      await change('b', add: ['a']);
      await change('c', add: ['b']);
    });

    final moves = <String, Future<ProjectPlacement> Function()>{
      'moving': () => put('b', _fete),
      'taking out': () => takeOut('b'),
      'putting in a new Project': () async =>
          (await db.projectDao.putOutcomeInNewProject(
                  outcomeId: 'b', name: 'New', userId: _userId, now: _t2)
              as Placed)
              .change,
    };
    for (final MapEntry(key: name, value: move) in moves.entries) {
      test(name, () async {
        capture.clear();

        final placement = await move();

        expect(await links(), isEmpty);
        expect(placement.cutTies, isTrue);
        expect(capture.forCollection(outcomeStartsAfterCollection),
            hasLength(2));

        await db.projectDao.undoPlacement(placement);

        expect(await links(), {link('b', 'a', _t1), link('c', 'b', _t1)});
      });
    }

    test('an ignored link is cut too', () async {
      await stored('a', 'c', _t2);

      await takeOut('a');

      expect(await links(), {link('c', 'b', _t1)});
    });

    test('a move with nothing to cut says so', () async {
      await outcome('d');

      expect((await put('d', _fete)).cutTies, isFalse);
    });

    test('an Outcome entering from no Project brings no old link', () async {
      await outcome('d', projectId: null);
      // Arrived from another device while `d` was out.
      await stored('d', 'a', _t1);

      final placement = await put('d', _house);

      expect(await links(), {link('b', 'a', _t1), link('c', 'b', _t1)});
      expect(placement.cutTies, isFalse);
    });
  });

  test('Done, Trash and restore keep links', () async {
    await change('b', add: ['a']);

    await db.todoDao.markDone('a');
    await db.todoDao.setIntent('b', Intent.trash);
    await db.todoDao.setIntent('b', Intent.next);

    expect(await links(), {link('b', 'a', _t1)});
  });

  group('what the page reads', () {
    test('a held-up Outcome is Later, in link order', () async {
      await change('a', add: ['c']);
      await change('b', add: ['a']);

      final read = await page();

      expect(read.canStart.map((o) => o.id), ['c']);
      expect(read.later.map((l) => l.outcome.id), ['a', 'b']);
      expect(read.later.first.startsAfterTitles, ['Outcome c']);
    });

    test('finishing or trashing the earlier one releases it', () async {
      await change('b', add: ['a']);

      await db.todoDao.markDone('a');

      final read = await page();
      expect(read.later, isEmpty);
      expect(read.canStart.map((o) => o.id), contains('b'));
    });

    test('a held-up Outcome that waits for a Person is Later', () async {
      await change('b', add: ['a']);
      final sam =
          await db.tagDao.findOrCreateTag('Sam', 'person', _userId);
      await db.tagDao.assignTag('b', sam, _userId);

      final read = await page();

      expect(read.waiting, isEmpty);
      expect(read.later.single.personNames, ['Sam']);
    });

    test('names the ignored link', () async {
      await stored('b', 'a', _t1);
      await stored('a', 'b', _t2);

      final ignored = (await page()).ignored.single;

      expect(ignored.outcomeTitle, 'Outcome a');
      expect(ignored.startsAfterTitle, 'Outcome b');
      expect(ignored.link,
          StartsAfterLink(
              outcomeId: 'a',
              startsAfterOutcomeId: 'b',
              linkedAt: encodeInstant(_t2)!));
    });

    test('updates when a link is written', () async {
      final later = db.projectDao
          .watchProjectOutcomes(_house)
          .map((read) => read.later.length);
      final seen = expectLater(later, emitsInOrder([0, 1]));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      await change('b', add: ['a']);

      await seen;
    });
  });
}
