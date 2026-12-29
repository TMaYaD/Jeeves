/// The two conditions a reader alarms on instead of waiting for: a file that went
/// back, and a segment that skipped ahead of one that has not arrived.
@TestOn('!browser')
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/chain_verifier.dart';
import 'package:jeeves/sync/folder/folder_alarms.dart';
import 'package:jeeves/sync/folder/segment_format.dart';

import 'folder_files_rig.dart';

void main() {
  group('a rolled-back segment', () {
    test('raises segment_rolled_back, applies nothing more, and clears when the file returns',
        () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1), rig.change(2, entity: 1), rig.change(3, entity: 2)]);
      await rig.scan();
      expect(rig.appliedChanges, hasLength(3));
      final whole = rig.segment().readAsBytesSync();
      final first = readRecords(whole).first.endOffset;

      // The syncer puts an earlier copy back.
      rig.segment().writeAsBytesSync(Uint8List.sublistView(whole, 0, first));
      await rig.scan();
      expect((await rig.openAlarms()).map((a) => a.kind),
          [IntegrityAlarmKind.segmentRolledBack.code]);
      expect(rig.appliedChanges, hasLength(3), reason: 'a rolled-back file loses nothing merged');
      expect((await rig.peer()).cursorOffsetBytes, whole.length, reason: 'the cursor stays put');

      // While it stands, a file that regrows with other bytes is still not trusted.
      final other = Uint8List.fromList(whole)..[first + 10] ^= 1;
      rig.segment().writeAsBytesSync(other);
      await rig.scan();
      expect((await rig.openAlarms()).map((a) => a.kind),
          [IntegrityAlarmKind.segmentRolledBack.code]);

      rig.segment().writeAsBytesSync(whole);
      await rig.scan();
      expect(await rig.openAlarms(), isEmpty);
      expect(rig.appliedChanges, hasLength(3), reason: 'nothing is applied twice');
    });

    test('a segment that has gone is a rollback too', () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1)]);
      await rig.scan();
      final whole = rig.segment().readAsBytesSync();
      rig.segment().deleteSync();

      await rig.scan();
      expect((await rig.openAlarms()).map((a) => a.kind),
          [IntegrityAlarmKind.segmentRolledBack.code]);

      rig.segment().writeAsBytesSync(whole);
      await rig.scan();
      expect(await rig.openAlarms(), isEmpty);
    });

    test('a file longer than before is not a rollback', () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1)]);
      await rig.scan();
      await rig.write([rig.change(2, entity: 1)]);
      await rig.scan();
      expect(await rig.openAlarms(), isEmpty);
      expect(rig.appliedChanges, hasLength(2));
    });
  });

  group('a gap', () {
    test('a segment whose predecessor is incomplete raises author_chain_gap, and clears when '
        'the predecessor arrives', () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1), rig.change(2, entity: 1), rig.change(3, entity: 2)],
          using: rig.writer(rollBytes: 1));
      final first = rig.segment(1);
      final whole = first.readAsBytesSync();
      first.writeAsBytesSync(Uint8List.sublistView(whole, 0, 10));

      await rig.scan();
      expect((await rig.openAlarms()).map((a) => a.kind), [IntegrityAlarmKind.authorChainGap.code]);
      expect(rig.appliedChanges, isEmpty);

      first.writeAsBytesSync(whole);
      await rig.scan();
      expect(await rig.openAlarms(), isEmpty);
      expect(rig.appliedChanges, hasLength(3));
    });

    test('a later segment arriving before the next one raises author_chain_gap, and clears '
        'when the next one arrives', () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1)], using: rig.writer(rollBytes: 1));
      await rig.scan();
      await rig.write([rig.change(2, entity: 1), rig.change(3, entity: 2)],
          using: rig.writer(rollBytes: 1));
      final second = rig.segment(2);
      final whole = second.readAsBytesSync();
      second.deleteSync();
      expect(rig.segment(3).existsSync(), isTrue);

      await rig.scan();
      expect((await rig.openAlarms()).map((a) => a.kind), [IntegrityAlarmKind.authorChainGap.code]);
      expect(rig.appliedChanges, hasLength(1));

      second.writeAsBytesSync(whole);
      await rig.scan();
      expect(await rig.openAlarms(), isEmpty);
      expect(rig.appliedChanges, hasLength(3));
    });

    test('the alarm stands through a scan that reads nothing new', () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1)], using: rig.writer(rollBytes: 1));
      await rig.scan();
      await rig.write([rig.change(2, entity: 1), rig.change(3, entity: 2)],
          using: rig.writer(rollBytes: 1));
      rig.segment(2).deleteSync();
      await rig.scan();
      await rig.scan();
      expect((await rig.openAlarms()).map((a) => a.kind), [IntegrityAlarmKind.authorChainGap.code]);
    });

    test('a scan held by a gap is not a successful scan', () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1)], using: rig.writer(rollBytes: 1));
      expect(await rig.scan(), isTrue);
      await rig.write([rig.change(2, entity: 1), rig.change(3, entity: 2)],
          using: rig.writer(rollBytes: 1));
      rig.segment(2).deleteSync();
      expect(await rig.scan(), isFalse);
    });

    test('a later scan that reads nothing new is still not a success while the gap stands',
        () async {
      final rig = await FilesRig.open();
      await rig.write([rig.change(1)], using: rig.writer(rollBytes: 1));
      expect(await rig.scan(), isTrue);
      await rig.write([rig.change(2, entity: 1), rig.change(3, entity: 2)],
          using: rig.writer(rollBytes: 1));
      rig.segment(2).deleteSync();
      expect(await rig.scan(), isFalse);

      // Without the later segment the next scan cannot see the gap again: only
      // the alarm still standing keeps it from counting as a success.
      rig.segment(3).deleteSync();
      expect(await rig.scan(), isFalse);
    });
  });

  test('the own-file rollback of a reader is separate from a peer\'s', () async {
    final rig = await FilesRig.open();
    await rig.write([rig.change(1)]);
    await rig.scan();
    rig.segment().deleteSync();
    await rig.scan();
    final alarm = (await rig.openAlarms()).single;
    expect(alarm.authorMemberId, rigAuthorId);
    expect(alarm.workspaceId, folderAlarmScopeId(rigFolderId));
  });
}
