/// Every word the sync-health surface puts in front of a user, and nothing else.
///
/// **Copy only — no classification.** What class a stored code belongs to is
/// domain state and lives in `sync/sync_condition_class.dart`; this file answers
/// only what to *call* it, keyed by the same stored code. Keeping the two apart
/// is what lets the sync tier classify a condition without importing a screen,
/// which is the direction `CONTEXT.md` prescribes and the reverse of what
/// shipped first.
///
/// **Plain voice. No Jeeves register anywhere on this surface**, deliberately and
/// as a recorded rule (`docs/DESIGN.md` § Sync health). This is where a user
/// lands when they suspect something is broken; character in that moment reads
/// as evasive, and a valet's understatement about data the user is worried about
/// is the wrong instrument.
///
/// **The vocabulary is the user's.** They have Tasks, lists, devices; they
/// edited something, finished something, deleted something. They do not have
/// ops, envelopes, epochs, chains, attestations, quarantine, upstream, seqs,
/// author streams, Workspaces, prunes, HLCs, alarms or kinds — and are never
/// shown one. `sync_health_copy_test.dart` asserts the banned list against every
/// sentence here, because without it this decays the first time someone adds a
/// kind in a hurry.
///
/// **The device rule: name the device where its name resolves, say "another
/// device" where it does not, and never an id.** A row is about one author's
/// changes, and the author is a Device: where the user has named that device
/// the row says the name, and where they have not it says "another device" —
/// one neutral phrase, and the only way to say it. A member id and a device
/// node id are never shown, so the one place a machine string is shown at all
/// replaces them.
///
/// Pure Dart, no Flutter import: the sentences are asserted without pumping a
/// widget.
library;

import '../../sync/alarm_resolution.dart';
import '../../sync/chain_verifier.dart';
import '../../sync/hlc.dart';
import '../../sync/ids.dart';
import '../../sync/outbox_refusals.dart';
import '../../sync/sync_condition_class.dart';
import '../../sync/sync_health_detail.dart' show kFolderOversizeSkippedCode;
import '../../sync/sync_health_devices.dart';

/// The screen's own strings.
const String syncHealthScreenTitle = 'Sync';

/// Shown above the groups whenever nothing needs the user's attention. It is the
/// whole justification for a visible-but-calm indicator state: a user who has
/// never seen one needs the screen to tell them, in one plain sentence, that
/// this is worth reading and needs nothing from them.
const String syncHealthAllHandledExplanation =
    'Sync is working normally. These are things that happened along the way — '
    'none of them needs anything from you.';

const String syncHealthNeedsAttentionHeading = 'NEEDS ATTENTION';
const String syncHealthHandledHeading = 'HANDLED';

/// The tooltip on the calm indicator state. Same phrase as the state's name, so
/// the enum member, the tooltip and the explanation are one idea in three places.
const String syncHealthWorthKnowingTooltip = 'A few things worth knowing';

