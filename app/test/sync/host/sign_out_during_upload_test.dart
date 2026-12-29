/// A sign-out that lands while an upload is running stops it (#1602): nothing
/// more is queued for the account, and what was not sent is found at the next
/// sign-in.
///
/// Driven through a hosted phone over the fake server. The sign-out is made
/// from inside the authoring of an op, so it lands on an upload already under
/// way.
@TestOn('!browser')
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/collection_codecs.dart' show todosCollection;
import 'package:jeeves/sync/envelope.dart'
    show
        SyncRejection,
        SyncRejectionReason,
        opClassCompaction,
        opClassContent;
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/host/sync_host_service.dart';
import 'package:jeeves/sync/sync_lifecycle.dart';
import 'package:jeeves/sync/workspace_key_store.dart';

import '../../test_helpers.dart';
import '../harness/fake_sync_server.dart';
import '../harness/sim_device.dart' show FakeClock;
import '../harness/sim_workspace.dart' show simulationStartWallMs;
import '../harness/stack_phone.dart';

const String _userId = 'sign-out-during-upload-user';
const String _passphrase = 'correct horse battery staple';
const String _firstId = '91111111-1111-4111-8111-111111111111';
const String _secondId = '92222222-2222-4222-8222-222222222222';

/// The production host, with a hook on the read each upload starts from.
class _HookedHost extends SyncHostService {
  _HookedHost({
    required super.sync,
    required super.domain,
    required super.clock,
  });

  void Function()? onSignedOutRead;
  void Function(String collection)? onDeviceStampedRead;

  @override
  Future<List<Change>> visibleChangesStampedByDeviceAfter(
    int afterWallMs, {
    Set<String> excludedCollections = const {},
  }) async {
    final changes = await super.visibleChangesStampedByDeviceAfter(
      afterWallMs,
      excludedCollections: excludedCollections,
    );
    onSignedOutRead?.call();
    return changes;
  }

  @override
  Future<Set<String>> entityIdsStampedByDevice(String collection) async {
    final ids = await super.entityIdsStampedByDevice(collection);
    onDeviceStampedRead?.call(collection);
    return ids;
  }
}

/// A key store with a hook on the lookup authoring makes before it commits, so
/// that a test can act while an op is half authored.
class _HookedKeyStore extends InMemoryWorkspaceKeyStore {
  Future<void> Function()? onKeyFor;

  @override
  Future<Uint8List?> keyFor(String workspaceId, int epoch) async {
    await onKeyFor?.call();
    return super.keyFor(workspaceId, epoch);
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late FakeSyncServer server;
  late FakeClock clock;
  late _HookedKeyStore keys;

  setUp(() {
    server = FakeSyncServer();
    clock = FakeClock(simulationStartWallMs);
    keys = _HookedKeyStore();
  });

  Future<StackPhone> phoneA() async {
    final phone = await StackPhone.create(
      label: 'A',
      userId: _userId,
      server: server,
      clock: clock,
      hosted: true,
      hostFactory: _HookedHost.new,
      keyStoreForWorkspaces: keys,
    );
    addTearDown(phone.close);
    return phone;
  }

  /// The account's other device, which holds what the log carries.
  Future<List<Object?>> idsOnAnotherDevice() async {
    final witness = await StackPhone.create(
      label: 'B',
      userId: _userId,
      server: server,
      clock: clock,
      hosted: true,
    );
    addTearDown(witness.close);
    await witness.enrolWithPassphrase(_passphrase);
    expect(await witness.activate(), SyncActivation.active);
    final rows = await witness.domain.customSelect('SELECT id FROM todos').get();
    return [for (final row in rows) row.data['id']];
  }

  Future<void> flush(StackPhone phone) =>
      phone.stack.defaultClient.flushOutbox();

  int opCount(int opClass) => server.storedOps
      .where((op) => op.header?.opClass == opClass)
      .length;

  Future<void> insert(StackPhone phone, String id, String userId) async {
    clock.advance(1000);
    await phone.domain.todoDao.insertOutcome(
      id: id,
      title: 'Original title',
      userId: userId,
      now: clock.asDateTime,
    );
  }

  Future<List<Object?>> ownersOf(StackPhone phone) async => [
        for (final row in await phone.domain
            .customSelect('SELECT user_id FROM todos ORDER BY id')
            .get())
          row.data['user_id'],
      ];

  Future<void> signOut(StackPhone phone) async {
    await phone.lifecycle!.deactivate();
    phone.lifecycle = null;
  }

  Future<void> activateAgain(StackPhone phone) async {
    clock.advance(1000);
    if (phone.lifecycle != null) await signOut(phone);
    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);
  }

