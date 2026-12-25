/// A Capture typed on one device reaches the account's other devices, and so do
/// those typed earlier and never sent.
///
/// Driven through two hosted phones over one fake server: the second device is
/// the witness that the ops really left the first. A stuck Capture is written
/// straight into the domain store: the DAO reports every insert, so it can no
/// longer make one.
@TestOn('!browser')
library;

import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/envelope.dart' show opClassContent;
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/host/sync_host_service.dart';
import 'package:jeeves/sync/sync_lifecycle.dart';
import 'package:jeeves/sync/unsent_capture_upload.dart';
import 'package:jeeves/sync/workspace_key_store.dart';

import '../../test_helpers.dart';
import '../harness/fake_sync_server.dart';
import '../harness/sim_device.dart' show FakeClock;
import '../harness/sim_workspace.dart' show simulationStartWallMs;
import '../harness/stack_phone.dart';

const String _userId = 'typed-capture-user';
const String _passphrase = 'correct horse battery staple';
const String _captureId = '81111111-1111-4111-8111-111111111111';
const String _outcomeId = '82222222-2222-4222-8222-222222222222';
const String _secondCaptureId = '83333333-3333-4333-8333-333333333333';

/// The production host, with a hook on the read of the Captures never sent.
class _HookedHost extends SyncHostService {
  _HookedHost({
    required super.sync,
    required super.domain,
    required super.clock,
  });

  Future<List<UnsentCapture>> Function(List<UnsentCapture>)? onUnsentRead;

  @override
  Future<List<UnsentCapture>> unsentCaptures({required String userId}) async {
    final captures = await super.unsentCaptures(userId: userId);
    return await onUnsentRead?.call(captures) ?? captures;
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

  setUp(() {
    server = FakeSyncServer();
    clock = FakeClock(simulationStartWallMs);
  });

  Future<StackPhone> phoneNamed(String label,
      {_HookedKeyStore? workspaceKeys}) async {
    final phone = await StackPhone.create(
      label: label,
      userId: _userId,
      server: server,
      clock: clock,
      hosted: true,
      hostFactory: _HookedHost.new,
      keyStoreForWorkspaces: workspaceKeys,
    );
    addTearDown(phone.close);
    return phone;
  }

  Future<void> flush(StackPhone phone) => phone.stack.defaultClient.flushOutbox();

  /// Phone A, enrolled and past its first upload.
  Future<StackPhone> setUpPhone({_HookedKeyStore? workspaceKeys}) async {
    final phone = await phoneNamed('A', workspaceKeys: workspaceKeys);
    await phone.enrolAsFirstDevice(passphrase: _passphrase);
    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);
    return phone;
  }

  /// The account's second device, set up after [setUpPhone].
  Future<StackPhone> secondPhone() async {
    final phone = await phoneNamed('B');
    await phone.enrolWithPassphrase(_passphrase);
    expect(await phone.activate(), SyncActivation.active);
    return phone;
  }

  Future<List<Capture>> inboxOf(StackPhone phone) =>
      phone.domain.captureDao.watchInbox().first;

  Future<List<String>> titlesIn(StackPhone phone) async =>
      [for (final capture in await inboxOf(phone)) capture.title];

  Future<void> sync(StackPhone phone) => phone.stack.defaultClient.sync();

  int contentOpCount() => server.storedOps
      .where((op) => op.header?.opClass == opClassContent)
      .length;

  /// A Capture as the broken insert left it: in the domain store, never
  /// reported to sync.
  Future<void> insertStuck(
    StackPhone phone, {
    String id = _captureId,
    String userId = _userId,
    DateTime? createdAt,
  }) async {
    clock.advance(1000);
    await phone.domain.customInsert(
      'INSERT INTO captures (id, title, user_id, created_at) '
      "VALUES (?, 'Buy milk', ?, ?)",
      variables: [
        Variable<String>(id),
        Variable<String>(userId),
        Variable<String>(encodeInstant(createdAt ?? clock.asDateTime)!),
      ],
    );
  }