/// What the user is told about a stored alarm code.
///
/// An **exhaustive switch over the enum**, never a `Map` and never a `default`:
/// together with [classOfAlarmCode] it makes adding a kind without deciding both
/// what it is and what it says a compile error.
///
/// **[device] is the device the change was made on, when it is known.** Without
/// one the sentence is today's, unchanged; with one, the kinds that may name a
/// device do and the kinds that may not are left exactly as they were.
String sentenceForAlarmCode(String code, {ConditionDevice? device}) {
  final kind = integrityAlarmKindByCodeOrNull(code);
  if (kind == null) return syncHealthUnknownConditionSentence;
  if (device != null) {
    final naming = _sentenceNamingDevice(kind, device);
    if (naming != null) return naming;
  }
  return switch (kind) {
    // --- actionable -------------------------------------------------------
    IntegrityAlarmKind.authorChainGap =>
      'Some changes made on your other devices never reached this one.',
    IntegrityAlarmKind.ownWritesRollback =>
      "Changes you made on this device weren't saved to sync.",
    IntegrityAlarmKind.ownWriteRefusedPermanently =>
      "Something you did on this device can't be sent, and newer changes are "
          'stuck behind it.',
    IntegrityAlarmKind.segmentRolledBack =>
      'A file in your sync folder went back to an older version. Some changes '
          'may not sync until the file is restored.',
    IntegrityAlarmKind.folderSizeUnknown =>
      "The storage app that holds your sync folder doesn't tell Jeeves how "
          'large its files are, so folder sync has stopped. Choose a folder in '
          'a different storage app.',
    IntegrityAlarmKind.epochKeySetUnpublishable =>
      "This device couldn't finish moving your data onto a new encryption key.",

    // --- reported ---------------------------------------------------------
    IntegrityAlarmKind.ownWritesDivergence =>
      'Sync had a different copy of something you changed here. '
          "This device's copy was kept.",
    IntegrityAlarmKind.authorStreamReordered =>
      'Some changes arrived out of order. They have all been applied.',
    IntegrityAlarmKind.stalePrefixServed =>
      'Sync re-sent changes this device had already received.',
    IntegrityAlarmKind.controlChainFork =>
      'Your sync setup was changed in two places at once. One change was kept.',
    IntegrityAlarmKind.authorChainSlotCollision =>
      "Sync sent two different changes in one slot. The second wasn't applied.",
    IntegrityAlarmKind.pruneAttestationDivergence =>
      "Sync's summary of older changes doesn't match what this device kept. "
          "This device's copy was kept.",
    IntegrityAlarmKind.prevAuthorHashMismatch =>
      "Some changes don't follow on from what this device already has, so they "
          "weren't applied.",
    IntegrityAlarmKind.authorChainRewrite =>
      'Sync sent a changed copy of something this device already had. '
          'The original was kept.',
    IntegrityAlarmKind.authorChainFork =>
      'Two conflicting changes claim the same place in your history. '
          'Only one was applied.',
    IntegrityAlarmKind.duplicateOpIdDivergence =>
      'The same change arrived twice with different contents. '
          'The first was kept.',
    IntegrityAlarmKind.signatureInvalid =>
      "Some changes couldn't be confirmed as coming from your devices, so they "
          "weren't applied.",
    IntegrityAlarmKind.aeadFailure =>
      "Some changes couldn't be unlocked with your encryption key, so they "
          "weren't applied.",
    IntegrityAlarmKind.plaintextAtEncryptedEpoch =>
      'Some changes arrived unprotected when they should have been encrypted, '
          "so they weren't applied.",
    IntegrityAlarmKind.noLiveGrant =>
      'Some changes were made with access that has since been removed, so they '
          "weren't applied.",
  };
}

/// The sentence for a kind that may name the device the change was made on.
///
/// **An exhaustive switch over the enum, never a `default`**, like the sentence
/// beside it: a kind added without deciding whether it names a device is a
/// compile error rather than a sentence that quietly forgets.
///
/// **Null means the kind never names a device.** Either the author on the row
/// was never verified — a failed signature says nothing about who wrote the
/// bytes — or the change was this device's own, and the sentence already says
/// so. Naming a device there would assert the very thing the app just failed
/// to confirm.
String? _sentenceNamingDevice(
  IntegrityAlarmKind kind,
  ConditionDevice device,
) {
  final d = syncHealthDevicePhrase(device);
  return switch (kind) {
    IntegrityAlarmKind.authorChainGap =>
      'Some changes made on $d never reached this device.',
    IntegrityAlarmKind.authorStreamReordered =>
      'Some changes made on $d arrived out of order. They have all been '
          'applied.',
    IntegrityAlarmKind.prevAuthorHashMismatch =>
      "Some changes made on $d don't follow on from what this device already "
          "has, so they weren't applied.",
    IntegrityAlarmKind.authorChainRewrite =>
      'Sync sent a changed copy of something made on $d that this device '
          'already had. The original was kept.',
    IntegrityAlarmKind.authorChainFork =>
      'Two conflicting changes made on $d claim the same place in your '
          'history. Only one was applied.',
    IntegrityAlarmKind.duplicateOpIdDivergence =>
      'The same change made on $d arrived twice with different contents. '
          'The first was kept.',
    IntegrityAlarmKind.aeadFailure =>
      "Some changes made on $d couldn't be unlocked with your encryption key, "
          "so they weren't applied.",
    IntegrityAlarmKind.plaintextAtEncryptedEpoch =>
      'Some changes made on $d arrived unprotected when they should have been '
          "encrypted, so they weren't applied.",
    IntegrityAlarmKind.noLiveGrant =>
      'Some changes were made on $d with access that has since been removed, '
          "so they weren't applied.",
    IntegrityAlarmKind.pruneAttestationDivergence =>
      "Sync's summary of older changes made on $d doesn't match what this "
          "device kept. This device's copy was kept.",
    IntegrityAlarmKind.authorChainSlotCollision =>
      'Sync sent two different changes in one slot. The second, made on $d, '
          "wasn't applied.",

    // The author on the row was never verified, so there is no device to name.
    IntegrityAlarmKind.signatureInvalid => null,
    IntegrityAlarmKind.stalePrefixServed => null,

    // The author is this device, and the sentence already says so.
    IntegrityAlarmKind.ownWritesRollback => null,
    IntegrityAlarmKind.ownWriteRefusedPermanently => null,
    IntegrityAlarmKind.ownWritesDivergence => null,

    // A file went back, which says nothing about who wrote it.
    IntegrityAlarmKind.segmentRolledBack => null,

    // The condition is about the folder, not about another device.
    IntegrityAlarmKind.folderSizeUnknown => null,

    // No author on the row at all.
    IntegrityAlarmKind.controlChainFork => null,
    IntegrityAlarmKind.epochKeySetUnpublishable => null,
  };
}

