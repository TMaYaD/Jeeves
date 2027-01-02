/// The vault plugin, end to end, with two devices and a folder syncer.
///
/// Real stores, real DAOs, real merge and real files in temporary folders. The
/// only stand-in is the file syncer: [_copyVault] copies each page from one
/// device's folder over the other's, the way a general syncer would.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/project_placement.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/vault/page_codec.dart';
import 'package:jeeves/sync/vault/vault_health.dart';
import 'package:jeeves/sync/vault/vault_folder.dart';
import 'package:jeeves/sync/vault/vault_folder_io.dart';
import 'package:jeeves/sync/vault/vault_plugin.dart';

import '../host/host_harness.dart';

const String _userId = 'vault-user';
const String _outcomeId = '3f2d1c4e-5a6b-4c8d-9e0f-1a2b3c4d5e6f';
const String _stuckCapture = '6c5a4f71-8d9e-4fb0-a123-4d5e6f708192';

/// A Capture typed before #1597: in the domain store and never reported. The
/// DAO reports every insert, so it can no longer make one.
Future<void> _insertStuck(HostDevice device) => device.domain.customInsert(
      'INSERT INTO captures (id, title, user_id, created_at) '
      "VALUES (?, 'Buy milk', ?, '2026-01-01T10:00:00.000Z')",
      variables: [
        const Variable<String>(_stuckCapture),
        const Variable<String>(_userId),
      ],
    );

class _VaultDevice {
  _VaultDevice(this.device, this.directory, this.plugin);

  final HostDevice device;
  final Directory directory;
  final VaultPlugin plugin;

  VaultFolder get folder => DirectoryVaultFolder(directory);

  Future<String> outcomePath() async {
    final files = await folder.listMarkdownFiles('Outcomes');
    expect(files, hasLength(1), reason: '${device.label} has one Outcome page');
    return files.single;
  }

  Future<String> outcomePage() async => (await folder.read(await outcomePath()))!;

  Future<Map<String, Object?>?> todoRow() async {
    final rows = await device.domain.customSelect(
      'SELECT title, notes, due_date FROM todos WHERE id = ?',
      variables: [Variable<String>(_outcomeId)],
    ).get();
    return rows.isEmpty ? null : rows.single.data;
  }

  Future<int> actionCount() async => (await device.domain.customSelect(
          'SELECT COUNT(*) AS c FROM actions WHERE outcome_id = ?',
          variables: [Variable<String>(_outcomeId)]).getSingle())
      .read<int>('c');

  /// The ids of the Outcome's Actions, in order.
  Future<List<String>> actionIds() async => (await device.domain.customSelect(
        'SELECT id FROM actions WHERE outcome_id = ? ORDER BY id',
        variables: [Variable<String>(_outcomeId)],
      ).get())
          .map((row) => row.read<String>('id'))
          .toList();
}

Future<_VaultDevice> _open(String label, Directory root, {String? folderName}) async {
  final device = HostDevice.open(label);
  addTearDown(device.close);
  final host = await device.startHost();
  // Runs before `device.close` (teardowns run last-in, first-out): a delivery
  // still writing a page when the test ends must finish before the database
  // closes and the folder is removed.
  addTearDown(host.deliverAll);
  final directory = Directory('${root.path}/${folderName ?? label}')
    ..createSync(recursive: true);
  final plugin = VaultPlugin(folder: DirectoryVaultFolder(directory), sync: device.sync);
  await host.attach(plugin);
  return _VaultDevice(device, directory, plugin);
}

/// The next launch of [device], with the vault on: a new host and a new plugin
/// over the same stores and directory.
Future<_VaultDevice> _relaunch(HostDevice device, Directory directory) async {
  final host = await device.startHost();
  addTearDown(host.deliverAll);
  final plugin = VaultPlugin(folder: DirectoryVaultFolder(directory), sync: device.sync);
  await host.attach(plugin);
  await host.deliverAll();
  return _VaultDevice(device, directory, plugin);
}

/// The syncer: every page of [from] replaces the same path in [to].
Future<void> _copyVault(_VaultDevice from, _VaultDevice to) async {
  for (final subfolder in ['Outcomes', 'Sessions', 'Inbox', 'Jeeves']) {
    for (final path in await from.folder.listMarkdownFiles(subfolder)) {
      await to.folder.writeAtomically(path, (await from.folder.read(path))!);
    }
  }
}

