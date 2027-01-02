import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/vault/page_codec.dart';
import 'package:jeeves/sync/vault/page_layout.dart';

Hlc _at(int ms) => Hlc.forMember('0' * 32, ms);

Change _change(String collection, String id, Map<String, Object?> values,
    {int ms = 1700000000000, Hlc? tombstone}) {
  return Change(
    collection: collection,
    entityId: id,
    fields: {for (final e in values.entries) e.key: ClockedValue(e.value, _at(ms))},
    tombstone: tombstone,
  );
}

void main() {
  final outcome = _change('todos', 'o1', {
    'title': 'Ship it',
    'notes': 'Some notes',
    'due_date': '2026-12-01T00:00:00.000Z',
    'user_id': 'u',
  });
  final planned = _change('actions', 'a2',
      {'outcome_id': 'o1', 'text': 'second', 'role': 'planned', 'position': 1});
  final first = _change('actions', 'a1',
      {'outcome_id': 'o1', 'text': 'first', 'role': 'planned', 'position': 0});
  final done = _change('actions', 'a3',
      {'outcome_id': 'o1', 'text': 'finished', 'role': 'done', 'position': null});
  final tag = _change('tags', 't1', {'name': 'Work', 'type': 'area'});
  final link = _change('todo_tags', 'l1', {'todo_id': 'o1', 'tag_id': 't1'});
  const key = VaultPageKey(VaultPageKind.outcome, 'o1');

  test('an Outcome page shows its fields and checklist, and is deterministic', () {
    final page = layOutPage(key, [done, planned, outcome, link, tag, first]);
    expect(page.frontmatter['title'], 'Ship it');
    expect(page.frontmatter['area'], 'Work');
    expect(page.frontmatter['due'], '2026-12-01T00:00:00.000Z');
    expect(page.notes, 'Some notes\n');
    expect([for (final l in page.checklist) '${l.done}:${l.text}'],
        ['false:first', 'false:second', 'true:finished']);
    final shuffled = layOutPage(key, [first, tag, link, outcome, planned, done]);
    expect(renderPage(shuffled), renderPage(page));
    expect(parsePage(renderPage(page)).checklist, page.checklist);
  });

  test('a field the page does not show travels in the block with its value', () {
    final page = layOutPage(key, [outcome]);
    final userId = page.block!.firstWhere((e) => e.field == 'user_id');
    expect(userId.hasCarriedValue, isTrue);
    expect(userId.carriedValue, 'u');
    final title = page.block!.firstWhere((e) => e.field == 'title');
    expect(title.hasCarriedValue, isFalse);
    expect(title.digest, digestOf('Ship it'));
  });

  test('a deleted Outcome keeps its content and gains a deleted date', () {
    final gone = _change('todos', 'o1', {'title': 'Ship it', 'user_id': 'u'},
        tombstone: _at(1700000100000));
    final page = layOutPage(key, [gone]);
    expect(page.frontmatter['title'], 'Ship it');
    expect(page.frontmatter['deleted'], '2023-11-14T22:15:00.000Z');
    expect(page.block!.any((e) => e.isTombstone), isTrue);
  });

  test('entities find their page', () {
    expect(pageOwning(planned), key);
    expect(pageOwning(link), key);
    expect(pageOwning(tag), const VaultPageKey(VaultPageKind.appOwned, 'tags'));
    expect(pageOwning(_change('time_logs', 'x', {'focus_session_id': 's1', 'task_id': 'o1'})),
        const VaultPageKey(VaultPageKind.session, 's1'));
    expect(pageOwning(_change('time_logs', 'x', {'task_id': 'o1'})), key);
  });

  group('pages the app keeps for itself', () {
    test('a Tag and a preference each go to one page of their own', () {
      expect(pageOwning(tag),
          const VaultPageKey(VaultPageKind.appOwned, 'tags'));
      expect(
          pageOwning(_change('user_preferences', 'p1', {'key': 'k', 'value': 'v'})),
          const VaultPageKey(VaultPageKind.appOwned, 'preferences'));
      expect(appOwnedPagePath('tags'), 'Jeeves/Tags.md');
      expect(appOwnedPagePath('preferences'), 'Jeeves/Preferences.md');
    });

    test('a Sprint goes to the page of the UTC day it started', () {
      VaultPageKey? at(Object? startedAt) => pageOwning(
          _change('sprints', 's1', {'started_at': startedAt, 'ended_at': null}));
      expect(at('2026-11-20T23:30:00.000Z'),
          const VaultPageKey(VaultPageKind.appOwned, 'sprints-2026-11-20'));
      expect(at('2026-11-21T00:10:00.000Z'),
          const VaultPageKey(VaultPageKind.appOwned, 'sprints-2026-11-21'));
      expect(at('2026-11-20T23:30:00.000-02:00'),
          const VaultPageKey(VaultPageKind.appOwned, 'sprints-2026-11-21'));
      expect(at('not a date'),
          const VaultPageKey(VaultPageKind.appOwned, 'sprints-undated'));
      expect(appOwnedPagePath('sprints-2026-11-20'), 'Jeeves/Sprints/2026-11-20.md');
      expect(appOwnedPagePath('sprints-undated'), 'Jeeves/Sprints/undated.md');
    });

    test('every value of such a page travels in the block', () {
      final page = layOutPage(
          const VaultPageKey(VaultPageKind.appOwned, 'tags'), [tag]);
      expect(page.frontmatter, {'id': 'tags'});
      expect(page.checklist, isEmpty);
      expect(page.block, isNotEmpty);
      expect(page.block!.every((entry) => entry.hasCarriedValue), isTrue);
    });
  });

  group('Projects', () {
    final house = _change('projects', 'p1', {'name': 'Move\nhouse'});
    final inHouse =
        _change('todos', 'o1', {'title': 'Pack', 'project_id': 'p1'});

    test('a Project goes to a page the app keeps, linked from its Outcomes',
        () {
      expect(pageOwning(house),
          const VaultPageKey(VaultPageKind.appOwned, 'projects'));
      expect(appOwnedPagePath('projects'), 'Jeeves/Projects.md');
      expect(linkedEntityRefs(inHouse), ['projects/p1']);
      expect(linkedEntityRefs(_change('todos', 'o2', {'project_id': null})),
          isEmpty);
    });

    test('an Outcome page names its Project on one line', () {
      final page = layOutPage(key, [inHouse, house]);
      expect(page.frontmatter['project'], 'Move house');
      // Not a field the page shows: the value itself travels in the block.
      final carried =
          page.block!.firstWhere((e) => e.field == 'project_id');
      expect(carried.carriedValue, 'p1');
    });

    test('an Outcome whose Project is not there names none', () {
      expect(layOutPage(key, [inHouse]).frontmatter,
          isNot(contains('project')));
    });

    test('Jeeves/Projects.md lists the names by name then id', () {
      final page = layOutPage(
          const VaultPageKey(VaultPageKind.appOwned, 'projects'), [
        _change('projects', 'p3', {'name': 'Allotment'}),
        _change('projects', 'p2', {'name': 'Village concert'}),
        house,
        _change('projects', 'p4', {'name': 'Gone'}, tombstone: _at(1)),
      ]);
      expect(
          page.notes,
          'Jeeves keeps this page so a new install can bring your data back. '
          'Edits here are not read.\n\n'
          '- Allotment\n- Move house\n- Village concert\n');
      expect(
          page.block!
              .where((entry) => !entry.isTombstone)
              .every((entry) => entry.hasCarriedValue),
          isTrue);
    });
  });

  group('a session sheet links to the Outcome page by its recorded name', () {
    const sessionKey = VaultPageKey(VaultPageKind.session, 's1');
    final session = _change('focus_sessions', 's1', {'started_at': '2026-11-17T09:00:00.000Z'});
    final row = _change('focus_session_tasks', 'r1',
        {'focus_session_id': 's1', 'task_id': 'o1', 'position': 0});
    Change record(Object? stem) =>
        _change('vault_outcome_page_names', 'o1', {'file_stem': stem});
    List<String> lines(List<Change> entities) => [
          for (final l in layOutPage(sessionKey, entities).checklist) l.text
        ];

    test('the line is a link to the recorded filename', () {
      expect(lines([session, row, record('call-sam')]), ['[[Outcomes/call-sam]]']);
    });

    test('without a record the line is the plain id', () {
      expect(lines([session, row]), ['o1']);
    });

    test('an unusable stem gives the plain id too', () {
      for (final stem in ['../x', 'a|b', '', '.hidden', 'a]b', 7]) {
        expect(lines([session, row, record(stem)]), ['o1'], reason: '$stem');
      }
    });

    test('entity order does not change the bytes', () {
      final a = renderPage(layOutPage(sessionKey, [session, row, record('call-sam')]));
      final b = renderPage(layOutPage(sessionKey, [record('call-sam'), row, session]));
      expect(a, b);
    });

    test('the record belongs on the Outcome page and is linked from the sheet', () {
      expect(pageOwning(record('call-sam')), key);
      expect(linkedEntityRefs(row), ['vault_outcome_page_names/o1']);
      expect(linkedEntityRefs(link), ['tags/t1']);
      expect(linkedEntityRefs(outcome), isEmpty);
    });
  });

  group('recordedOutcomePageStem', () {
    BlockEntry entry(Object? value, {String? digestFor, String id = 'o1'}) =>
        BlockEntry(
          collection: 'vault_outcome_page_names',
          entityId: id,
          field: 'file_stem',
          hlc: _at(1700000000000),
          digest: digestOf(digestFor ?? value),
          hasCarriedValue: true,
          carriedValue: value,
        );

    test('a carried entry gives the stem', () {
      expect(recordedOutcomePageStem([entry('call-sam')], 'o1'), 'call-sam');
    });

    test('the last entry wins', () {
      expect(recordedOutcomePageStem([entry('a'), entry('b')], 'o1'), 'b');
    });

    test('nothing usable gives null', () {
      expect(recordedOutcomePageStem(null, 'o1'), isNull);
      expect(recordedOutcomePageStem([], 'o1'), isNull);
      expect(recordedOutcomePageStem([entry('x', id: 'o2')], 'o1'), isNull);
      expect(
          recordedOutcomePageStem([entry('x', digestFor: 'y')], 'o1'), isNull);
      expect(recordedOutcomePageStem([entry(7)], 'o1'), isNull);
      expect(
          recordedOutcomePageStem([
            entry('x'),
            BlockEntry(
              collection: 'vault_outcome_page_names',
              entityId: 'o1',
              field: BlockEntry.tombstoneField,
              hlc: _at(1700000000001),
              digest: digestOf(null),
            ),
          ], 'o1'),
          isNull);
    });
  });

  group('isWindowsFileStem', () {
    test('accepts names Windows can hold', () {
      for (final stem in ['call-sam', 'console', 'Call Sam']) {
        expect(isWindowsFileStem(stem), isTrue, reason: stem);
      }
    });

    test('refuses characters and device names Windows cannot hold', () {
      for (final stem in [
        'a:b',
        'what?',
        'a\tb',
        'con',
        'NUL',
        'com1.x',
        'com0',
        'COM¹',
        'lpt³.x',
      ]) {
        expect(isWindowsFileStem(stem), isFalse, reason: stem);
      }
    });
  });

  group('starts_after', () {
    Change after(String earlier, String linkedAt) => _change(
            'outcome_starts_after', 'link-$earlier', {
          'outcome_id': 'o1',
          'starts_after_outcome_id': earlier,
          'linked_at': linkedAt,
          'user_id': 'u',
        });

    final links = [
      after('o3', '2026-12-02T00:00:00.000Z'),
      after('o2', '2026-12-01T00:00:00.000Z'),
    ];

    test('lists the links in the order they were made, with titles', () {
      final page = layOutPage(key, [outcome, ...links],
          titles: {'o2': 'Get quotes'});

      final text = renderPage(page);
      expect(
          text, contains('starts_after:\n  - o2 # Get quotes\n  - o3\n---\n'));
      expect(parsePage(text).frontmatter['starts_after'], ['o2', 'o3']);
      expect(
          renderPage(layOutPage(key, [...links.reversed, outcome],
              titles: {'o2': 'Get quotes'})),
          text);
    });

    test('a deleted link is not listed', () {
      final page = layOutPage(key, [
        outcome,
        _change('outcome_starts_after', 'gone',
            {'outcome_id': 'o1', 'starts_after_outcome_id': 'o9'},
            tombstone: _at(1700000000001)),
      ]);

      expect(page.frontmatter.containsKey('starts_after'), isFalse);
    });

    String framed(String frontmatter) =>
        '---\n$frontmatter\n---\n\n## Actions\n';

    test('an empty key reads as an empty list', () {
      for (final line in ['starts_after:', 'starts_after: []']) {
        expect(parsePage(framed(line)).frontmatter['starts_after'], isEmpty,
            reason: line);
      }
    });

    test('a comment is stripped from this key only', () {
      final read = parsePage(framed(
              'title: Fix # 3\nstarts_after:\n  - o2 # Get # quotes\n  - "o3"'))
          .frontmatter;

      expect(read['title'], 'Fix # 3');
      expect(read['starts_after'], ['o2', 'o3']);
    });

    test('a comment is stripped from a value written on one line', () {
      for (final line in [
        'starts_after: o2 # Get quotes',
        'starts_after: ["o2"] # Get quotes',
      ]) {
        final read = parsePage(framed(line)).frontmatter['starts_after'];

        expect(read, anyOf('o2', ['o2']), reason: line);
      }
    });
  });
}