  /// Sign out, as the provider does, while the [ordinal]th op authored from
  /// now on is still being built.
  void signOutOnKeyLookup(StackPhone phone, int ordinal) {
    var lookups = 0;
    keys.onKeyFor = () async {
      if (++lookups < ordinal) return;
      keys.onKeyFor = null;
      await phone.lifecycle!.deactivate();
    };
  }

  group('a sign-out during the upload of signed-out changes', () {
    /// Enrolled, past the first upload, and signed out.
    Future<StackPhone> signedOutPhone() async {
      final phone = await phoneA();
      await phone.enrolAsFirstDevice(passphrase: _passphrase);
      expect(await phone.activate(), SyncActivation.active);
      await flush(phone);
      await signOut(phone);
      return phone;
    }

    /// Arm the sign-out once the pass has read what it is to send, so that only
    /// the lookups of this pass are counted.
    void signOutDuringSignedOutUpload(StackPhone phone, int ordinal) {
      final host = phone.host! as _HookedHost;
      host.onSignedOutRead = () {
        host.onSignedOutRead = null;
        signOutOnKeyLookup(phone, ordinal);
      };
    }

    test('queues nothing further, and the rest is sent at the next sign-in',
        () async {
      final phone = await signedOutPhone();
      await insert(phone, _firstId, 'local');
      await insert(phone, _secondId, 'local');
      final before = opCount(opClassContent);

      signOutDuringSignedOutUpload(phone, 2);
      expect(await phone.activate(), SyncActivation.deactivated);
      await flush(phone);

      expect(opCount(opClassContent), before + 1);
      expect(await ownersOf(phone), unorderedEquals([_userId, 'local']));

      phone.lifecycle = null;
      await activateAgain(phone);

      expect(opCount(opClassContent), before + 2);
    });

    test('does not queue the deletion being built', () async {
      final phone = await phoneA();
      await phone.enrolAsFirstDevice(passphrase: _passphrase);
      expect(await phone.activate(), SyncActivation.active);
      await insert(phone, _firstId, _userId);
      await flush(phone);
      await signOut(phone);
      clock.advance(1000);
      await phone.domain.todoDao.deleteOutcome(_firstId);

      signOutDuringSignedOutUpload(phone, 1);
      expect(await phone.activate(), SyncActivation.deactivated);
      await flush(phone);

      expect(opCount(opClassCompaction), 0);

      phone.lifecycle = null;
      await activateAgain(phone);

      expect(opCount(opClassCompaction), 1);
    });
  });

