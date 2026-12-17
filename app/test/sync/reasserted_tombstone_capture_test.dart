/// The capture side of a removal that is re-asserted at an earlier clock.
///
/// A repair that drops a losing exclusive link must say *which* removal it is
/// about, so the seam carries the removed link's own clock alongside the
/// tombstone. The clock is what makes the removal lose to a later assignment,
/// so it has to survive the seam's coalescing: a write after it, a plain
/// tombstone after it, or a nested scope it merges out of must each say what
/// the net effect really is.
///
/// The stamp the host puts on the removal has to sort *after* the clock the
/// removal is about: the op carries both, and an op whose own clock is not
/// newer than its tombstone's is refused. A link's clock can be ahead of the
/// device's own — a peer made it, or it was made before a restart that left
/// this device's clock behind — so the stamp has to be minted past that floor.
@TestOn('!browser')
library;

import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/collection_codecs.dart' show todoTagsCollection;
import 'package:jeeves/sync/domain_op_capture.dart';
import 'package:jeeves/sync/envelope.dart' show OpHeader, opClassCompaction;
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart' show Change;
import 'package:jeeves/sync/host/hosted_capture.dart' show HostedDomainOpCapture;
import 'package:jeeves/sync/ids.dart' show jeevesWorkspaceNamespace;
import 'package:uuid/uuid.dart';

import '../test_helpers.dart';
import 'harness/sim_device.dart';
import 'harness/sim_workspace.dart';

const _userId = 'test-user';
final _ts = DateTime.utc(2026, 7, 28, 9);

/// The clock a link was asserted at — older than anything the seam mints.
final _linkClock = Hlc(1800000000000, 0, '0123456789abcdef0123456789abcdef');