/// The phrase that names a device, or says there is no name to show.
///
/// **The name alone.** A device's default name is the user's own — "Asha's
/// Pixel", "Chrome on macOS" — so a "your" in front of it reads as a
/// possessive on a possession, and the name is the whole answer.
///
/// **An id inside a name is hidden.** A name is the user's own text and may
/// carry an id — "Tablet a1b2…" — and no text on this surface may carry one.
/// **The peer's own id is hidden wherever it sits**, joined to other text or
/// not.
String syncHealthDevicePhrase(ConditionDevice device) => switch (device) {
      NamedPeerDevice(name: final name, memberIdHex: final memberIdHex) =>
        syncHealthTextWithoutIds(name, peerIdHex: memberIdHex),
      UnnamedPeerDevice() => syncHealthUnnamedDevicePhrase,
    };

/// The one neutral phrase for a device with no name to show.
///
/// There is exactly one, so a user reading two rows knows the second device is
/// the first one.
const String syncHealthUnnamedDevicePhrase = 'another device';

/// What a code this build has never heard of is called.
///
/// A store written by a newer build can hold one, and the honest thing to say is
/// that we do not know rather than to crash or to hide the row.
const String syncHealthUnknownConditionSentence =
    "Sync reported something this version of the app doesn't recognise.";

/// What the user is told about a refused item's stored reason.
///
/// Most reasons carry an alarm kind, and where they do the alarm's sentence is
/// the one to use — the two describe the same event from either side, and a
/// second wording for it would be a second claim to keep true. The ~20 codec and
/// certificate reasons that raise no alarm share one sentence: the app could not
/// read the bytes, which is all the user needs and all we honestly know.
///
/// **[device] is passed through** to the alarm's sentence: the refused change
/// and the accusation it raised are the same event from either side, so they
/// name the same device or neither does.
String sentenceForRefusalCode(String code, {ConditionDevice? device}) {
  if (code == kFolderOversizeSkippedCode) return syncHealthFolderOversizeSentence;
  final reason = syncRejectionReasonByCodeOrNull(code);
  if (reason == null) return syncHealthUnknownConditionSentence;
  final kind = alarmForRejection(reason);
  if (kind != null) return sentenceForAlarmCode(kind.code, device: device);
  return syncHealthUnreadableRefusalSentence;
}

const String syncHealthFolderOversizeSentence =
    "Some changes on this device are too large to put in the folder, so your other devices won't get them.";

const String syncHealthUnreadableRefusalSentence =
    "Some changes couldn't be read by this app, so they weren't applied.";

/// A change made here that this device itself refused to sync.
const String syncHealthRefusedLocalChangeSentence =
    "A change made on this device couldn't be synced, so your other devices won't get it.";

/// The words on the button that settles a condition.
///
/// **A button says what will happen, in the user's terms, and nothing else.**
/// The three decisions say three different things, so the kind decides the
/// wording: keeping this device's copy of a *divergence* is a refusal of the
/// other copy and nothing is re-sent, while keeping this device's copy of a
/// *rollback* is a re-send and says so.
///
/// The wording is the plan's draft and is on the author's sign-off list; the
/// test holds it to the same three rules as the sentences.
const String syncHealthTakeUpstreamLabel = 'Use the changes that arrived';
const String syncHealthKeepOursRollbackLabel = "Send this device's changes again";
const String syncHealthKeepOursDivergenceLabel = 'Never use the other copy';
const String syncHealthRejectPermanentlyLabel = 'Never apply these changes';