  Future<void> signOut(StackPhone phone) async {
    await phone.lifecycle!.deactivate();
    phone.lifecycle = null;
  }

  /// The next launch or sign-in, which is when stuck Captures are sent.
  Future<void> activateAgain(StackPhone phone) async {
    clock.advance(1000);
    if (phone.lifecycle != null) await signOut(phone);
    expect(await phone.activate(), SyncActivation.active);
    await flush(phone);
  }

  test('a Capture typed without an id reaches the second device', () async {
    final phone = await setUpPhone();
    clock.advance(1000);
    await phone.domain.captureDao.insertCapture(CapturesCompanion(
      title: const Value('Buy milk'),
      captureSource: const Value('manual'),
      userId: const Value(_userId),
      createdAt: Value(clock.asDateTime),
    ));
    await flush(phone);

    final other = await secondPhone();

    expect(await titlesIn(other), ['Buy milk']);
  });

  group('a Capture that was never sent', () {
    test('reaches the second device, once', () async {
      final phone = await setUpPhone();
      await insertStuck(phone);
      final other = await secondPhone();
      expect(await inboxOf(other), isEmpty, reason: 'precondition: stuck');

      await activateAgain(phone);
      await sync(other);

      expect(await titlesIn(other), ['Buy milk']);
      final storedAfterFirst = server.storedOps.length;

      await activateAgain(phone);

      expect(server.storedOps.length, storedAfterFirst);
    });

    test('that was clarified and linked arrives whole, out of the Inbox',
        () async {
      final phone = await setUpPhone();
      await insertStuck(phone);
      clock.advance(1000);
      await phone.domain.todoDao.insertOutcome(
          id: _outcomeId, title: 'Get groceries', userId: _userId);
      await phone.domain.captureDao
          .linkOutcome(_captureId, _outcomeId, _userId);
      await phone.domain.captureDao.stampClarified(_captureId);
      await flush(phone);
      final other = await secondPhone();
      expect(await other.domain.captureDao.getCapture(_captureId), isNull,
          reason: 'precondition: only part of the Capture has arrived');

      await activateAgain(phone);
      await sync(other);

      final arrived = await other.domain.captureDao.getCapture(_captureId);
      expect(arrived?.title, 'Buy milk');
      expect(arrived?.clarifiedAt, isNotNull);
      expect(await inboxOf(other), isEmpty);
      expect(await inboxOf(phone), isEmpty);
      final linked = await other.domain.captureDao
          .watchCapturesForOutcome(_outcomeId)
          .first;
      expect(linked.map((capture) => capture.id), [_captureId]);
    });

    test('that was edited arrives with the edited title', () async {
      final phone = await setUpPhone();
      await insertStuck(phone);
      clock.advance(1000);
      await phone.domain.captureDao
          .updateFields(_captureId, title: 'Buy oat milk');
      await flush(phone);
      final other = await secondPhone();

      await activateAgain(phone);
      await sync(other);

      expect(await titlesIn(other), ['Buy oat milk']);
      expect(await titlesIn(phone), ['Buy oat milk']);
    });

    /// What the second device writes about the stuck Capture, later than its
    /// creation time.
    Future<void> writeOnOther(StackPhone other, {bool delete = false}) async {
      clock.advance(1000);
      await other.stack.defaultClient.capture(
        collection: capturesCollection,
        entityId: _captureId,
        fields: delete ? const {} : const {'title': 'Renamed elsewhere'},
        tombstone: delete,
      );
    }

    for (final delete in [false, true]) {
      final what = delete ? 'a deletion' : 'a newer title';
      final expected = delete ? <String>[] : ['Renamed elsewhere'];

      test('does not undo $what pulled before it is sent', () async {
        final phone = await setUpPhone();
        await insertStuck(phone);
        final other = await secondPhone();
        await writeOnOther(other, delete: delete);
        await flush(other);

        await activateAgain(phone);
        await sync(other);

        expect(await titlesIn(phone), expected);
        expect(await titlesIn(other), expected);
      });

      test('does not undo $what that arrives after it is sent', () async {
        final phone = await setUpPhone();
        await insertStuck(phone);
        final other = await secondPhone();
        other.goOffline();
        await writeOnOther(other, delete: delete);

        await activateAgain(phone);
        other.goOnline();
        await sync(other);
        await sync(phone);
        await sync(other);

        expect(await titlesIn(phone), expected);
        expect(await titlesIn(other), expected);
      });
    }

    test('reaches the second device after a run interrupted before the upload',
        () async {
      final phone = await setUpPhone();
      await insertStuck(phone);
      final storedBefore = contentOpCount();
      await signOut(phone);
      phone.link.failNextPostForWorkspaceId =
          phone.stack.defaultClient.workspaceId;
      expect(await phone.activate(), SyncActivation.active);
      phone.goOffline();
      phone.link.failNextPostForWorkspaceId = null;
      expect(contentOpCount(), storedBefore,
          reason: 'precondition: queued and not sent');

      await phone.relaunchAfterKill();
      phone.goOnline();
      await activateAgain(phone);
      final other = await secondPhone();

      expect(await titlesIn(other), ['Buy milk']);
      expect(contentOpCount(), storedBefore + 1);
    });

    test('clarified in the vault while signed out arrives clarified', () async {
      final phone = await setUpPhone();
      await insertStuck(phone);
      await signOut(phone);
      // The vault attaches only after seeding, and mints this device's clock
      // for an edit made by hand.
      await phone.host!.ensureMergeStateSeeded();
      clock.advance(1000);
      await phone.host!.applyRemote('vault', [
        Change(
          collection: capturesCollection,
          entityId: _captureId,
          fields: {
            'clarified_at': ClockedValue(
                encodeInstant(clock.asDateTime), phone.host!.mintClock()),
          },
        ),
      ]);

      await activateAgain(phone);
      final other = await secondPhone();

      final arrived = await other.domain.captureDao.getCapture(_captureId);
      expect(arrived?.clarifiedAt, isNotNull);
      expect(await inboxOf(other), isEmpty);
    });

    test('typed while signed out reaches the second device, owned by the '
        'account', () async {
      final phone = await setUpPhone();
      await signOut(phone);
      await insertStuck(phone, userId: 'local');

      await activateAgain(phone);
      final other = await secondPhone();

      expect((await inboxOf(other)).map((capture) => capture.userId), [_userId]);
    });

    test('is not sent once sign-out lands while it is being read', () async {
      final phone = await setUpPhone();
      await signOut(phone);
      await insertStuck(phone, userId: 'local');
      final storedBefore = contentOpCount();
      final host = phone.host! as _HookedHost;
      host.onUnsentRead = (captures) async {
        await phone.lifecycle!.deactivate();
        return captures;
      };

      expect(await phone.activate(), SyncActivation.deactivated);
      await flush(phone);

      expect(contentOpCount(), storedBefore);
      expect((await inboxOf(phone)).map((capture) => capture.userId), ['local'],
          reason: 'still the next account\'s to claim');
      host.onUnsentRead = null;
      await activateAgain(phone);
      expect(contentOpCount(), storedBefore + 1);
    });

    test('is not committed when sign-out lands while it is being authored',
        () async {
      final keys = _HookedKeyStore();
      final phone = await setUpPhone(workspaceKeys: keys);
      await signOut(phone);
      await insertStuck(phone, userId: 'local');
      final storedBefore = contentOpCount();
      final host = phone.host! as _HookedHost;
      var signedOutWhileAuthoring = false;
      // Armed once the pass has read its Captures, so the next key lookup is
      // the one authoring makes for the first of them.
      host.onUnsentRead = (captures) async {
        keys.onKeyFor = () async {
          keys.onKeyFor = null;
          signedOutWhileAuthoring = true;
          await phone.lifecycle!.deactivate();
        };
        return captures;
      };

      expect(await phone.activate(), SyncActivation.deactivated);
      await flush(phone);

      expect(signedOutWhileAuthoring, isTrue, reason: 'precondition');
      expect(contentOpCount(), storedBefore);
      expect((await inboxOf(phone)).map((capture) => capture.userId), ['local'],
          reason: 'still the next account\'s to claim');
      host.onUnsentRead = null;
      await activateAgain(phone);
      expect(contentOpCount(), storedBefore + 1);
    });

    test('is not sent after a sign-out that lands partway through', () async {
      final phone = await setUpPhone();
      await insertStuck(phone);
      await insertStuck(phone, id: _secondCaptureId);
      var checks = 0;

      final report = await runUnsentCaptureUpload(
        readUnsentCaptures: () => phone.host!.unsentCaptures(userId: _userId),
        mintClock: phone.host!.clockForMember(
            phone.stack.identity.memberIdHex).send,
        gtdClient: phone.stack.defaultClient,
        isCancelled: () => checks++ > 0,
      );

      expect(report.sentCount, 1);
    });

    test('is flushed even when a later one fails to send', () async {
      final phone = await setUpPhone();
      await insertStuck(phone);
      final storedBefore = contentOpCount();
      await signOut(phone);
      (phone.host! as _HookedHost).onUnsentRead = (captures) async => [
            ...captures,
            (
              entityId: _secondCaptureId,
              createdAtMs: clock.nowMs,
              // Not encodable, so authoring it throws something other than a
              // refusal and ends the pass.
              fields: {'title': Object()},
            ),
          ];

      expect(await phone.activate(), SyncActivation.uploadIncomplete);
      expect(contentOpCount(), storedBefore,
          reason: 'precondition: queued and waiting on the debounce');
      await phone.link.timers.advance(const Duration(seconds: 3));

      expect(contentOpCount(), storedBefore + 1);
    });

    for (final createdAt in [DateTime.utc(1970), DateTime.utc(1969)]) {
      test('created in ${createdAt.year} is sent once', () async {
        final phone = await setUpPhone();
        await insertStuck(phone, createdAt: createdAt);

        await activateAgain(phone);
        final other = await secondPhone();
        expect(await titlesIn(other), ['Buy milk']);
        final storedAfterFirst = server.storedOps.length;

        await activateAgain(phone);

        expect(server.storedOps.length, storedAfterFirst);
      });
    }

    test('with a creation time in the future arrives, and a later edit wins',
        () async {
      final phone = await setUpPhone();
      await insertStuck(phone,
          createdAt: clock.asDateTime.add(const Duration(days: 1)));
      await activateAgain(phone);
      final other = await secondPhone();
      expect(await titlesIn(other), ['Buy milk']);

      clock.advance(1000);
      await phone.domain.captureDao
          .updateFields(_captureId, title: 'Buy oat milk');
      await flush(phone);
      await sync(other);

      expect(await titlesIn(other), ['Buy oat milk']);
    });

    // The price of sending a future creation time at the current clock: it is
    // then later than what was written elsewhere before the pass.
    for (final delete in [false, true]) {
      final what = delete ? 'a deletion' : 'an edit';

      test('with a creation time in the future outranks $what not yet pulled',
          () async {
        final phone = await setUpPhone();
        await insertStuck(phone,
            createdAt: clock.asDateTime.add(const Duration(days: 1)));
        final other = await secondPhone();
        other.goOffline();
        await writeOnOther(other, delete: delete);

        await activateAgain(phone);
        other.goOnline();
        await sync(other);
        await sync(phone);
        await sync(other);

        expect(await titlesIn(phone), ['Buy milk']);
        expect(await titlesIn(other), ['Buy milk']);
      });
    }

    test('that is refused does not hold back the others', () async {
      final phone = await setUpPhone();
      // An id the op log refuses at the author's own call site.
      await insertStuck(phone, id: 'not-a-canonical-id');
      await insertStuck(phone);

      await activateAgain(phone);
      final other = await secondPhone();

      expect((await inboxOf(other)).map((capture) => capture.id), [_captureId]);
    });
  });
}