void main() {
  setUpAll(configureSqliteForTests);

  group('the DAO removal', () {
    late RecordingDomainOpCapture capture;
    late GtdDatabase db;

    setUp(() {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      capture = RecordingDomainOpCapture();
      db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
    });
    tearDown(() async => db.close());

    Future<void> seedLinkedTag() async {
      await db.todoDao.insertOutcome(
        id: 'o1',
        title: 'Ship it',
        userId: _userId,
        now: _ts,
      );
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('t1'),
        name: const Value('Folder'),
        type: const Value('project'),
        userId: const Value(_userId),
      ));
      await db.tagDao.assignTag('o1', 't1', _userId);
      capture.clear();
    }

    test('a removal re-asserted at a clock carries that clock', () async {
      await seedLinkedTag();

      await db.capturing(() async {
        await db.tagDao.unassignTag('o1', 't1', reassertAt: _linkClock);
      });

      final ops = capture.forCollection(todoTagsCollection);
      expect(ops, hasLength(1));
      expect(ops.single.tombstone, isTrue);
      expect(
        ops.single.reassertedTombstoneClock,
        _linkClock,
        reason: 'the removal has to say which removal it is about',
      );
    });

    test('a plain removal carries no clock', () async {
      await seedLinkedTag();

      await db.capturing(() async {
        await db.tagDao.unassignTag('o1', 't1');
      });

      final ops = capture.forCollection(todoTagsCollection);
      expect(ops, hasLength(1));
      expect(ops.single.tombstone, isTrue);
      expect(
        ops.single.reassertedTombstoneClock,
        isNull,
        reason: 'a user-initiated removal is stamped now, not at an old clock',
      );
    });

    test('a removal that removed nothing describes no effect', () async {
      await seedLinkedTag();

      await db.capturing(() async {
        await db.tagDao.unassignTag('o1', 'never-linked', reassertAt: _linkClock);
      });

      expect(capture.recorded, isEmpty,
          reason: 'a link this device never held describes no removal');
    });
  });

  group('the coalescing', () {
    late RecordingDomainOpCapture capture;
    late GtdDatabase db;

    setUp(() {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      capture = RecordingDomainOpCapture();
      db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
    });
    tearDown(() async => db.close());

    test('a write after a re-asserted removal clears the clock', () async {
      await db.capturing(() async {
        capture.tombstone(
          collection: todoTagsCollection,
          entityId: 'e1',
          reassertAt: _linkClock,
        );
        capture.write(
          collection: todoTagsCollection,
          entityId: 'e1',
          fields: const {'todo_id': 'o1'},
        );
      });

      final ops = capture.forCollection(todoTagsCollection);
      expect(ops, hasLength(1));
      expect(ops.single.tombstone, isFalse,
          reason: 'the write revives the link');
      expect(ops.single.reassertedTombstoneClock, isNull);
    });

    test('a plain tombstone after a re-asserted one clears the clock', () async {
      await db.capturing(() async {
        capture.tombstone(
          collection: todoTagsCollection,
          entityId: 'e1',
          reassertAt: _linkClock,
        );
        capture.tombstone(
          collection: todoTagsCollection,
          entityId: 'e1',
        );
      });

      final ops = capture.forCollection(todoTagsCollection);
      expect(ops, hasLength(1));
      expect(ops.single.tombstone, isTrue);
      expect(
        ops.single.reassertedTombstoneClock,
        isNull,
        reason: 'the later tombstone is the net effect, and it says nothing '
            'about an earlier clock',
      );
    });

    test('a nested scope carries the clock out to its parent', () async {
      await db.capturing(() async {
        await db.capturing(() async {
          capture.tombstone(
            collection: todoTagsCollection,
            entityId: 'e1',
            reassertAt: _linkClock,
          );
        });
      });

      final ops = capture.forCollection(todoTagsCollection);
      expect(ops, hasLength(1));
      expect(ops.single.tombstone, isTrue);
      expect(ops.single.reassertedTombstoneClock, _linkClock);
    });

    test('a plain tombstone in a nested scope clears the parent\'s clock',
        () async {
      await db.capturing(() async {
        capture.tombstone(
          collection: todoTagsCollection,
          entityId: 'e1',
          reassertAt: _linkClock,
        );
        await db.capturing(() async {
          capture.tombstone(
            collection: todoTagsCollection,
            entityId: 'e1',
          );
        });
      });

      final ops = capture.forCollection(todoTagsCollection);
      expect(ops, hasLength(1));
      expect(ops.single.tombstone, isTrue);
      expect(ops.single.reassertedTombstoneClock, isNull);
    });
  });

  group('the hosted capture', () {
    late HostedDomainOpCapture capture;
    late GtdDatabase db;
    late int wallMs;

    setUp(() {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      wallMs = 1700000000000;
      capture = HostedDomainOpCapture(
        clock: HlcClock(
          memberIdHex: '0123456789abcdef0123456789abcdef',
          nowMs: () => wallMs,
        ),
      );
      db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
    });
    tearDown(() async => db.close());

    test('a removal re-asserted at a clock ahead of this device\'s own clock '
        'is stamped after it', () async {
      await db.todoDao.insertOutcome(
        id: 'o1',
        title: 'Ship it',
        userId: _userId,
        now: _ts,
      );
      await db.tagDao.upsertTag(TagsCompanion(
        id: const Value('t1'),
        name: const Value('Folder'),
        type: const Value('project'),
        userId: const Value(_userId),
      ));
      await db.tagDao.assignTag('o1', 't1', _userId);

      // The link's clock is ahead of this device's clock: a peer made it, or it
      // was made before a restart that left this device's wall clock behind.
      final linkClock =
          Hlc(wallMs + 60000, 0, '0123456789abcdef0123456789abcdef');
      await db.capturing(() async {
        await db.tagDao.unassignTag('o1', 't1', reassertAt: linkClock);
      });

      final removals = <Change>[];
      for (final row
          in await db.customSelect('SELECT change_json FROM pending_changes').get()) {
        final change = Change.fromJson(
            (jsonDecode(row.read<String>('change_json')) as Map)
                .cast<String, Object?>());
        if (change.tombstone != null) removals.add(change);
      }
      expect(removals, hasLength(1));
      final removal = removals.single;
      expect(removal.tombstone, linkClock,
          reason: 'the removal is about the link, so it keeps the link\'s clock');
      final stamp = removal.stampedAt!;
      expect(stamp > linkClock, isTrue,
          reason: 'the stamp has to sort after the clock the removal is about, '
              'or the op carries a stamp older than its own removal');
    });
  });

  group('the log', () {
    late SimWorkspace workspace;
    late SimDevice device;

    setUp(() async {
      workspace = await SimWorkspace.create();
      addTearDown(workspace.close);
      device = workspace.a;
      await workspace.syncAll();
    });

    test('a DAO removal re-asserted at a clock reaches the log as class 4',
        () async {
      // The op log names entities by canonical UUID, so the ids here are ones.
      final outcomeId =
          const Uuid().v5(jeevesWorkspaceNamespace, 'reassert/outcome');
      final tagId =
          const Uuid().v5(jeevesWorkspaceNamespace, 'reassert/folder');
      await device.domain.todoDao.insertOutcome(
        id: outcomeId,
        title: 'Ship it',
        userId: _userId,
        now: device.clock.asDateTime,
      );
      await device.domain.tagDao.upsertTag(TagsCompanion(
        id: Value(tagId),
        name: const Value('Folder'),
        type: const Value('project'),
        userId: const Value(_userId),
      ));
      await device.domain.tagDao.assignTag(outcomeId, tagId, _userId);
      await workspace.syncAll();

      await device.domain.capturing(() async {
        await device.domain.tagDao
            .unassignTag(outcomeId, tagId, reassertAt: _linkClock);
      });

      final envelopes = await device.client.authoredEnvelopes();
      final classes = [
        for (final envelope in envelopes) OpHeader.parse(envelope).opClass,
      ];
      expect(
        classes,
        contains(opClassCompaction),
        reason: 'only a class-4 op carries a tombstone clock of its own',
      );
    });
  });
}
