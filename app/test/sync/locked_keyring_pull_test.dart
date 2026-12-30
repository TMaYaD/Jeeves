/// A Linux keyring that locks while the app runs must not cost a pulled change.
///
/// The refusal pipeline is for what is wrong with a received op. A keyring that
/// cannot be opened says nothing about the op, so the pull fails with the cursor
/// unmoved and a later one applies it.
@TestOn('!browser')
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/ids.dart';
import 'package:jeeves/sync/workspace_key_store.dart';
import 'package:uuid/uuid.dart';

import '../support/locked_keyring.dart';
import 'harness/reduced_state.dart';
import 'harness/sim_device.dart';
import 'harness/sim_workspace.dart';

const String _collection = 'harness_docs';

String _entityId(String name) =>
    const Uuid().v5(jeevesWorkspaceNamespace, 'locked-keyring/$name');

/// Epoch keys behind a keyring that can be locked.
class _LockableKeyStore extends InMemoryWorkspaceKeyStore {
  bool locked = false;

  /// When set, the keyring locks after this many more reads.
  int? readsBeforeLock;

  @override
  Future<WorkspaceEpochKeys> read(String workspaceId) async {
    final remaining = readsBeforeLock;
    if (remaining != null) {
      if (remaining == 0) {
        locked = true;
        readsBeforeLock = null;
      } else {
        readsBeforeLock = remaining - 1;
      }
    }
    if (locked) throw keyringLocked();
    return super.read(workspaceId);
  }
}

final Matcher _throwsKeyringLocked = throwsA(
  isA<PlatformException>().having((e) => e.code, 'code', 'KeyringLocked'),
);

void main() {
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.linux);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  /// Device A, and a caught-up device B whose keyring can be locked.
  Future<(SimWorkspace, SimDevice, _LockableKeyStore)> devices({
    required bool encrypted,
  }) async {
    final workspace = await SimWorkspace.create(deviceCount: 1);
    addTearDown(workspace.close);
    if (encrypted) {
      await workspace.a.enrolment
          .turnOnEncryption(passphrase: workspace.passphrase);
    }
    await workspace.a.sync();
    final keyring = _LockableKeyStore();
    final b = await SimDevice.create(
      label: 'B',
      userId: workspace.userId,
      server: workspace.server,
      clock: workspace.clock,
      timers: workspace.timers,
      passphrase: workspace.passphrase,
      keyStoreForEpochKeys: keyring,
    );
    addTearDown(b.close);
    await b.sync();
    return (workspace, b, keyring);
  }

  Future<void> captureOnA(SimWorkspace workspace, String name) async {
    await workspace.a.client.capture(
      collection: _collection,
      entityId: _entityId(name),
      fields: {'title': name},
    );
    await workspace.a.sync();
  }

  Future<void> expectConverged(SimWorkspace workspace, SimDevice b) async {
    final health = await b.client.health();
    expect(health.quarantineCount, 0);
    expect(health.alarmKinds, isEmpty);
    expect(
      await canonicalReducedState(b.database),
      await canonicalReducedState(workspace.a.database),
    );
  }

  for (final encrypted in [false, true]) {
    final encryption = encrypted ? 'on' : 'off';

    test('changes pulled while the keyring is locked arrive after the unlock, '
        'encryption $encryption', () async {
      final (workspace, b, keyring) = await devices(encrypted: encrypted);

      await captureOnA(workspace, 'while locked');
      keyring.locked = true;
      await expectLater(b.client.pull(), _throwsKeyringLocked);

      keyring.locked = false;
      await captureOnA(workspace, 'after the unlock');
      await b.sync();
      await b.sync();

      await expectConverged(workspace, b);
    });

    test('a held change whose release meets a locked keyring is applied by the '
        'next pull, encryption $encryption', () async {
      final (workspace, b, keyring) = await devices(encrypted: encrypted);
      final seen = {
        for (final op in (await b.link.pullOps(
          workspace.workspaceId,
          since: 0,
          limit: 1000,
        ))
            .ops)
          op.seq,
      };

      await captureOnA(workspace, 'first');
      await captureOnA(workspace, 'second');
      final added = [
        for (final op in (await b.link.pullOps(
          workspace.workspaceId,
          since: 0,
          limit: 1000,
        ))
            .ops)
          if (!seen.contains(op.seq)) op.seq,
      ];
      expect(added, hasLength(2));

      // The later change first, so it is held for the earlier one. The keyring
      // is read once for each, and locks on the third read: the release.
      workspace.server.serveOrder = added.reversed.toList();
      keyring.readsBeforeLock = 2;
      await expectLater(b.client.pull(), _throwsKeyringLocked);
      expect((await b.client.health()).quarantineCount, 1,
          reason: 'still held, not refused a second time');

      keyring.locked = false;
      workspace.server.serveOrder = null;
      await b.client.pull();

      final health = await b.client.health();
      expect(health.quarantineCount, 0);
      expect(
        await canonicalReducedState(b.database),
        await canonicalReducedState(workspace.a.database),
      );
    });
  }
}