  group('a sign-out during the first upload', () {
    /// Enrolled and never activated, holding writes made before it.
    Future<StackPhone> phoneWithUnsent(List<String> ids) async {
      final phone = await phoneA();
      for (final id in ids) {
        await insert(phone, id, 'local');
      }
      await phone.enrolAsFirstDevice(passphrase: _passphrase);
      return phone;
    }

    Future<Object?> markerOf(StackPhone phone) =>
        InitialUploadMarkerStore(phone.syncStore).read(_userId);

    test('queues nothing further, and resumes at the next sign-in', () async {
      final phone = await phoneWithUnsent([_firstId, _secondId]);
      final before = opCount(opClassContent);

      // Armed once the walk reaches the Outcomes, so that only their lookups
      // are counted.
      (phone.host! as _HookedHost).onDeviceStampedRead = (collection) {
        if (collection != todosCollection) return;
        (phone.host! as _HookedHost).onDeviceStampedRead = null;
        signOutOnKeyLookup(phone, 2);
      };
      expect(await phone.activate(), SyncActivation.deactivated);
      await flush(phone);

      expect(opCount(opClassContent), before + 1);
      expect(await ownersOf(phone), unorderedEquals([_userId, 'local']));
      expect(await markerOf(phone), isNull);

      phone.lifecycle = null;
      await activateAgain(phone);

      expect(opCount(opClassContent), before + 2);
      expect(await markerOf(phone), isNotNull);
    });

    test('leaves the marker unset when it lands during the last flush',
        () async {
      final phone = await phoneWithUnsent([_firstId]);
      final before = opCount(opClassContent);
      final gate = Completer<void>();
      phone.link.postGate = gate;

      final activation = phone.activate();
      await phone.link.postGateReached.future;
      await phone.lifecycle!.deactivate();
      phone.link.postGate = null;
      gate.complete();

      expect(await activation, SyncActivation.deactivated);
      expect(await markerOf(phone), isNull);

      phone.lifecycle = null;
      await activateAgain(phone);

      expect(await markerOf(phone), isNotNull);
      expect(opCount(opClassContent), before + 1);
    });
  
    /// Stopped after one of two Outcomes was sent, which is then deleted while
    /// signed out. Returns the id of the other one.
    Future<String> deleteTheSentOutcome(StackPhone phone) async {
      (phone.host! as _HookedHost).onDeviceStampedRead = (collection) {
        if (collection != todosCollection) return;
        (phone.host! as _HookedHost).onDeviceStampedRead = null;
        signOutOnKeyLookup(phone, 2);
      };
      expect(await phone.activate(), SyncActivation.deactivated);
      await flush(phone);
      phone.lifecycle = null;

      final sent = (await phone.domain
              .customSelect('SELECT id FROM todos WHERE user_id = ?',
                  variables: [const Variable<String>(_userId)])
              .getSingle())
          .data['id']! as String;
      clock.advance(1000);
      await phone.domain.todoDao.deleteOutcome(sent);
      return sent == _firstId ? _secondId : _firstId;
    }

    test('sends a deletion made after it stopped, once', () async {
      final phone = await phoneWithUnsent([_firstId, _secondId]);
      final kept = await deleteTheSentOutcome(phone);

      await activateAgain(phone);

      expect(await idsOnAnotherDevice(), [kept]);

      final opsAfterResume = server.storedOps.length;
      await activateAgain(phone);

      expect(server.storedOps.length, opsAfterResume);
    });

    test('keeps a refused deletion for the next sign-in', () async {
      final phone = await phoneWithUnsent([_firstId, _secondId]);
      final kept = await deleteTheSentOutcome(phone);

      // Refuse the one op the deletion pass authors, as a missing key does.
      final host = phone.host! as _HookedHost;
      host.onSignedOutRead = () {
        host.onSignedOutRead = null;
        keys.onKeyFor = () async {
          keys.onKeyFor = null;
          throw const SyncRejection(
            SyncRejectionReason.missingEpochKey,
            'no key for this epoch yet',
          );
        };
      };
      await activateAgain(phone);

      expect(opCount(opClassCompaction), 0);
      expect(await markerOf(phone), isNull);

      await activateAgain(phone);

      expect(opCount(opClassCompaction), 1);
      expect(await markerOf(phone), isNotNull);

      await activateAgain(phone);

      expect(opCount(opClassCompaction), 1);
      expect(await idsOnAnotherDevice(), [kept]);
    });

    test('leaves a deletion made just before enrolment off the log', () async {
      final phone = await phoneA();
      await insert(phone, _firstId, 'local');
      // Deletion and enrolment one millisecond apart, inside the same second.
      clock.advance(1000 - clock.nowMs % 1000 + 500);
      await phone.domain.todoDao.deleteOutcome(_firstId);
      clock.advance(1);
      await phone.enrolAsFirstDevice(passphrase: _passphrase);

      expect(await phone.activate(), SyncActivation.active);
      await flush(phone);

      expect(opCount(opClassCompaction), 0);
    });
  });
}
