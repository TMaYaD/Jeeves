/// Setting a device up again under a new key.
///
/// The recovery for a rollback alarm where the server holds a position under
/// this device's key that this device never wrote. There are three causes the
/// device cannot tell apart — its store was restored from an older state, a
/// copy of its key is writing somewhere else, or its key is compromised — and
/// continuing under the same key is wrong for two of the three and loops for
/// the third. A new key is right for all three.
///
/// **The order is the whole point.** The passphrase is checked first, alone.
/// The enrolment runs over a *staging* key store, so the device's real key
/// store is untouched until the enrolment has fully succeeded. And the real key
/// store is written **last**. That is what makes the recovery safe to
/// interrupt: there is no state in which the device's stored key is not a key
/// the server knows and this device has proved possession of. A crash before
/// the commit leaves the old key in place — the device is still the Member it
/// was, and the accusation stands unanswered and is offered again. A crash
/// after it leaves a fully enrolled new key in place, and the next activation
/// finishes the rest.
///
/// The caller deactivates the lifecycle before calling this and rebuilds the
/// stack and the lifecycle from the key store afterwards — the stack holds the
/// identity, and the identity has changed.
library;

import 'device_key_store.dart';
import 'ids.dart';
import 'member_identity.dart';
import 'sync_stack.dart';

/// Set the device [current] belongs to up again under a new key.
///
/// [assembleWith] builds the second stack the enrolment runs on: it is handed
/// the staging key store and must return a stack assembled over it, over the
/// same stores and the same transport as [current]. The staged stack is where
/// the new Member's registration and Grant are authored; the device's own
/// stack is not touched until the commit.
///
/// Throws whatever the enrolment throws — a wrong passphrase, a transport
/// failure, a server refusal — and leaves the device exactly as it was: the
/// stored key is unchanged and the decision is withdrawn, so the choice is
/// offered again.
///
/// **A failed commit is read back, not assumed.** A key store that throws may
/// have taken the new key anyway. If it did, the device is set up again and
/// this attempt has done what it was asked to do; if it did not, the decision
/// is withdrawn and the choice is offered again. A store that cannot be read
/// leaves the decision where it is, because withdrawing it would strand a
/// device that *was* set up again behind an alarm nobody can settle.
Future<void> reEnrolDevice({
  required SyncStack current,
  required String passphrase,
  required DeviceKeyStore keyStore,
  required Future<SyncStack> Function(DeviceKeyStore stagingKeyStore)
      assembleWith,
}) async {
  // 1. The passphrase, first and alone. A wrong one changes nothing at all.
  await current.enrolment.verifyPassphrase(passphrase);

  // 2. The decision, recorded on the rows it answers. It is recorded before
  //    the enrolment rather than after, so a crash in the middle leaves the
  //    accusation *decided* — and the re-raise that a refused POST provokes
  //    takes the decision with it, which is what returns the choice to the
  //    user.
  for (final workspaceId in current.workspaceIds) {
    final client = await current.workspaceClientFactory(workspaceId);
    await client.recordReEnrolmentDecision();
  }

  // 3. A fresh key, and an enrolment under it, over a staging key store. The
  //    staging store is what the ceremony writes its keys to, so the device's
  //    own store is not touched by a failed attempt.
  final identity = await MemberIdentity.generate();
  final stagedKeys = StoredDeviceKeys(
    memberId: identity.memberId,
    signSeed: identity.signer.seed,
    kexSeed: identity.kexSeed,
  );
  final stagingKeyStore = InMemoryDeviceKeyStore();
  await stagingKeyStore.write(defaultWorkspaceId(current.userId), stagedKeys);
  try {
    final staged = await assembleWith(stagingKeyStore);
    await staged.enrolment.enrolWithPassphrase(passphrase);
  } on Object {
    // The attempt failed. The device is still the Member it was, so the
    // accusation stands unanswered and the choice is offered again.
    await _withdrawDecision(current);
    rethrow;
  }

  // 4. The commit. The only step that changes which key this device is, and
  //    it runs only once the enrolment has fully succeeded: the new key is
  //    registered, proved and granted by the time this line is reached.
  try {
    await keyStore.write(defaultWorkspaceId(current.userId), stagedKeys);
  } on Object {
    // The write failed, and whether it landed is not knowable from here: the
    // store may have taken the new key and then failed to say so. So the
    // store is asked.
    final stored = await _readBack(keyStore, current.userId);
    if (stored?.memberId == identity.memberId) {
      // The commit landed despite the error. The device is set up again, the
      // enrolment behind it succeeded, and the next activation finishes the
      // rest — so this attempt has done what it was asked to do.
      return;
    }
    if (stored?.memberId == current.identity.memberId) {
      // The old key is still the device's: the device is exactly as it was, so
      // the accusation stands unanswered and the choice is offered again.
      await _withdrawDecision(current);
    }
    // Anything else — a store that cannot be read, or one holding a key this
    // attempt did not write — leaves the outcome unknown. The decision stays:
    // withdrawing it would leave a device that *was* set up again with an
    // alarm nobody can settle, and the next refused POST takes the decision
    // back anyway.
    rethrow;
  }
}

/// Take the re-enrolment decision back on every Workspace of [current].
Future<void> _withdrawDecision(SyncStack current) async {
  for (final workspaceId in current.workspaceIds) {
    final client = await current.workspaceClientFactory(workspaceId);
    await client.withdrawReEnrolmentDecision();
  }
}

/// What the key store holds for [userId], or null when it cannot be read or
/// holds nothing.
Future<StoredDeviceKeys?> _readBack(DeviceKeyStore keyStore, String userId) async {
  try {
    return await keyStore.read(defaultWorkspaceId(userId));
  } on Object {
    return null;
  }
}

/// Thrown when a re-enrolment is asked for while one is already running.
///
/// **One attempt at a time.** The re-enrolment writes the device's key store,
/// and two attempts writing it at once leave the last write standing and the
/// other identity registered on the server with no key to answer for it. The
/// caller that asked for the second attempt is told, rather than being let
/// into a race it cannot see.
class ReEnrolmentAlreadyRunning implements Exception {
  const ReEnrolmentAlreadyRunning();

  @override
  String toString() => 'a re-enrolment is already running on this device';
}

/// One re-enrolment at a time on one device.
///
/// **The gate, and why the attempt needs one.** The re-enrolment writes the
/// device's key store, and the button that starts it belongs to a row while
/// the attempt belongs to the device: a second Workspace's row offers the same
/// choice, and a caller that is not the screen at all is offered one too. Two
/// attempts writing the key store at once leave the last write standing and
/// the other identity registered on the server with no key to answer for it.
///
/// The gate opens again when the attempt is over, whether it succeeded or
/// failed: a failed attempt has left the device as it was, and the choice is
/// still there.
class ReEnrolmentGate {
  bool _running = false;

  /// Run [attempt], or refuse because one is already running.
  Future<void> run(Future<void> Function() attempt) async {
    if (_running) throw const ReEnrolmentAlreadyRunning();
    _running = true;
    try {
      await attempt();
    } finally {
      _running = false;
    }
  }
}
