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
/// **The device rule: name *this* device, or name a set, or name nobody — never
/// an anonymous singular peer.** "Another device" is uninformative exactly where
/// a name exists to be shown, so it is not written here at all and there is no
/// rejected string to retire when device naming (#669) lands. Holding the first
/// drafts against this rule caught two of them breaking it, which is why it is a
/// test rather than a paragraph.
///
/// Pure Dart, no Flutter import: the sentences are asserted without pumping a
/// widget.
library;

import '../../sync/alarm_resolution.dart';
import '../../sync/chain_verifier.dart';
import '../../sync/ids.dart';
import '../../sync/sync_condition_class.dart';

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
String sentenceForAlarmCode(String code) {
  final kind = integrityAlarmKindByCodeOrNull(code);
  if (kind == null) return syncHealthUnknownConditionSentence;
  return switch (kind) {
    // --- actionable -------------------------------------------------------
    IntegrityAlarmKind.authorChainGap =>
      'Some changes made on your other devices never reached this one.',
    IntegrityAlarmKind.ownWritesRollback =>
      "Changes you made on this device weren't saved to sync.",
    IntegrityAlarmKind.ownWriteRefusedPermanently =>
      "Something you did on this device can't be sent, and newer changes are "
          'stuck behind it.',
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
String sentenceForRefusalCode(String code) {
  final reason = syncRejectionReasonByCodeOrNull(code);
  if (reason == null) return syncHealthUnknownConditionSentence;
  final kind = alarmForRejection(reason);
  if (kind != null) return sentenceForAlarmCode(kind.code);
  return syncHealthUnreadableRefusalSentence;
}

const String syncHealthUnreadableRefusalSentence =
    "Some changes couldn't be read by this app, so they weren't applied.";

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

/// What to call one of the device's two Workspaces, in the user's own terms.
///
/// Null for an id this build does not recognise — a section with no honest label
/// shows no label at all, rather than a raw uuid.
String? syncWorkspaceLabelFor(String workspaceId, String userId) {
  if (workspaceId == defaultWorkspaceId(userId)) return 'TASKS AND LISTS';
  if (workspaceId == userPreferencesWorkspaceId(userId)) return 'SETTINGS';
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
/// The author's rule is that "another device" is uninformative precisely where a
/// name exists to be shown. Naming *this* device needs no lookup, and naming a
/// set ("your other devices") makes no singular claim to be uninformative about
/// — so both stay, and only the anonymous singular is banned.
const List<String> syncHealthBannedDeviceReferences = [
  'another device',
  'one of your other devices',
  'a device that',
  'the other device',
  'a different device',
];

/// First-person and address markers of the Jeeves register, which this surface
/// deliberately opts out of.
const List<String> syncHealthBannedVoiceMarkers = [
  'i',
  'me',
  'my',
  'sir',
];