Future<void> _settle(_VaultDevice a, _VaultDevice b) async {
  for (var round = 0; round < 2; round++) {
    await a.device.host!.deliverAll();
    await b.device.host!.deliverAll();
    await _copyVault(a, b);
    await b.plugin.rescan();
    await b.device.host!.deliverAll();
    await _copyVault(b, a);
    await a.plugin.rescan();
    await a.device.host!.deliverAll();
  }
}

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('vault-journey'));
  tearDown(() => root.deleteSync(recursive: true));

  test('an Outcome written on one device appears as a page and reaches the other',
      () async {
    final a = await _open('a', root);
    final b = await _open('b', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Ship the vault', userId: _userId);
    await _settle(a, b);

    final page = await a.outcomePage();
    expect(page, contains('title: Ship the vault'));
    expect(page, contains('## Actions'));
    expect((await b.todoRow())?['title'], 'Ship the vault');
    expect(await b.outcomePage(), page,
        reason: 'two devices in one state write the same bytes');
  });

  group('a Capture typed before #1597 and never reported', () {
    const page = 'Inbox/$_stuckCapture.md';

    test('has a page when the vault is turned on after the update', () async {
      final device = HostDevice.open('a');
      addTearDown(device.close);
      await (await device.startHost()).ensureMergeStateSeeded();
      await _insertStuck(device);

      final a = await _relaunch(
          device, Directory('${root.path}/a')..createSync(recursive: true));

      expect(await a.folder.read(page), contains('Buy milk'));
      final b = await _open('b', root);
      await _copyVault(a, b);
      await b.plugin.rescan();
      await b.device.host!.deliverAll();
      final inbox = await b.device.domain.captureDao.watchInbox().first;
      expect([for (final capture in inbox) capture.title], ['Buy milk']);
    });

    test('has a page when the vault was on before the update', () async {
      final a = await _open('a', root);
      await _insertStuck(a.device);
      await a.device.host!.detach(a.plugin.id);
      expect(await a.folder.listMarkdownFiles('Inbox'), isEmpty);

      await _relaunch(a.device, a.directory);

      expect(await a.folder.read(page), contains('Buy milk'));
    });
  });

  test('different fields edited on two devices both survive', () async {
    final a = await _open('a', root);
    final b = await _open('b', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
    await _settle(a, b);

    a.device.wall.advance();
    await a.device.domain.todoDao.updateFields(_outcomeId, title: 'Plan v2');
    b.device.wall.advance();
    await b.device.domain.todoDao.updateFields(_outcomeId, notes: 'remember this');
    await _settle(a, b);

    for (final device in [a, b]) {
      final row = await device.todoRow();
      expect(row?['title'], 'Plan v2', reason: device.device.label);
      expect(row?['notes'], 'remember this', reason: device.device.label);
    }
    expect(await a.outcomePage(), await b.outcomePage());
  });

  test('a page edited by hand shows the edit in the app and on the other device',
      () async {
    final a = await _open('a', root);
    final b = await _open('b', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Old title', userId: _userId);
    await _settle(a, b);

    final path = await a.outcomePath();
    final edited =
        (await a.outcomePage()).replaceFirst('title: Old title', 'title: New title');
    await a.folder.writeAtomically(path, edited);
    a.device.wall.advance(5000);
    await a.plugin.rescan();
    await _settle(a, b);

    expect((await a.todoRow())?['title'], 'New title');
    expect((await b.todoRow())?['title'], 'New title');
  });

  test('a ticked and an added checklist line become Actions', () async {
    final a = await _open('a', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Checklist', userId: _userId);
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    final path = await a.outcomePath();
    final edited =
        (await a.outcomePage()).replaceFirst('## Actions\n', '## Actions\n- [ ] call Sam\n');
    await a.folder.writeAtomically(path, edited);
    a.device.wall.advance(5000);
    await a.plugin.rescan();

    expect(await a.actionCount(), 1);
    expect(await a.outcomePage(), contains('- [ ] call Sam'));
  });

  test('a deleted Outcome stays deleted when the other device\'s stale page arrives',
      () async {
    final a = await _open('a', root);
    final b = await _open('b', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Doomed', userId: _userId);
    await _settle(a, b);
    final stalePath = await b.outcomePath();
    final stalePage = await b.outcomePage();

    a.device.wall.advance(5000);
    await a.device.domain.todoDao.deleteOutcome(_outcomeId);
    await a.device.host!.deliverAll();
    expect(await a.todoRow(), isNull);
    expect(await a.outcomePage(), contains('deleted:'));

    // The syncer brings the stale page back to A.
    await a.folder.writeAtomically(stalePath, stalePage);
    await a.plugin.rescan();
    await a.device.host!.deliverAll();

    expect(await a.todoRow(), isNull, reason: 'the stale copy did not revive it');
    expect(await a.outcomePage(), contains('deleted:'));
  });

  test('an Outcome deleted on one device and edited on the other is deleted on '
      'both pages', () async {
    final a = await _open('a', root);
    final b = await _open('b', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Doomed', userId: _userId);
    await _settle(a, b);

    a.device.wall.advance(5000);
    await a.device.domain.todoDao.deleteOutcome(_outcomeId);
    b.device.wall.advance(10000);
    await b.device.domain.todoDao
        .updateFields(_outcomeId, notes: 'remember this');
    await _settle(a, b);

    expect(await a.todoRow(), isNull);
    expect(await b.todoRow(), isNull);
    final page = await a.outcomePage();
    expect(await b.outcomePage(), page);
    expect(page, contains('deleted:'));
    expect(page, contains('remember this'));
  });

  test('two FocusSessions on the same day produce two sheets', () async {
    final a = await _open('a', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
    final morning = await a.device.domain.focusSessionDao.openSession(
      userId: _userId,
      taskIds: [_outcomeId],
      now: DateTime.utc(2026, 11, 17, 9),
    );
    await a.device.domain.focusSessionDao
        .closeSession(sessionId: morning, now: DateTime.utc(2026, 11, 17, 10));
    final afternoon = await a.device.domain.focusSessionDao.openSession(
      userId: _userId,
      taskIds: [_outcomeId],
      now: DateTime.utc(2026, 11, 17, 14),
    );
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    final sheets = await a.folder.listMarkdownFiles('Sessions');
    expect(sheets, hasLength(2), reason: 'one sheet per session');
    for (final sheet in sheets) {
      expect(sheet.split('/').last, startsWith('2026-11-17-'),
          reason: 'the sheet is named for the day the session started');
    }
    final ids = <String>{};
    for (final sheet in sheets) {
      ids.add(parsePage((await a.folder.read(sheet))!).frontmatter['id']! as String);
    }
    expect(ids, {morning, afternoon});
  });

  test('a session sheet edited by hand is not applied, and is written back',
      () async {
    final a = await _open('a', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
    final session = await a.device.domain.focusSessionDao.openSession(
      userId: _userId,
      taskIds: [_outcomeId],
      now: DateTime.utc(2026, 11, 17, 9),
    );
    await a.device.domain.focusSessionDao
        .closeSession(sessionId: session, now: DateTime.utc(2026, 11, 17, 10));
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    final sheets = await a.folder.listMarkdownFiles('Sessions');
    expect(sheets, hasLength(1));
    final path = sheets.single;
    final original = (await a.folder.read(path))!;

    // A sheet is read only: a hand edit to it is not applied, and the next
    // write puts the sheet back as it was.
    final edited = original.replaceFirst(
        RegExp(r'^started: .*$', multiLine: true), 'started: 2026-11-17T11:00:00.000Z');
    expect(edited, isNot(original),
        reason: 'the sheet carries the time the session started');
    await a.folder.writeAtomically(path, edited);
    a.device.wall.advance(5000);
    await a.plugin.rescan();

    expect(await a.folder.read(path), original,
        reason: 'the hand edit is not applied, and the sheet is written back');
  });

  test('a carried value changed inside the block is not taken, and is put back',
      () async {
    final a = await _open('a', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
    final session = await a.device.domain.focusSessionDao.openSession(
      userId: _userId,
      taskIds: [_outcomeId],
      now: DateTime.utc(2026, 11, 17, 9),
    );
    await a.device.domain.focusSessionDao
        .closeSession(sessionId: session, now: DateTime.utc(2026, 11, 17, 10));
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    final path = (await a.folder.listMarkdownFiles('Sessions')).single;
    final original = (await a.folder.read(path))!;
    final page = parsePage(original);
    final entries = page.block!;
    final target = entries.firstWhere(
        (e) => e.hasCarriedValue && e.carriedValue is String && !e.isTombstone);
    final before = (await a.device.host!.mergedEntity(
            target.collection, target.entityId))
        .fields[target.field]!
        .value;

    // The value is changed inside the block; its digest and clock are not.
    final tampered = renderPage(PageModel(
      frontmatter: page.frontmatter,
      notes: page.notes,
      checklist: page.checklist,
      block: [
        for (final e in entries)
          if (identical(e, target))
            BlockEntry(
              collection: e.collection,
              entityId: e.entityId,
              field: e.field,
              hlc: e.hlc,
              digest: e.digest,
              hasCarriedValue: true,
              carriedValue: '${e.carriedValue}-tampered',
            )
          else
            e,
      ],
    ));
    expect(tampered, isNot(original));
    await a.folder.writeAtomically(path, tampered);
    a.device.wall.advance(5000);
    await a.plugin.rescan();

    final after = (await a.device.host!.mergedEntity(
            target.collection, target.entityId))
        .fields[target.field]!
        .value;
    expect(after, before,
        reason: 'a value that is not what the clock stamped is not taken');
    expect(await a.folder.read(path), original,
        reason: 'the next write puts the sheet back');
  });

  test('a Label typed into a page becomes a Tag and a link', () async {
    final a = await _open('a', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    final path = await a.outcomePath();
    final edited =
        (await a.outcomePage()).replaceFirst('---\n', '---\nlabels: ["Home"]\n');
    await a.folder.writeAtomically(path, edited);
    a.device.wall.advance(5000);
    await a.plugin.rescan();

    final tags = await a.device.domain.customSelect(
      'SELECT name FROM tags WHERE type = ?',
      variables: [Variable<String>(labelTagType)],
    ).get();
    expect(tags.map((row) => row.read<String>('name')).toList(), ['Home']);
    expect(await _linkCount(a, _outcomeId), 1);
    expect(await a.outcomePage(), contains('labels: ["Home"]'));
  });

  test('a Label taken off a page stops being a link', () async {
    final a = await _open('a', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
    final tagId =
        await a.device.domain.tagDao.findOrCreateTag('Home', 'label', _userId);
    await a.device.domain.tagDao.assignTag(_outcomeId, tagId, _userId);
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    final path = await a.outcomePath();
    expect(await a.outcomePage(), contains('labels: ["Home"]'));
    final edited =
        (await a.outcomePage()).replaceFirst('labels: ["Home"]\n', '');
    await a.folder.writeAtomically(path, edited);
    a.device.wall.advance(5000);
    await a.plugin.rescan();

    expect(await _linkCount(a, _outcomeId), 0);
    expect(await a.outcomePage(), isNot(contains('labels:')));
  });

  test('a stored-type Label taken off a page stops being a link', () async {
    final a = await _open('a', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
    final tagId = await a.device.domain.tagDao
        .findOrCreateTag('Home', labelTagType, _userId);
    await a.device.domain.tagDao.assignTag(_outcomeId, tagId, _userId);
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    final path = await a.outcomePath();
    expect(await a.outcomePage(), contains('labels: ["Home"]'));
    final edited =
        (await a.outcomePage()).replaceFirst('labels: ["Home"]\n', '');
    await a.folder.writeAtomically(path, edited);
    a.device.wall.advance(5000);
    await a.plugin.rescan();

    expect(await _linkCount(a, _outcomeId), 0);
  });

  test('the Area typed into a page becomes a link', () async {
    final a = await _open('a', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    final path = await a.outcomePath();
    final edited =
        (await a.outcomePage()).replaceFirst('---\n', '---\narea: Studio\n');
    await a.folder.writeAtomically(path, edited);
    a.device.wall.advance(5000);
    await a.plugin.rescan();

    final tags = await a.device.domain.customSelect(
      'SELECT name FROM tags WHERE type = ?',
      variables: [Variable<String>('area')],
    ).get();
    expect(tags.map((row) => row.read<String>('name')).toList(), ['Studio']);
    expect(await _linkCount(a, _outcomeId), 1);
    expect(await a.outcomePage(), contains('area: Studio'));
  });

  test('unticked lines reordered become the planned queue', () async {
    final a = await _open('a', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
    await a.device.domain.actionDao.addPlannedAction(
      _outcomeId,
      'first',
      now: DateTime.utc(2026, 11, 17, 8),
    );
    await a.device.domain.actionDao.addPlannedAction(
      _outcomeId,
      'second',
      now: DateTime.utc(2026, 11, 17, 8),
    );
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    final path = await a.outcomePath();
    final page = await a.outcomePage();
    expect(page, contains('- [ ] first\n- [ ] second'));
    await a.folder.writeAtomically(
      path,
      page.replaceFirst('- [ ] first\n- [ ] second', '- [ ] second\n- [ ] first'),
    );
    a.device.wall.advance(5000);
    await a.plugin.rescan();

    final rows = await a.device.domain.customSelect(
      'SELECT text FROM actions WHERE outcome_id = ? AND role = ? '
      'ORDER BY position',
      variables: [Variable<String>(_outcomeId), Variable<String>('planned')],
    ).get();
    expect(
        rows.map((row) => row.read<String>('text')).toList(), ['second', 'first']);
    expect(await a.outcomePage(), contains('- [ ] second\n- [ ] first'));
  });

  test('a line that is retitled and moved is one Action removed and one added',
      () async {
    final a = await _open('a', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
    await a.device.domain.actionDao.addPlannedAction(
      _outcomeId,
      'first',
      now: DateTime.utc(2026, 11, 17, 8),
    );
    await a.device.domain.actionDao.addPlannedAction(
      _outcomeId,
      'second',
      now: DateTime.utc(2026, 11, 17, 8),
    );
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    final path = await a.outcomePath();
    final page = await a.outcomePage();
    expect(page, contains('- [ ] first\n- [ ] second'));
    final before = await a.device.domain.customSelect(
      'SELECT id, text FROM actions WHERE outcome_id = ? ORDER BY position',
      variables: [Variable<String>(_outcomeId)],
    ).get();
    final firstId = before
        .firstWhere((row) => row.read<String>('text') == 'first')
        .read<String>('id');

    // "first" is retitled and moved below "second". A line that is both is one
    // Action removed and one added: the text no longer names the Action, and
    // the line no longer sits where it was.
    await a.folder.writeAtomically(
      path,
      page.replaceFirst(
          '- [ ] first\n- [ ] second', '- [ ] second\n- [ ] FIRST'),
    );
    a.device.wall.advance(5000);
    await a.plugin.rescan();

    final after = await a.device.domain.customSelect(
      'SELECT id, text FROM actions WHERE outcome_id = ? ORDER BY position',
      variables: [Variable<String>(_outcomeId)],
    ).get();
    expect(after.map((row) => row.read<String>('text')).toList(),
        ['second', 'FIRST']);
    expect(after.map((row) => row.read<String>('id')), isNot(contains(firstId)),
        reason: 'the Action that was there is removed');
    expect(after.map((row) => row.read<String>('id')).toSet(), hasLength(2));
  });

  test("a Capture's clarification typed by hand reaches the app", () async {    final a = await _open('a', root);
    await a.device.domain.captureDao.insertCapture(
      CapturesCompanion(
        id: const Value('capture-1'),
        title: const Value('An idea'),
        notes: const Value('the body'),
        captureSource: const Value('manual'),
        createdAt: Value(DateTime.utc(2026, 11, 17, 8)),
        updatedAt: Value(DateTime.utc(2026, 11, 17, 8)),
        userId: const Value(_userId),
      ),
    );
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    final sheets = await a.folder.listMarkdownFiles('Inbox');
    expect(sheets, hasLength(1));
    final path = sheets.single;
    final edited = (await a.folder.read(path))!.replaceFirst(
          '---\n',
          '---\nclarified_at: 2026-11-17T09:00:00.000Z\n',
        );
    await a.folder.writeAtomically(path, edited);
    a.device.wall.advance(5000);
    await a.plugin.rescan();

    final capture = await a.device.domain.captureDao.getCapture('capture-1');
    expect(capture?.clarifiedAt, DateTime.utc(2026, 11, 17, 9));
    expect(await a.folder.read(path),
        contains('clarified_at: 2026-11-17T09:00:00.000Z'));
  });

  test("a Capture's body edited by hand is not read back, and is written back",
      () async {
    final a = await _open('a', root);
    await a.device.domain.captureDao.insertCapture(
      CapturesCompanion(
        id: const Value('capture-1'),
        title: const Value('An idea'),
        notes: const Value('the body'),
        captureSource: const Value('manual'),
        createdAt: Value(DateTime.utc(2026, 11, 17, 8)),
        updatedAt: Value(DateTime.utc(2026, 11, 17, 8)),
        userId: const Value(_userId),
      ),
    );
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    final pages = await a.folder.listMarkdownFiles('Inbox');
    expect(pages, hasLength(1));
    final path = pages.single;
    final original = (await a.folder.read(path))!;
    expect(original, contains('the body'));

    // The body of a Capture is written once and never read back: a hand edit
    // to it is not what the Capture says, and the page is written as it was.
    final edited = original.replaceFirst('the body', 'a body written by hand');
    expect(edited, isNot(original));
    await a.folder.writeAtomically(path, edited);
    a.device.wall.advance(5000);
    await a.plugin.rescan();

    final capture = await a.device.domain.captureDao.getCapture('capture-1');
    expect(capture?.notes, 'the body',
        reason: 'the body is not read back');
    expect(await a.folder.read(path), original,
        reason: 'the page is written back as it was');
  });

  test('a page whose block was deleted still shows the hand edit', () async {
    final a = await _open('a', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Old title', userId: _userId);
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    final path = await a.outcomePath();
    final edited = (await a.outcomePage())
        .replaceFirst('title: Old title', 'title: New title')
        .replaceFirst(RegExp(r'<!-- jeeves-sync 1[\s\S]*'), '');
    await a.folder.writeAtomically(path, edited);
    a.device.wall.advance(5000);
    await a.plugin.rescan();

    expect((await a.todoRow())?['title'], 'New title');
  });

  test('a file with no id is left alone', () async {
    final a = await _open('a', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    const path = 'Outcomes/notes.md';
    const text = '---\ntitle: Notes\n---\n\n## Actions\n';
    await a.folder.writeAtomically(path, text);

    await a.plugin.rescan();
    expect(await a.folder.read(path), text);
  });

  test('a page that does not parse is not overwritten', () async {
    final a = await _open('a', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    const path = 'Outcomes/broken.md';
    const text = '---\nid: broken\n---\nno heading here\n';
    await a.folder.writeAtomically(path, text);

    await a.plugin.rescan();
    expect(await a.folder.read(path), text);
  });

  test('two files with the same id collapse to one', () async {
    final a = await _open('a', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    final path = await a.outcomePath();
    final page = await a.outcomePage();
    const copy = 'Outcomes/zzz-copy.md';
    await a.folder.writeAtomically(copy, page);

    await a.plugin.rescan();
    expect(await a.folder.read(copy), isNull,
        reason: 'the copy with the larger path is removed');
    expect(await a.folder.read(path), page);
  });

  test('a hand edit with a mangled block shows the edit', () async {
    final a = await _open('a', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Old title', userId: _userId);
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    final path = await a.outcomePath();
    // The machine block is damaged: what is left of it cannot be read.
    final mangled = (await a.outcomePage())
        .replaceFirst('title: Old title', 'title: New title')
        .replaceFirst(
          RegExp(
              r'(Written by Jeeves\. Leave this block alone\.\n)[A-Za-z0-9+/=\n]*(-->)'),
          r'$1bm90IGJhc2U2NCE=$2',
        );
    expect(parsePage(mangled).block, isNull,
        reason: 'the block cannot be read');
    await a.folder.writeAtomically(path, mangled);
    a.device.wall.advance(5000);
    await a.plugin.rescan();

    expect((await a.todoRow())?['title'], 'New title');
    expect(await a.outcomePage(), contains('title: New title'));
  });

  test('a stale copy does not roll back a newer value', () async {
    final a = await _open('a', root);
    final b = await _open('b', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Old title', userId: _userId);
    await _settle(a, b);

    // The other device keeps a copy of the page as it was.
    final stalePath = await b.outcomePath();
    final stalePage = await b.outcomePage();

    // This device renames the Outcome.
    a.device.wall.advance();
    await a.device.domain.todoDao.updateFields(_outcomeId, title: 'New title');
    await a.device.host!.deliverAll();
    await a.plugin.rescan();
    expect((await a.todoRow())?['title'], 'New title');

    // The syncer brings the older copy over the newer page.
    await a.folder.writeAtomically(stalePath, stalePage);
    await a.plugin.rescan();
    await a.device.host!.deliverAll();

    expect((await a.todoRow())?['title'], 'New title',
        reason: 'the older copy did not roll the title back');
    expect(await a.outcomePage(), contains('title: New title'));
  });

  test('a missing page file deletes nothing', () async {
    final a = await _open('a', root);
    final b = await _open('b', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Doomed', userId: _userId);
    await _settle(a, b);

    // The page is not in the folder any more: a syncer dropped it, or a person
    // deleted it. A file that is not there is not a deletion.
    await a.folder.remove(await a.outcomePath());
    await a.plugin.rescan();

    expect(await a.todoRow(), isNotNull,
        reason: 'a missing file is not a deletion');
    expect((await b.todoRow())?['title'], 'Doomed',
        reason: 'the other device still holds the Outcome');
  });

  test('a deletion stays deleted on both devices', () async {
    final a = await _open('a', root);
    final b = await _open('b', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Doomed', userId: _userId);
    await _settle(a, b);
    final stalePath = await b.outcomePath();
    final stalePage = await b.outcomePage();

    a.device.wall.advance(5000);
    await a.device.domain.todoDao.deleteOutcome(_outcomeId);
    await a.device.host!.deliverAll();
    await a.plugin.rescan();
    expect(await a.todoRow(), isNull);
    expect(await a.outcomePage(), contains('deleted:'));

    // The syncer brings the deletion to the other device.
    await _copyVault(a, b);
    await b.plugin.rescan();
    await b.device.host!.deliverAll();
    expect(await b.todoRow(), isNull,
        reason: 'the deletion reached the other device');
    expect(await b.outcomePage(), contains('deleted:'));

    // And the other device's older copy does not bring it back.
    await a.folder.writeAtomically(stalePath, stalePage);
    await a.plugin.rescan();
    await a.device.host!.deliverAll();
    expect(await a.todoRow(), isNull,
        reason: 'the older copy did not revive it');
  });

  test('a line added by hand becomes one Action on both devices', () async {
    final a = await _open('a', root);
    final b = await _open('b', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
    await _settle(a, b);

    // A person types a line into the page.
    final path = await a.outcomePath();
    await a.folder.writeAtomically(
      path,
      (await a.outcomePage())
          .replaceFirst('## Actions\n', '## Actions\n- [ ] call Sam\n'),
    );
    a.device.wall.advance(5000);
    await a.plugin.rescan();
    expect(await a.actionCount(), 1);

    // The syncer brings the page to the other device.
    await _copyVault(a, b);
    await b.plugin.rescan();
    await b.device.host!.deliverAll();
    expect(await b.actionCount(), 1,
        reason: 'the line is one Action, not one per device');
    expect(await b.actionIds(), await a.actionIds(),
        reason: 'both devices hold the same Action');

    await _settle(a, b);
    expect(await a.outcomePage(), await b.outcomePage(),
        reason: 'two devices in one state write the same bytes');
  });

  test('a page that arrives as a conflict copy is taken, and folded away',
      () async {
    final a = await _open('a', root);
    final b = await _open('b', root);
    await a.device.domain.todoDao
        .insertOutcome(id: _outcomeId, title: 'Old title', userId: _userId);
    await _settle(a, b);

    // This device renames the Outcome.
    a.device.wall.advance();
    await a.device.domain.todoDao.updateFields(_outcomeId, title: 'New title');
    await a.device.host!.deliverAll();
    await a.plugin.rescan();

    // The syncer cannot merge the two versions of the page, so it keeps both:
    // the copy arrives under a second name.
    await b.folder.writeAtomically('Outcomes/zz-conflict.md', await a.outcomePage());

    await b.plugin.rescan();
    await b.device.host!.deliverAll();

    expect((await b.todoRow())?['title'], 'New title');
    expect(await b.folder.listMarkdownFiles('Outcomes'), hasLength(1),
        reason: 'two copies of one page collapse to one');
    expect(await b.outcomePage(), contains('title: New title'));
  });

  group('pages the app keeps for itself', () {
    Future<String> readPage(_VaultDevice device, String path) async =>
        (await device.folder.read(path))!;

    test('a preference set on one device reaches the other', () async {
      final a = await _open('a', root);
      final b = await _open('b', root);
      await a.device.domain.userPreferencesDao
          .set(_userId, 'clarify_mode', '"nToM"');
      await _settle(a, b);

      expect(await b.device.domain.userPreferencesDao.get(_userId, 'clarify_mode'),
          '"nToM"');
      expect(await readPage(b, 'Jeeves/Preferences.md'),
          await readPage(a, 'Jeeves/Preferences.md'),
          reason: 'two devices in one state write the same bytes');
    });

    test('a Tag no page names reaches the other device', () async {
      final a = await _open('a', root);
      final b = await _open('b', root);
      await a.device.domain.tagDao.findOrCreateTag('Errands', 'area', _userId);
      await _settle(a, b);

      final rows = await b.device.domain
          .customSelect('SELECT name, type FROM tags')
          .get();
      expect(rows.map((row) => (row.read<String>('name'), row.read<String>('type'))),
          [('Errands', 'area')]);
      expect(await readPage(b, 'Jeeves/Tags.md'), await readPage(a, 'Jeeves/Tags.md'));
    });

    test('Sprints on two days produce two day sheets, and reach the other device',
        () async {
      final a = await _open('a', root);
      final b = await _open('b', root);
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
      final dao = a.device.domain.sprintDao;
      await dao.startSprint(
          taskId: _outcomeId,
          userId: _userId,
          plannedDurationMinutes: 25,
          now: DateTime.utc(2026, 11, 20, 9));
      await dao.endRunningSprint(userId: _userId, now: DateTime.utc(2026, 11, 20, 9, 25));
      await dao.startSprint(
          taskId: _outcomeId,
          userId: _userId,
          plannedDurationMinutes: 50,
          now: DateTime.utc(2026, 11, 21, 9));
      await dao.endRunningSprint(userId: _userId, now: DateTime.utc(2026, 11, 21, 9, 50));
      await _settle(a, b);

      expect(await a.folder.listMarkdownFiles('Jeeves'), containsAll([
        'Jeeves/Sprints/2026-11-20.md',
        'Jeeves/Sprints/2026-11-21.md',
      ]));
      final rows = await b.device.domain.customSelect(
          'SELECT started_at, ended_at, planned_duration_minutes, action_id '
          'FROM sprints ORDER BY started_at').get();
      expect(rows.map((row) => row.read<int>('planned_duration_minutes')), [25, 50]);
      expect(rows.map((row) => row.read<String>('started_at')),
          ['2026-11-20T09:00:00.000Z', '2026-11-21T09:00:00.000Z']);
      expect(rows.map((row) => row.read<String>('ended_at')),
          ['2026-11-20T09:25:00.000Z', '2026-11-21T09:50:00.000Z']);
      expect(rows.every((row) => row.read<String?>('action_id') != null), isTrue);
      for (final path in ['Jeeves/Sprints/2026-11-20.md', 'Jeeves/Sprints/2026-11-21.md']) {
        expect(await readPage(b, path), await readPage(a, path));
      }
    });

    test('a reinstall on the same folder brings back Sprints, preferences and Tags',
        () async {
      final a = await _open('a', root);
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeId, title: 'Plan', userId: _userId);
      await a.device.domain.userPreferencesDao
          .set(_userId, 'clarify_mode', '"nToM"');
      await a.device.domain.tagDao.findOrCreateTag('Errands', 'area', _userId);
      await a.device.domain.sprintDao.startSprint(
          taskId: _outcomeId,
          userId: _userId,
          plannedDurationMinutes: 25,
          now: DateTime.utc(2026, 11, 20, 9));
      await a.device.domain.sprintDao
          .endRunningSprint(userId: _userId, now: DateTime.utc(2026, 11, 20, 9, 25));
      await a.device.host!.deliverAll();
      await a.plugin.rescan();
      final before = {
        for (final path in await a.folder.listMarkdownFiles('Jeeves'))
          path: await readPage(a, path),
      };
      expect(before.keys, containsAll([
        'Jeeves/Preferences.md',
        'Jeeves/Tags.md',
        'Jeeves/Sprints/2026-11-20.md',
      ]));

      // A reinstall: new stores, the same folder.
      final reinstalled = await _open('a2', root, folderName: 'a');
      await reinstalled.device.host!.deliverAll();
      await reinstalled.plugin.rescan();
      await reinstalled.device.host!.deliverAll();

      final domain = reinstalled.device.domain;
      expect(await domain.userPreferencesDao.get(_userId, 'clarify_mode'), '"nToM"');
      expect(
          (await domain.customSelect('SELECT name, type FROM tags').get())
              .map((row) => row.read<String>('name')),
          contains('Errands'));
      final sprints = await domain.customSelect(
          'SELECT action_id, started_at, ended_at, planned_duration_minutes '
          'FROM sprints').get();
      expect(sprints, hasLength(1));
      expect(sprints.single.read<String>('started_at'), '2026-11-20T09:00:00.000Z');
      expect(sprints.single.read<String>('ended_at'), '2026-11-20T09:25:00.000Z');
      expect(sprints.single.read<int>('planned_duration_minutes'), 25);
      expect(sprints.single.read<String?>('action_id'), isNotNull);
      for (final entry in before.entries) {
        expect(await readPage(reinstalled, entry.key), entry.value,
            reason: '${entry.key} is unchanged by the reinstall');
      }
    });

    test('a page Jeeves keeps for itself is not read when edited by hand, '
        'and is written back', () async {
      final a = await _open('a', root);
      await a.device.domain.userPreferencesDao
          .set(_userId, 'clarify_mode', '"nToM"');
      await a.device.host!.deliverAll();
      await a.plugin.rescan();

      final original = await readPage(a, 'Jeeves/Preferences.md');
      final edited = original.replaceFirst('Edits here are not read.', 'I was here.');
      expect(edited, isNot(original));
      await a.folder.writeAtomically('Jeeves/Preferences.md', edited);
      a.device.wall.advance(5000);
      await a.plugin.rescan();

      expect(await readPage(a, 'Jeeves/Preferences.md'), original);
      expect(await a.device.domain.userPreferencesDao.get(_userId, 'clarify_mode'),
          '"nToM"');
    });
  });

  group('Starts after', () {
    const vanId = '8a1b2c3d-4e5f-6a7b-8c9d-0e1f2a3b4c5d';

    Future<String> pageOf(_VaultDevice device, String outcomeId) async {
      for (final path in await device.folder.listMarkdownFiles('Outcomes')) {
        final text = (await device.folder.read(path))!;
        if (parsePage(text).frontmatter['id'] == outcomeId) return text;
      }
      throw StateError('no page for $outcomeId');
    }

    /// Two devices with "Pack" and "Book the van" in Move house, and "Pack"
    /// starting after "Book the van".
    Future<({_VaultDevice a, _VaultDevice b, String house})> linked() async {
      final a = await _open('a', root);
      final b = await _open('b', root);
      final domain = a.device.domain;
      await domain.todoDao
          .insertOutcome(id: _outcomeId, title: 'Pack', userId: _userId);
      await domain.todoDao
          .insertOutcome(id: vanId, title: 'Book the van', userId: _userId);
      final house = (await domain.projectDao.putOutcomeInNewProject(
              outcomeId: _outcomeId, name: 'Move house', userId: _userId)
          as Placed)
          .change
          .madeProjectId!;
      await domain.projectDao
          .putOutcomeInProject(outcomeId: vanId, projectId: house);
      await domain.startsAfterDao
          .changeLinks(outcomeId: _outcomeId, add: [vanId]);
      await _settle(a, b);
      return (a: a, b: b, house: house);
    }

    Future<int> linkCount(_VaultDevice device) async =>
        (await device.device.domain
                .select(device.device.domain.outcomeStartsAfter)
                .get())
            .length;

    test('the link is on the later page and reaches a second device', () async {
      final (:a, :b, house: _) = await linked();

      final page = await pageOf(a, _outcomeId);
      expect(page, contains('starts_after:\n  - $vanId # Book the van\n'));
      expect(await pageOf(a, vanId), isNot(contains('starts_after:')));
      expect(await pageOf(b, _outcomeId), page);
      expect(await linkCount(b), 1);
    });

    test('a new title rewrites the page that shows it', () async {
      final (:a, :b, house: _) = await linked();

      a.device.wall.advance();
      await a.device.domain.todoDao
          .updateFields(vanId, title: 'Book a lorry');
      await _settle(a, b);

      for (final device in [a, b]) {
        expect(await pageOf(device, _outcomeId),
            contains('  - $vanId # Book a lorry\n'));
      }
    });

    /// Rewrites the later page's list by hand, and rescans.
    Future<VaultHealth> edit(_VaultDevice device, String list) async {
      final page = await pageOf(device, _outcomeId);
      final edited = page.replaceFirst(
          'starts_after:\n  - $vanId # Book the van\n', list);
      expect(edited, isNot(page));
      for (final path in await device.folder.listMarkdownFiles('Outcomes')) {
        if (await device.folder.read(path) == page) {
          await device.folder.writeAtomically(path, edited);
        }
      }
      device.device.wall.advance(5000);
      final health = device.plugin.health.first;
      await device.plugin.rescan();
      await device.device.host!.deliverAll();
      return health;
    }

    const kept = 'starts_after:\n  - $vanId # Book the van\n';

    for (final (name, list) in [
      ('removing the only id', 'starts_after:\n'),
      ('an empty list', 'starts_after: []\n'),
    ]) {
      test('$name removes the link on both devices', () async {
        final (:a, :b, house: _) = await linked();

        await edit(a, list);
        await _settle(a, b);

        expect(await linkCount(a), 0);
        expect(await linkCount(b), 0);
        expect(await pageOf(b, _outcomeId), isNot(contains('starts_after')));
      });
    }

    test('a page with no starts_after key keeps the link and gets the line back',
        () async {
      final (:a, b: _, house: _) = await linked();

      await edit(a, '');

      expect(await linkCount(a), 1);
      expect(await pageOf(a, _outcomeId), contains(kept));
    });

    test('an id added by hand makes a link', () async {
      final (:a, :b, house: _) = await linked();
      await a.device.domain.startsAfterDao
          .changeLinks(outcomeId: _outcomeId, remove: [vanId]);
      await a.device.domain.startsAfterDao
          .changeLinks(outcomeId: _outcomeId, add: [vanId]);
      await a.device.domain.todoDao
          .insertOutcome(id: 'quotes', title: 'Get quotes', userId: _userId);
      final house = (await a.device.domain.todoDao.getTodo(vanId))!.projectId!;
      await a.device.domain.projectDao
          .putOutcomeInProject(outcomeId: 'quotes', projectId: house);
      await _settle(a, b);

      await edit(a, '$kept  - quotes\n');
      await _settle(a, b);

      expect(await linkCount(a), 2);
      expect(await linkCount(b), 2);
      expect(await pageOf(b, _outcomeId), contains('  - quotes # Get quotes\n'));
    });

    test('an id that cannot be a link changes nothing and is counted',
        () async {
      final (:a, :b, house: _) = await linked();
      final domain = a.device.domain;
      // The van page's own link would close a loop.
      for (final (id, title) in [
        ('gone', 'Gone'),
        ('elsewhere', 'Elsewhere'),
      ]) {
        await domain.todoDao
            .insertOutcome(id: id, title: title, userId: _userId);
      }
      final house = (await domain.todoDao.getTodo(vanId))!.projectId!;
      await domain.projectDao
          .putOutcomeInProject(outcomeId: 'gone', projectId: house);
      await domain.todoDao.deleteOutcome('gone');
      await domain.projectDao.putOutcomeInNewProject(
          outcomeId: 'elsewhere', name: 'Concert', userId: _userId);
      await _settle(a, b);

      for (final id in ['unknown', 'gone', 'elsewhere', _outcomeId]) {
        final health = await edit(a, '$kept  - $id\n');

        expect(health.refusedLinkCount, 1, reason: id);
        expect(await linkCount(a), 1, reason: id);
        expect(await pageOf(a, _outcomeId), isNot(contains('  - $id')),
            reason: id);
      }
    });

    test('a hand edit that would close a loop is refused', () async {
      final (:a, b: _, house: _) = await linked();
      final van = await pageOf(a, vanId);
      final edited = van.replaceFirst(
          '\n---\n', '\nstarts_after:\n  - $_outcomeId\n---\n');
      for (final path in await a.folder.listMarkdownFiles('Outcomes')) {
        if (await a.folder.read(path) == van) {
          await a.folder.writeAtomically(path, edited);
        }
      }
      a.device.wall.advance(5000);
      final health = a.plugin.health.first;
      await a.plugin.rescan();

      expect((await health).refusedLinkCount, 1);
      expect(await linkCount(a), 1);
      expect(await pageOf(a, vanId), isNot(contains('starts_after')));
    });

    test('a loop typed while the app was closed is refused', () async {
      final (:a, b: _, house: _) = await linked();
      await a.device.host!.detach(a.plugin.id);
      final van = await pageOf(a, vanId);
      final edited = van.replaceFirst(
          '\n---\n', '\nstarts_after:\n  - $_outcomeId\n---\n');
      for (final path in await a.folder.listMarkdownFiles('Outcomes')) {
        if (await a.folder.read(path) == van) {
          await a.folder.writeAtomically(path, edited);
        }
      }
      a.device.wall.advance(5000);

      final relaunched = await _relaunch(a.device, a.directory);

      expect(await linkCount(relaunched), 1);
      expect(await pageOf(relaunched, vanId), isNot(contains('starts_after')));
    });
  });

  group('Projects', () {
    Future<String> newProject(_VaultDevice device, String name) async {
      final result = await device.device.domain.projectDao
          .putOutcomeInNewProject(
              outcomeId: _outcomeId, name: name, userId: _userId);
      return (result as Placed).change.madeProjectId!;
    }

    Future<String> projectsPage(_VaultDevice device) async =>
        (await device.folder.read('Jeeves/Projects.md'))!;

    Future<({_VaultDevice a, _VaultDevice b, String house})> inHouse() async {
      final a = await _open('a', root);
      final b = await _open('b', root);
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeId, title: 'Pack', userId: _userId);
      final house = await newProject(a, 'Move house');
      await _settle(a, b);
      return (a: a, b: b, house: house);
    }

    test('the Project and its Outcomes reach a second device', () async {
      final (:a, :b, :house) = await inHouse();

      final outcomes = await b.device.domain.projectDao
          .watchProjectOutcomes(house)
          .first;
      expect([for (final t in outcomes.canStart) t.id], [_outcomeId]);
      expect(
          (await b.device.domain.projectDao.watchProject(house).first)!.name,
          'Move house');
      expect(await a.outcomePage(), contains('project: Move house'));
      expect(await b.outcomePage(), await a.outcomePage());
      expect(await projectsPage(b), contains('- Move house'));
    });

    test('Rename changes the Projects page and the Outcome page', () async {
      final (:a, :b, :house) = await inHouse();

      a.device.wall.advance();
      await a.device.domain.projectDao
          .renameProject(projectId: house, name: 'Move flat');
      await _settle(a, b);

      for (final device in [a, b]) {
        expect(await device.outcomePage(), contains('project: Move flat'));
        expect(await projectsPage(device), contains('- Move flat'));
        expect(await projectsPage(device), isNot(contains('Move house')));
      }
    });

    test('a renamed Projects page that arrives alone rewrites the Outcome page',
        () async {
      final (:a, :b, :house) = await inHouse();

      a.device.wall.advance();
      await a.device.domain.projectDao
          .renameProject(projectId: house, name: 'Move flat');
      await a.device.host!.deliverAll();
      await b.folder.writeAtomically('Jeeves/Projects.md', await projectsPage(a));
      await b.plugin.rescan();

      expect(await b.outcomePage(), contains('project: Move flat'));
    });

    test('after a move, a device opened fresh on the folder writes the same '
        'bytes', () async {
      final (:a, :b, :house) = await inHouse();

      a.device.wall.advance();
      final concert = await newProject(a, 'Village concert');
      await _settle(a, b);

      final page = await a.outcomePage();
      expect(page, contains('project: Village concert'));
      expect(
          {
            for (final entry in parsePage(page).block!)
              if (entry.collection == 'projects') entry.entityId,
          },
          {concert},
          reason: 'the page carries only the Project the Outcome is in, '
              'not $house');
      expect(await b.outcomePage(), page);

      final directory = Directory('${root.path}/c')..createSync();
      await _copyVault(
          a, _VaultDevice(a.device, directory, a.plugin));
      final c = await _open('c', root);
      await c.device.host!.deliverAll();
      expect(await c.outcomePage(), page);

      final longAgo = DateTime.utc(2000);
      final files = directory.listSync(recursive: true).whereType<File>();
      for (final file in files) {
        file.setLastModifiedSync(longAgo);
      }
      await c.plugin.rescan();
      await c.device.host!.deliverAll();
      for (final file in directory.listSync(recursive: true).whereType<File>()) {
        expect(file.lastModifiedSync().toUtc(), longAgo,
            reason: '${file.path} was written again');
      }
    });

    test('taking the Outcome out removes the project line', () async {
      final (:a, :b, house: _) = await inHouse();

      a.device.wall.advance();
      await a.device.domain.projectDao.takeOutcomeOut(outcomeId: _outcomeId);
      await _settle(a, b);

      for (final device in [a, b]) {
        expect(await device.outcomePage(), isNot(contains('project:')));
      }
    });

    test('a hand edit of the project line is put back', () async {
      final (:a, b: _, house: _) = await inHouse();
      final page = await a.outcomePage();

      await a.folder.writeAtomically(await a.outcomePath(),
          page.replaceFirst('project: Move house', 'project: Elsewhere'));
      await a.plugin.rescan();
      await a.device.host!.deliverAll();

      expect(await a.outcomePage(), page);
    });
  });

  group('a session sheet links to its Outcome pages', () {
    Future<String> openPlanningSession(_VaultDevice device) async {
      final session = await device.device.domain.focusSessionDao.openSession(
        userId: _userId,
        taskIds: [_outcomeId],
        now: DateTime.utc(2026, 11, 17, 9),
      );
      await device.device.domain.focusSessionDao.closeSession(
          sessionId: session, now: DateTime.utc(2026, 11, 17, 10));
      return session;
    }

    /// Every `Plan` link on the sheet must open the planned Outcome's page.
    Future<void> expectLinkOpensOutcome(_VaultDevice device, String sheet) async {
      final lines = parsePage(sheet).checklist.map((line) => line.text).toList();
      expect(lines, hasLength(1));
      final match = RegExp(r'^\[\[(Outcomes/[^\]]+)\]\]$').firstMatch(lines.single);
      expect(match, isNotNull, reason: 'the line is a link: ${lines.single}');
      final target = await device.folder.read('${match!.group(1)}.md');
      expect(target, isNotNull, reason: 'the link names a page that exists');
      expect(parsePage(target!).frontmatter['id'], _outcomeId);
    }

    Future<String> onlySheet(_VaultDevice device) async =>
        (await device.folder
            .read((await device.folder.listMarkdownFiles('Sessions')).single))!;

    Future<int> unauthoredNameRows(_VaultDevice device) async =>
        (await device.device.sync.customSelect(
                'SELECT COUNT(*) AS c FROM unauthored_changes WHERE collection = ?',
                variables: [Variable<String>('vault_outcome_page_names')])
            .getSingle())
            .read<int>('c');

    /// [text] as an earlier build wrote it: no page-name record in the block.
    String withoutNameRecord(String text) {
      final page = parsePage(text);
      return renderPage(PageModel(
        frontmatter: page.frontmatter,
        notes: page.notes,
        checklist: page.checklist,
        block: [
          for (final e in page.block!)
            if (e.collection != 'vault_outcome_page_names') e,
        ],
      ));
    }

    test('the link opens the Outcome page, and the record never reaches the op log',
        () async {
      final a = await _open('a', root);
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeId, title: 'Call Sam', userId: _userId);
      await openPlanningSession(a);
      await a.device.host!.deliverAll();
      await a.plugin.rescan();

      final sheet = await onlySheet(a);
      expect(parsePage(sheet).checklist.single.text, '[[Outcomes/call-sam]]');
      await expectLinkOpensOutcome(a, sheet);
      expect(await unauthoredNameRows(a), 0,
          reason: 'the page name is vault-only and is never authored');
    });

    test('retitling the Outcome keeps the link and the sheet bytes', () async {
      final a = await _open('a', root);
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeId, title: 'Call Sam', userId: _userId);
      await openPlanningSession(a);
      await a.device.host!.deliverAll();
      await a.plugin.rescan();
      final before = await onlySheet(a);

      a.device.wall.advance();
      await a.device.domain.todoDao.updateFields(_outcomeId, title: 'Ring Sam');
      await a.device.host!.deliverAll();
      await a.plugin.rescan();

      expect(await a.folder.listMarkdownFiles('Outcomes'),
          ['Outcomes/call-sam.md']);
      expect(parsePage((await a.outcomePage())).frontmatter['title'], 'Ring Sam');
      expect(await onlySheet(a), before);
      await expectLinkOpensOutcome(a, await onlySheet(a));
    });

    test('a device that holds only the sheet writes the same sheet', () async {
      final a = await _open('a', root);
      final b = await _open('b', root);
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeId, title: 'Call Sam', userId: _userId);
      await openPlanningSession(a);
      await a.device.host!.deliverAll();
      await a.plugin.rescan();

      final path = (await a.folder.listMarkdownFiles('Sessions')).single;
      final sheet = (await a.folder.read(path))!;
      await b.folder.writeAtomically(path, sheet);
      await b.plugin.rescan();

      expect(await b.folder.read(path), sheet);
      expect(await b.folder.listMarkdownFiles('Outcomes'), isEmpty,
          reason: 'B has not seen the Outcome, so it writes no page for it');
    });

    test('an existing vault keeps its filenames', () async {
      final a = await _open('a', root);
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeId, title: 'Call Sam', userId: _userId);
      await openPlanningSession(a);
      await a.device.host!.deliverAll();
      await a.plugin.rescan();

      // The vault as an earlier build left it: no page-name record anywhere.
      final legacy = Directory('${root.path}/legacy')..createSync(recursive: true);
      final legacyFolder = DirectoryVaultFolder(legacy);
      await legacyFolder.writeAtomically(
          'Outcomes/old-name.md', withoutNameRecord(await a.outcomePage()));
      final sheetPath = (await a.folder.listMarkdownFiles('Sessions')).single;
      await legacyFolder.writeAtomically(
          sheetPath, withoutNameRecord((await a.folder.read(sheetPath))!));

      final c = await _open('legacy', root);
      await c.plugin.rescan();

      expect(await c.folder.listMarkdownFiles('Outcomes'),
          ['Outcomes/old-name.md']);
      expect(parsePage(await onlySheet(c)).checklist.single.text,
          '[[Outcomes/old-name]]');
    });

    test('two devices that first named a page differently agree on one file',
        () async {
      final a = await _open('a', root);
      final b = await _open('b', root);
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeId, title: 'Call Sam', userId: _userId);
      await a.device.host!.deliverAll();
      await a.plugin.rescan();
      // The Outcome is retitled, and B receives it through the op log, not
      // through a page: A named the page call-sam, B names it ring-sam.
      a.device.wall.advance();
      await a.device.domain.todoDao.updateFields(_outcomeId, title: 'Ring Sam');
      await a.device.host!.deliverAll();
      b.device.wall.advance(5000);
      await b.device.host!.applyRemote(
          'test', [await a.device.host!.mergedEntity('todos', _outcomeId)]);
      await b.device.host!.deliverAll();
      expect(await a.folder.listMarkdownFiles('Outcomes'),
          ['Outcomes/call-sam.md']);
      expect(await b.folder.listMarkdownFiles('Outcomes'),
          ['Outcomes/ring-sam.md']);
      await openPlanningSession(a);
      await _settle(a, b);

      for (final device in [a, b]) {
        final pages = await device.folder.listMarkdownFiles('Outcomes');
        expect(pages, hasLength(1), reason: device.device.label);
        await expectLinkOpensOutcome(device, await onlySheet(device));
      }
      expect(await a.folder.listMarkdownFiles('Outcomes'),
          await b.folder.listMarkdownFiles('Outcomes'));
      expect(await onlySheet(a), await onlySheet(b));
    });

    test('two Outcomes with one title get two links, each to its own page',
        () async {
      const otherId = '7a8b9c0d-1e2f-4a3b-8c4d-5e6f7a8b9c0d';
      final a = await _open('a', root);
      for (final id in [_outcomeId, otherId]) {
        await a.device.domain.todoDao
            .insertOutcome(id: id, title: 'Call Sam', userId: _userId);
      }
      await a.device.domain.focusSessionDao.openSession(
        userId: _userId,
        taskIds: [_outcomeId, otherId],
        now: DateTime.utc(2026, 11, 17, 9),
      );
      await a.device.host!.deliverAll();
      await a.plugin.rescan();

      final links = [
        for (final line in parsePage(await onlySheet(a)).checklist) line.text,
      ];
      expect(links.toSet(), hasLength(2));
      final opened = <Object?>[];
      for (final link in links) {
        final target = link.substring(2, link.length - 2);
        opened.add(
            parsePage((await a.folder.read('$target.md'))!).frontmatter['id']);
      }
      expect(opened, [_outcomeId, otherId]);
    });

    test('a name read from one sheet reaches every sheet that holds it',
        () async {
      final a = await _open('a', root);
      final b = await _open('b', root);
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeId, title: 'Call Sam', userId: _userId);
      await openPlanningSession(a);
      await openPlanningSession(a);
      await a.device.host!.deliverAll();
      await a.plugin.rescan();
      final paths = await a.folder.listMarkdownFiles('Sessions');
      expect(paths, hasLength(2));

      // B first gets both sheets without the name record.
      for (final path in paths) {
        await b.folder.writeAtomically(
            path, withoutNameRecord((await a.folder.read(path))!));
      }
      await b.plugin.rescan();
      for (final path in paths) {
        expect(parsePage((await b.folder.read(path))!).checklist.single.text,
            _outcomeId);
      }

      // Then one of the two arrives with it.
      await b.folder
          .writeAtomically(paths.first, (await a.folder.read(paths.first))!);
      await b.plugin.rescan();

      for (final path in paths) {
        expect(await b.folder.read(path), await a.folder.read(path),
            reason: path);
      }
    });

    test('a newer clock on the same name reaches every sheet that holds it',
        () async {
      final a = await _open('a', root);
      final b = await _open('b', root);
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeId, title: 'Call Sam', userId: _userId);
      await openPlanningSession(a);
      await openPlanningSession(a);
      await a.device.host!.deliverAll();
      await a.plugin.rescan();
      final paths = await a.folder.listMarkdownFiles('Sessions');
      for (final path in paths) {
        await b.folder.writeAtomically(path, (await a.folder.read(path))!);
      }
      await b.plugin.rescan();

      // B records the same name again, later.
      b.device.wall.advance(5000);
      await b.device.host!.applyRemote('test', [
        Change(
          collection: 'vault_outcome_page_names',
          entityId: _outcomeId,
          fields: {
            'file_stem': ClockedValue('call-sam', b.device.host!.mintClock()),
          },
        ),
      ]);
      await b.device.host!.deliverAll();

      // One of the two sheets brings that clock to A.
      await a.folder
          .writeAtomically(paths.first, (await b.folder.read(paths.first))!);
      await a.plugin.rescan();

      for (final path in paths) {
        expect(await a.folder.read(path), await b.folder.read(path),
            reason: path);
      }
    });

    test('a name taken by a read that then fails still reaches every sheet',
        () async {
      final a = await _open('a', root);
      final b = await _open('b', root);
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeId, title: 'Call Sam', userId: _userId);
      await openPlanningSession(a);
      await openPlanningSession(a);
      await a.device.host!.deliverAll();
      await a.plugin.rescan();
      final paths = await a.folder.listMarkdownFiles('Sessions');

      // B holds one sheet, without the name record.
      await b.folder.writeAtomically(
          paths.last, withoutNameRecord((await a.folder.read(paths.last))!));
      await b.plugin.rescan();

      // The other sheet arrives with it. The record is merged, and then the
      // app's store refuses the session the sheet also carries.
      await b.device.domain.customStatement(
          'CREATE TRIGGER fail_projection BEFORE INSERT ON focus_sessions '
          "BEGIN SELECT RAISE(ABORT, 'disk full'); END");
      await b.folder
          .writeAtomically(paths.first, (await a.folder.read(paths.first))!);
      await b.plugin.rescan();
      await b.device.domain.customStatement('DROP TRIGGER fail_projection');
      await b.plugin.rescan();

      expect(await b.folder.read(paths.last), await a.folder.read(paths.last));
    });

    const otherOutcomeId = '7a8b9c0d-1e2f-4a3b-8c4d-5e6f7a8b9c0d';

    /// A device holding `Call Sam`, planned in a closed session, so that
    /// `Outcomes/call-sam.md` exists and the sheet links to it.
    Future<_VaultDevice> plannedCallSam() async {
      final a = await _open('a', root);
      await a.device.domain.todoDao
          .insertOutcome(id: _outcomeId, title: 'Call Sam', userId: _userId);
      await openPlanningSession(a);
      await a.device.host!.deliverAll();
      await a.plugin.rescan();
      return a;
    }

    /// A rename as a person or a file syncer makes it: the same text under the
    /// new name, and the old file gone.
    Future<void> rename(_VaultDevice device, String from, String to) async {
      final text = (await device.folder.read('Outcomes/$from.md'))!;
      await device.folder.writeAtomically('Outcomes/$to.md', text);
      await device.folder.remove('Outcomes/$from.md');
    }

    Future<List<String>> outcomeFiles(_VaultDevice device) =>
        device.folder.listMarkdownFiles('Outcomes');

    Future<PageModel> pageAt(_VaultDevice device, String stem) async =>
        parsePage((await device.folder.read('Outcomes/$stem.md'))!);

    Future<Map<String, String>> allFiles(_VaultDevice device) async => {
          for (final folder in ['Outcomes', 'Sessions', 'Inbox', 'Jeeves'])
            for (final path in await device.folder.listMarkdownFiles(folder))
              path: (await device.folder.read(path))!,
        };

    test('a renamed page keeps its new name', () async {
      final a = await plannedCallSam();

      await rename(a, 'call-sam', 'sam');
      await a.plugin.rescan();

      expect(await outcomeFiles(a), ['Outcomes/sam.md']);
      final sheet = await onlySheet(a);
      expect(parsePage(sheet).checklist.single.text, '[[Outcomes/sam]]');
      await expectLinkOpensOutcome(a, sheet);

      final after = await allFiles(a);
      await a.plugin.rescan();
      expect(await allFiles(a), after);
    });

    test('a device that receives only the renamed page relinks its sheet',
        () async {
      final a = await plannedCallSam();
      final b = await _open('b', root);
      await _settle(a, b);

      await rename(a, 'call-sam', 'sam');
      await a.plugin.rescan();
      await b.folder.writeAtomically(
          'Outcomes/sam.md', (await a.folder.read('Outcomes/sam.md'))!);
      await b.folder.remove('Outcomes/call-sam.md');
      await b.plugin.rescan();

      expect(await outcomeFiles(b), ['Outcomes/sam.md']);
      expect(await onlySheet(b), await onlySheet(a));
    });

    test('a device that sees the rename first agrees with the device it was '
        'made on', () async {
      final a = await plannedCallSam();
      final b = await _open('b', root);
      await _settle(a, b);

      await rename(a, 'call-sam', 'sam');
      await rename(b, 'call-sam', 'sam');
      await b.plugin.rescan();
      await _settle(a, b);

      for (final device in [a, b]) {
        expect(await outcomeFiles(device), ['Outcomes/sam.md'],
            reason: device.device.label);
        await expectLinkOpensOutcome(device, await onlySheet(device));
      }
      expect(await onlySheet(a), await onlySheet(b));
    });

    test('two devices that renamed the page differently settle on one name',
        () async {
      final a = await plannedCallSam();
      final b = await _open('b', root);
      await _settle(a, b);

      await rename(a, 'call-sam', 'sam');
      await a.plugin.rescan();
      b.device.wall.advance();
      await rename(b, 'call-sam', 'samuel');
      await b.plugin.rescan();
      await _settle(a, b);

      for (final device in [a, b]) {
        expect(await outcomeFiles(device), ['Outcomes/samuel.md'],
            reason: device.device.label);
        await expectLinkOpensOutcome(device, await onlySheet(device));
      }
      expect(await onlySheet(a), await onlySheet(b));
    });

    test('a copied page is folded away', () async {
      final a = await plannedCallSam();
      final sheet = await onlySheet(a);

      await a.folder.writeAtomically(
          'Outcomes/sam.md', (await a.folder.read('Outcomes/call-sam.md'))!);
      await a.plugin.rescan();

      expect(await outcomeFiles(a), ['Outcomes/call-sam.md']);
      expect(await onlySheet(a), sheet);
    });

    test('a name a link cannot hold is put back', () async {
      final a = await plannedCallSam();

      await rename(a, 'call-sam', 'sam #2');
      await a.plugin.rescan();

      expect(await outcomeFiles(a), ['Outcomes/call-sam.md']);
      expect((await pageAt(a, 'call-sam')).frontmatter['title'], 'Call Sam');
    });

    test('renames chain', () async {
      final a = await plannedCallSam();
      await a.device.domain.todoDao.insertOutcome(
          id: otherOutcomeId, title: 'Ring Ann', userId: _userId);
      await a.device.host!.deliverAll();
      await a.plugin.rescan();

      await rename(a, 'call-sam', 'call-sam-old');
      await rename(a, 'ring-ann', 'call-sam');
      await a.plugin.rescan();

      expect(await outcomeFiles(a),
          ['Outcomes/call-sam-old.md', 'Outcomes/call-sam.md']);
      expect((await pageAt(a, 'call-sam-old')).frontmatter['id'], _outcomeId);
      expect((await pageAt(a, 'call-sam')).frontmatter['id'], otherOutcomeId);
    });

    /// Change the title in the app and deliver it to the folder, with no scan.
    Future<void> retitle(_VaultDevice device, String title) async {
      device.device.wall.advance();
      await device.device.domain.todoDao.updateFields(_outcomeId, title: title);
      await device.device.host!.deliverAll();
    }

    test('a change made in the app before the scan does not undo a rename',
        () async {
      final a = await plannedCallSam();

      await rename(a, 'call-sam', 'sam');
      await retitle(a, 'Ring Sam');

      expect(await outcomeFiles(a), ['Outcomes/sam.md']);
      expect((await pageAt(a, 'sam')).frontmatter['title'], 'Ring Sam');
      await expectLinkOpensOutcome(a, await onlySheet(a));
    });

    test('a change made after another page took the old name does not undo '
        'a rename', () async {
      final a = await plannedCallSam();
      await a.device.domain.todoDao.insertOutcome(
          id: otherOutcomeId, title: 'Ring Ann', userId: _userId);
      await a.device.host!.deliverAll();
      await a.plugin.rescan();

      await rename(a, 'call-sam', 'call-sam-old');
      await rename(a, 'ring-ann', 'call-sam');
      await retitle(a, 'Ring Sam');

      expect(await outcomeFiles(a),
          ['Outcomes/call-sam-old.md', 'Outcomes/call-sam.md']);
      final renamed = await pageAt(a, 'call-sam-old');
      expect(renamed.frontmatter['id'], _outcomeId);
      expect(renamed.frontmatter['title'], 'Ring Sam');
      expect((await pageAt(a, 'call-sam')).frontmatter['id'], otherOutcomeId);
    });

    test('a page file that was deleted is written again', () async {
      final a = await plannedCallSam();

      await a.folder.remove('Outcomes/call-sam.md');
      await retitle(a, 'Ring Sam');

      expect(await outcomeFiles(a), ['Outcomes/call-sam.md']);
      expect((await pageAt(a, 'call-sam')).frontmatter['title'], 'Ring Sam');
    });
  });
}

/// How many tag links the Outcome has.
Future<int> _linkCount(_VaultDevice device, String outcomeId) async {
  final row = await device.device.domain.customSelect(
    'SELECT COUNT(*) AS c FROM todo_tags WHERE todo_id = ?',
    variables: [Variable<String>(outcomeId)],
  ).getSingle();
  return row.read<int>('c');
}