/// The button that sets this device up again under a new key.
///
/// **It says what happens, and it says it about this device.** The condition
/// it settles is one where the server holds a position under this device's
/// key that this device never wrote, so the answer is not "try again" but
/// "this device starts again, under a new key".
///
/// The wording is the plan's draft and is on the author's sign-off list, like
/// the labels beside it.
const String syncHealthReEnrolLabel = 'Set this device up for sync again';

/// What the dialog says before it asks for the passphrase.
///
/// It says what the condition is, what pressing the button will do, and what
/// will not happen — nothing is deleted — because a user asked to set a device
/// up again is entitled to know what that costs before typing their
/// passphrase.
///
/// The wording is the plan's draft and is on the author's sign-off list.
const String syncHealthReEnrolExplanation =
    'Sync has changes saved under this device that this device did not make. '
    'Enter your passphrase to set this device up again. Changes you made here '
    'that were not sent yet are sent afterwards. Nothing is deleted.';

/// The field's label.
const String syncHealthReEnrolPassphraseLabel = 'Passphrase';

/// The button that closes the dialog without doing anything.
const String syncHealthReEnrolCancelLabel = 'Cancel';

/// The button that goes ahead.
const String syncHealthReEnrolConfirmLabel = 'Set up again';

/// What the row says when the passphrase was not the right one.
///
/// **Nothing was changed**, and that is the whole message: the user is owed
/// the knowledge that their passphrase was not accepted rather than a guess at
/// what went wrong.
const String syncHealthReEnrolWrongPassphrase =
    'That passphrase is not the right one. Nothing was changed.';

/// What the row says when the device could not be set up again.
///
/// **It does not promise that nothing happened.** The attempt can fail after
/// the new key was registered on the server, and a key that was registered
/// there is a change the user cannot see from here. So the sentence says what
/// is true in every case — the device was not set up again — and what is left
/// to do.
const String syncHealthReEnrolFailed =
    'This device could not be set up again. Try again when you are online.';

/// What the row says when the device is already being set up again.
///
/// **Nothing failed.** The other attempt is doing the work, and this one has
/// nothing to add to it.
const String syncHealthReEnrolAlreadyRunning =
    'This device is already being set up again.';

/// The button on a refused change that stands on its own.
///
/// The same decision as [syncHealthRejectPermanentlyLabel], said the same way:
/// a refused change that raises no accusation of its own is settled on the
/// change, and the user is owed the same words for it.
const String syncHealthRejectRefusedItemLabel = syncHealthRejectPermanentlyLabel;

/// What the row says while a decision is still on its way.
///
/// The one case is *keep ours* on a rollback: the accusation is answered and
/// the changes are going back out. It is a transient state, and it is said
/// here rather than coloured — the indicator is the blue Syncing one, and amber
/// is spent on the calm state (docs/DESIGN.md § Sync health).
const String syncHealthResolutionInFlightSentence =
    "This device's changes are queued to be sent again.";

/// What the row says when a decision could not be finished.
///
/// The app could not carry the user's answer out — the write failed, or the
/// work the answer sets in motion could not be completed. **The condition is
/// still standing and the button is back**, so the row says the plain truth:
/// it did not happen, and trying again is what is left to do.
///
/// It says nothing about what failed and why: the reason belongs in the log,
/// and a sentence the user cannot act on is noise on a page they came to read.
const String syncHealthResolutionFailedSentence =
    "That couldn't be finished. Please try again.";

/// The words on the button that settles an alarm of this kind.
///
/// **Exhaustive over the decision, never a `default`**, like the sentences
/// beside it: a fourth decision without a wording is a compile error rather
/// than a button that says nothing.
///
/// The kind only matters where the wording does — keeping ours re-sends the
/// changes on a rollback and refuses the other copy on a divergence, and a
/// user who cannot tell those two apart has been given the wrong button.
String resolutionLabelForAlarmCode(String code, AlarmResolution resolution) {
  final kind = integrityAlarmKindByCodeOrNull(code);
  return switch (resolution) {
    AlarmResolution.tookUpstream => syncHealthTakeUpstreamLabel,
    AlarmResolution.keptOurs => switch (kind) {
        IntegrityAlarmKind.ownWritesDivergence =>
          syncHealthKeepOursDivergenceLabel,
        // Every other kind that offers "keep ours" is a rollback: the changes
        // have to be sent again, which is what the button says.
        _ => syncHealthKeepOursRollbackLabel,
      },
    AlarmResolution.rejectedPermanently => syncHealthRejectPermanentlyLabel,
    AlarmResolution.reEnrolled => syncHealthReEnrolLabel,
  };
}

/// What to call one of the device's two Workspaces, or the device itself, in the
/// user's own terms.
///
/// Null for an id this build does not recognise — a section with no honest label
/// shows no label at all, rather than a raw uuid.
String? syncWorkspaceLabelFor(String workspaceId, String userId) {
  if (workspaceId == defaultWorkspaceId(userId)) return 'TASKS AND LISTS';
  if (workspaceId == userPreferencesWorkspaceId(userId)) return 'SETTINGS';
  if (workspaceId == outboxRefusalScopeId) return 'THIS DEVICE';
  return null;
}

/// Vocabulary that must never reach this surface, asserted by test.
///
/// Matched as whole words, case-insensitively: "copy" contains "op" and is
/// perfectly good English.
const List<String> syncHealthBannedWords = [
  'op',
  'ops',
  'envelope',
  'envelopes',
  'epoch',
  'epochs',
  'chain',
  'chains',
  'attestation',
  'attestations',
  'quarantine',
  'quarantined',
  'upstream',
  // Both forms, because the match is by whole word: "seq" does not catch "seqs".
  'seq',
  'seqs',
  'author',
  'stream',
  'streams',
  'workspace',
  'workspaces',
  'prune',
  'pruned',
  'hlc',
  'alarm',
  'alarms',
  'kind',
  'kinds',
];

/// Phrasings that point at an unnamed single peer.
///
/// **"Another device" is not here, and that is the point.** The rule is one
/// phrase: where a device has no name to show, the row says "another device"
/// and nowhere else. These four point at a peer without saying which one *and*
/// without saying that there is no name to show — so they stay banned.
const List<String> syncHealthBannedDeviceReferences = [
  'one of your other devices',
  'a device that',
  'the other device',
  'a different device',
];

/// What an id is replaced with, in the one place a machine string is shown.
const String syncHealthHiddenIdMarker = '[id]';

/// The shape an id takes: a dashed UUID, or a run of exactly 32 hex
/// characters.
///
/// **A member id and a device node id are one of those two spellings by
/// construction** (`memberIdHexPattern`), so a detail string written by a
/// build this one has never seen is covered by the same rule.
///
/// The 32-hex run must stand alone: a longer hex run is a different thing
/// altogether, and redacting half of it would leave a shorter id on screen.
final RegExp syncHealthIdPattern = RegExp(
  r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
  r'|(?<![0-9a-f])[0-9a-f]{32}(?![0-9a-f])',
  caseSensitive: false,
);

/// [text] with every id-shaped token replaced by [syncHealthHiddenIdMarker].
///
/// **The stored evidence is untouched.** This is what the screen shows, not
/// what the engine wrote: the detail is still whole in the on-device database,
/// where an operator can read it.
///
/// **[peerIdHex] is the one id that is found wherever it sits.** The rule
/// below cannot see an id joined to other text — "cafe" followed by the
/// peer's own id is one long hex run, and a long run is left alone on purpose
/// — but where the id is known it is removed exactly, joined to other text or
/// not.
String syncHealthTextWithoutIds(String text, {String? peerIdHex}) {
  final peerPattern = peerIdHex == null ? null : _peerIdPattern(peerIdHex);
  final withoutPeer = peerPattern == null
      ? text
      : text.replaceAll(peerPattern, syncHealthHiddenIdMarker);
  return withoutPeer.replaceAll(syncHealthIdPattern, syncHealthHiddenIdMarker);
}

/// The peer's own id, in every spelling it takes, as a pattern that finds it
/// wherever it sits.
///
/// **No standalone-run rule here, and no lookaround.** The id is known, so it
/// is removed exactly — joined to other text or not. The rule in
/// [syncHealthIdPattern] is about telling an id apart from an unrelated hex
/// run, and there is nothing to tell apart when the id is in hand.
///
/// `null` when [memberIdHex] is not an id at all, so a malformed one leaves
/// the text to the general rule rather than searching for nonsense.
RegExp? _peerIdPattern(String memberIdHex) {
  final hex = memberIdHex.toLowerCase();
  if (!memberIdHexPattern.hasMatch(hex)) return null;
  final dashed = '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  return RegExp(
    '${RegExp.escape(hex)}|${RegExp.escape(dashed)}',
    caseSensitive: false,
  );
}

/// First-person and address markers of the Jeeves register, which this surface
/// deliberately opts out of.
const List<String> syncHealthBannedVoiceMarkers = [
  'i',
  'me',
  'my',
  'sir',
];
