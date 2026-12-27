/// Every sentence the sync-health screen can say, held against the three rules
/// that make it sayable.
///
/// These are rules that decay silently: a kind added in a hurry picks up the
/// vocabulary of the code that raises it, and a sentence written for a device
/// with no name reads well right up until you ask which one. Holding the
/// drafts against the device rule caught two of them breaking it before a line
/// of the screen existed, which is why all three live here rather than in a
/// paragraph.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/screens/sync_health/sync_health_copy.dart';
import 'package:jeeves/screens/sync_health/sync_health_screen.dart';
import 'package:jeeves/sync/alarm_resolution.dart';
import 'package:jeeves/sync/chain_verifier.dart';
import 'package:jeeves/sync/envelope.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/outbox_refusals.dart';
import 'package:jeeves/sync/sync_condition_class.dart';
import 'package:jeeves/sync/sync_health_detail.dart';
import 'package:jeeves/sync/sync_health_devices.dart';

/// A peer's id, in the 32-hex spelling a clock carries.
const String _peerIdHex = '0123456789abcdef0123456789abcdef';

/// The same peer's id, in the dashed UUID spelling a header carries.
const String _peerIdDashed = '01234567-89ab-cdef-0123-456789abcdef';

/// The same peer's id, in upper case.
const String _peerIdUpper = '0123456789ABCDEF0123456789ABCDEF';

/// Another device's id — one that is not the peer's own.
const String _otherIdHex = 'fedcba9876543210fedcba9876543210';

/// The same other device's id, in the dashed UUID spelling.
const String _otherIdDashed = 'fedcba98-7654-3210-fedc-ba9876543210';

/// Every string this surface can put in front of a user.
///
/// **Each sentence is listed in every form it can take**: with no device at
/// all, with a named device, and with a device that has no name to show. A
/// rule that holds for one form and not another is a rule that decays the
/// first time a device is named on the screen.
List<({String where, String text, ConditionDevice? device})> _everySentence() => [
      (
        where: 'screen title',
        text: syncHealthScreenTitle,
        device: null,
      ),
      (
        where: 'first-run explanation',
        text: syncHealthAllHandledExplanation,
        device: null,
      ),
      (
        where: 'needs-attention heading',
        text: syncHealthNeedsAttentionHeading,
        device: null,
      ),
      (
        where: 'handled heading',
        text: syncHealthHandledHeading,
        device: null,
      ),
      (
        where: 'worthKnowing tooltip',
        text: syncHealthWorthKnowingTooltip,
        device: null,
      ),
      (
        where: 'unknown condition',
        text: syncHealthUnknownConditionSentence,
        device: null,
      ),
      (
        where: 'unreadable refusal',
        text: syncHealthUnreadableRefusalSentence,
        device: null,
      ),
      (
        where: 'refused local change',
        text: syncHealthRefusedLocalChangeSentence,
        device: null,
      ),
      (
        where: 'refused item reject',
        text: syncHealthRejectRefusedItemLabel,
        device: null,
      ),
      (
        where: 'resolution in flight',
        text: syncHealthResolutionInFlightSentence,
        device: null,
      ),
      (
        where: 'resolution failed',
        text: syncHealthResolutionFailedSentence,
        device: null,
      ),
      (
        where: 're-enrol label',
        text: syncHealthReEnrolLabel,
        device: null,
      ),
      (
        where: 're-enrol explanation',
        text: syncHealthReEnrolExplanation,
        device: null,
      ),
      (
        where: 're-enrol passphrase label',
        text: syncHealthReEnrolPassphraseLabel,
        device: null,
      ),
      (
        where: 're-enrol cancel',
        text: syncHealthReEnrolCancelLabel,
        device: null,
      ),
      (
        where: 're-enrol confirm',
        text: syncHealthReEnrolConfirmLabel,
        device: null,
      ),
      (
        where: 're-enrol wrong passphrase',
        text: syncHealthReEnrolWrongPassphrase,
        device: null,
      ),
      (
        where: 're-enrol failed',
        text: syncHealthReEnrolFailed,
        device: null,
      ),
      (
        where: 're-enrol already running',
        text: syncHealthReEnrolAlreadyRunning,
        device: null,
      ),
      for (final kind in IntegrityAlarmKind.values)
        (
          where: kind.code,
          text: sentenceForAlarmCode(kind.code),
          device: null,
        ),
      for (final kind in IntegrityAlarmKind.values)
        for (final resolution in resolutionsForAlarm(kind))
          (
            where: '${kind.code}/${resolution.code}',
            text: resolutionLabelForAlarmCode(kind.code, resolution),
            device: null,
          ),
      for (final reason in SyncRejectionReason.values)
        if (syncConditionClassOfRefusal(reason) != SyncConditionClass.transient)
          (
            where: reason.code,
            text: sentenceForRefusalCode(reason.code),
            device: null,
          ),
      for (final kind in IntegrityAlarmKind.values)
        (
          where: '${kind.code}/named',
          text: sentenceForAlarmCode(
            kind.code,
            device: const NamedPeerDevice('Kitchen Tablet', _peerIdHex),
          ),
          device: const NamedPeerDevice('Kitchen Tablet', _peerIdHex),
        ),
      for (final kind in IntegrityAlarmKind.values)
        (
          where: '${kind.code}/unnamed',
          text: sentenceForAlarmCode(
            kind.code,
            device: const UnnamedPeerDevice(),
          ),
          device: const UnnamedPeerDevice(),
        ),
      for (final reason in SyncRejectionReason.values)
        if (syncConditionClassOfRefusal(reason) != SyncConditionClass.transient)
          (
            where: '${reason.code}/named',
            text: sentenceForRefusalCode(
              reason.code,
              device: const NamedPeerDevice('Kitchen Tablet', _peerIdHex),
            ),
            device: const NamedPeerDevice('Kitchen Tablet', _peerIdHex),
          ),
      for (final reason in SyncRejectionReason.values)
        if (syncConditionClassOfRefusal(reason) != SyncConditionClass.transient)
          (
            where: '${reason.code}/unnamed',
            text: sentenceForRefusalCode(
              reason.code,
              device: const UnnamedPeerDevice(),
            ),
            device: const UnnamedPeerDevice(),
          ),
    ];

/// The kinds whose author was verified, and so may be named.
const List<IntegrityAlarmKind> _kindsThatNameADevice = [
  IntegrityAlarmKind.authorChainGap,
  IntegrityAlarmKind.authorStreamReordered,
  IntegrityAlarmKind.prevAuthorHashMismatch,
  IntegrityAlarmKind.authorChainRewrite,
  IntegrityAlarmKind.authorChainFork,
  IntegrityAlarmKind.duplicateOpIdDivergence,
  IntegrityAlarmKind.aeadFailure,
  IntegrityAlarmKind.plaintextAtEncryptedEpoch,
  IntegrityAlarmKind.noLiveGrant,
  IntegrityAlarmKind.pruneAttestationDivergence,
  IntegrityAlarmKind.authorChainSlotCollision,
];

/// The kinds that never name a device: the author was never verified, or the
/// author is this device, or the row carries no author at all.
const List<IntegrityAlarmKind> _kindsThatNeverNameADevice = [
  IntegrityAlarmKind.signatureInvalid,
  IntegrityAlarmKind.stalePrefixServed,
  IntegrityAlarmKind.ownWritesRollback,
  IntegrityAlarmKind.ownWriteRefusedPermanently,
  IntegrityAlarmKind.ownWritesDivergence,
  IntegrityAlarmKind.segmentRolledBack,
  IntegrityAlarmKind.folderSizeUnknown,
  IntegrityAlarmKind.controlChainFork,
  IntegrityAlarmKind.epochKeySetUnpublishable,
];

bool _containsWord(String haystack, String word) =>
    RegExp('\\b${RegExp.escape(word)}\\b', caseSensitive: false)
        .hasMatch(haystack);

void main() {
  group('every kind is accounted for', () {
    test('U1 each kind has a class and a non-empty sentence', () {
      for (final kind in IntegrityAlarmKind.values) {
        expect(
          sentenceForAlarmCode(kind.code),
          isNotEmpty,
          reason: '${kind.code} has no sentence',
        );
        expect(
          sentenceForAlarmCode(kind.code),
          isNot(syncHealthUnknownConditionSentence),
          reason: '${kind.code} fell through to the unknown-code sentence',
        );
        expect(classOfAlarmCode(kind.code), syncConditionClassOf(kind));
      }
    });

    test('U1b every sentence is a sentence, not a label', () {
      // The author's direction was per-kind description, not three generic
      // resolution labels reused across eight kinds — so a duplicate is a
      // regression toward the shape that was rejected.
      final sentences = [
        for (final kind in IntegrityAlarmKind.values) sentenceForAlarmCode(kind.code),
      ];
      expect(sentences.toSet(), hasLength(sentences.length),
          reason: 'two kinds share a sentence, so one of them is not described');
      for (final sentence in sentences) {
        expect(sentence, endsWith('.'));
        expect(sentence.split(' ').length, greaterThan(4));
      }
    });

    test('U2 an unknown stored code renders, and never throws', () {
      expect(
        () => sentenceForAlarmCode('invented_by_a_later_build'),
        returnsNormally,
      );
      expect(
        sentenceForAlarmCode('invented_by_a_later_build'),
        syncHealthUnknownConditionSentence,
      );
      expect(
        classOfAlarmCode('invented_by_a_later_build'),
        SyncConditionClass.reported,
        reason: 'a code we cannot classify carries no evidence that anything of '
            "the user's is stuck, so calling it an error would be unsupported",
      );
      expect(
        sentenceForRefusalCode('invented_by_a_later_build'),
        syncHealthUnknownConditionSentence,
      );
      expect(
        classOfRefusalCode('invented_by_a_later_build'),
        SyncConditionClass.reported,
      );
    });

    test('every reportable refusal reason has a sentence too', () {
      for (final reason in SyncRejectionReason.values) {
        if (syncConditionClassOfRefusal(reason) == SyncConditionClass.transient) {
          continue;
        }
        expect(
          sentenceForRefusalCode(reason.code),
          isNotEmpty,
          reason: '${reason.code} has no sentence',
        );
        expect(
          sentenceForRefusalCode(reason.code),
          isNot(syncHealthUnknownConditionSentence),
          reason: '${reason.code} is a code we know and should describe',
        );
      }
    });
  });

  group('a change this device refused to sync', () {
    SyncHealthCondition refusedUnder(String workspaceId) => SyncHealthCondition(
          workspaceId: workspaceId,
          source: SyncConditionSource.refusedItem,
          code: SyncRejectionReason.preferenceValueWithoutKey.code,
          firstSeenAt: DateTime.utc(2026, 12, 1),
          lastSeenAt: DateTime.utc(2026, 12, 1),
          occurrenceCount: 1,
          reAdmitted: false,
          rowId: 1,
        );

    test('is headed by this device', () {
      expect(syncWorkspaceLabelFor(outboxRefusalScopeId, 'any-user'),
          'THIS DEVICE');
    });

    test('is told as something that did not sync, not as something unreadable',
        () {
      expect(sentenceForCondition(refusedUnder(outboxRefusalScopeId)),
          syncHealthRefusedLocalChangeSentence);
      expect(sentenceForCondition(refusedUnder('another-scope')),
          syncHealthUnreadableRefusalSentence);
    });
  });

  group('a decision says what it will do', () {
    test('every offered decision has a label', () {
      for (final kind in IntegrityAlarmKind.values) {
        for (final resolution in resolutionsForAlarm(kind)) {
          expect(
            resolutionLabelForAlarmCode(kind.code, resolution),
            isNotEmpty,
            reason: '${kind.code} offers ${resolution.code} with no wording',
          );
        }
      }
    });

    test('no wording offers a dismiss', () {
      // Silence is not an outcome. A condition is settled by a decision, and a
      // button that made it go away without saying what was decided would be
      // the exact thing this screen exists to replace.
      for (final kind in IntegrityAlarmKind.values) {
        for (final resolution in resolutionsForAlarm(kind)) {
          expect(
            resolutionLabelForAlarmCode(kind.code, resolution).toLowerCase(),
            isNot(contains('dismiss')),
            reason: '${kind.code} offers a dismiss',
          );
        }
      }
      for (final text in [
        syncHealthRejectRefusedItemLabel,
        syncHealthResolutionInFlightSentence,
        syncHealthReEnrolLabel,
        syncHealthReEnrolExplanation,
        syncHealthReEnrolWrongPassphrase,
        syncHealthReEnrolFailed,
        syncHealthReEnrolAlreadyRunning,
      ]) {
        expect(text.toLowerCase(), isNot(contains('dismiss')));
      }
    });

    test('the two "keep ours" decisions say different things', () {
      // One re-sends this device's changes; the other refuses the other copy
      // and sends nothing. A user who cannot tell them apart has been given
      // the wrong button.
      expect(
        resolutionLabelForAlarmCode(
          IntegrityAlarmKind.ownWritesRollback.code,
          AlarmResolution.keptOurs,
        ),
        isNot(
          resolutionLabelForAlarmCode(
            IntegrityAlarmKind.ownWritesDivergence.code,
            AlarmResolution.keptOurs,
          ),
        ),
      );
    });
  });

  group('U3 the vocabulary is the user\'s', () {
    test('no banned word reaches any sentence', () {
      for (final sentence in _everySentence()) {
        for (final word in syncHealthBannedWords) {
          expect(
            _containsWord(sentence.text, word),
            isFalse,
            reason: '"${sentence.where}" says "$word": ${sentence.text}',
          );
        }
      }
    });

    test('no sentence carries a machine code', () {
      final snakeCase = RegExp(r'\b[a-z]+_[a-z_]+\b');
      for (final sentence in _everySentence()) {
        expect(
          snakeCase.hasMatch(sentence.text),
          isFalse,
          reason: '"${sentence.where}" leaks a raw code: ${sentence.text}',
        );
      }
    });

    test('no sentence names an anonymous singular peer', () {
      // **One phrase, and only one.** Where a device has no name to show, the
      // row says "another device"; the four phrasings below point at a peer
      // without saying which one *and* without saying that there is no name to
      // show, so they stay banned. A collective makes no singular claim to be
      // uninformative about, so "your other devices" stays.
      for (final sentence in _everySentence()) {
        for (final phrase in syncHealthBannedDeviceReferences) {
          expect(
            sentence.text.toLowerCase().contains(phrase),
            isFalse,
            reason: '"${sentence.where}" points at an unnamed device: '
                '${sentence.text}',
          );
        }
      }
    });

    test('only a device with no name is called "another device"', () {
      // The neutral phrase is what says "there is a device and I cannot name
      // it". Anywhere else it is a vague way of writing a name that exists.
      for (final sentence in _everySentence()) {
        if (sentence.device is UnnamedPeerDevice) continue;
        expect(
          sentence.text.toLowerCase().contains(syncHealthUnnamedDevicePhrase),
          isFalse,
          reason: '"${sentence.where}" says "another device" without a device '
              'that has no name: ${sentence.text}',
        );
      }
    });

    test('no sentence carries an id', () {
      // A member id and a device node id are both a dashed UUID or a run of 32
      // hex characters, so one pattern covers every spelling of one.
      for (final sentence in _everySentence()) {
        expect(
          syncHealthIdPattern.hasMatch(sentence.text),
          isFalse,
          reason: '"${sentence.where}" leaks an id: ${sentence.text}',
        );
      }
    });

    test('E3 no sentence speaks in the Jeeves register', () {
      // The first surface that deliberately opts out. A future contributor
      // reintroducing the persona here has to delete this test to do it.
      for (final sentence in _everySentence()) {
        for (final marker in syncHealthBannedVoiceMarkers) {
          expect(
            _containsWord(sentence.text, marker),
            isFalse,
            reason: '"${sentence.where}" is in Jeeves voice: ${sentence.text}',
          );
        }
        expect(sentence.text, isNot(contains('!')));
      }
    });
  });

  group('the device a change was made on', () {
    test('a named device is named in the sentence', () {
      for (final kind in _kindsThatNameADevice) {
        final named = sentenceForAlarmCode(
          kind.code,
          device: const NamedPeerDevice('Kitchen Tablet', _peerIdHex),
        );
        expect(
          named,
          contains('Kitchen Tablet'),
          reason: '${kind.code} does not name the device',
        );
        expect(
          named,
          isNot(contains(syncHealthUnnamedDevicePhrase)),
          reason: '${kind.code} names a device it has a name for',
        );
      }
    });

    test('a device with no name is one neutral phrase', () {
      for (final kind in _kindsThatNameADevice) {
        final unnamed = sentenceForAlarmCode(
          kind.code,
          device: const UnnamedPeerDevice(),
        );
        expect(
          unnamed,
          contains(syncHealthUnnamedDevicePhrase),
          reason: '${kind.code} does not say the device has no name',
        );
        expect(
          unnamed,
          isNot(contains('Kitchen Tablet')),
          reason: '${kind.code} named a device it has no name for',
        );
      }
    });

    test('a kind that may not name a device says the same thing either way', () {
      // A failed signature says nothing about who wrote the bytes, and this
      // device's own changes are already named as such. Naming a device there
      // would assert the very thing the app just failed to confirm.
      for (final kind in _kindsThatNeverNameADevice) {
        expect(
          sentenceForAlarmCode(
            kind.code,
            device: const NamedPeerDevice('Kitchen Tablet', _peerIdHex),
          ),
          sentenceForAlarmCode(kind.code),
          reason: '${kind.code} names a device',
        );
        expect(
          sentenceForAlarmCode(
            kind.code,
            device: const UnnamedPeerDevice(),
          ),
          sentenceForAlarmCode(kind.code),
          reason: '${kind.code} names a device',
        );
      }
    });

    test('the unknown code and the unreadable refusal ignore the device', () {
      expect(
        sentenceForAlarmCode('invented_by_a_later_build',
            device: const NamedPeerDevice('Kitchen Tablet', _peerIdHex)),
        syncHealthUnknownConditionSentence,
      );
      expect(
        sentenceForRefusalCode('invented_by_a_later_build',
            device: const NamedPeerDevice('Kitchen Tablet', _peerIdHex)),
        syncHealthUnknownConditionSentence,
      );
      expect(
        sentenceForRefusalCode(
          SyncRejectionReason.truncatedEnvelope.code,
          device: const NamedPeerDevice('Kitchen Tablet', _peerIdHex),
        ),
        syncHealthUnreadableRefusalSentence,
      );
    });

    test('every kind is in one list or the other', () {
      // The two lists are what the sentences are written from, so a kind in
      // neither is a kind with no sentence at all.
      expect(
        {..._kindsThatNameADevice, ..._kindsThatNeverNameADevice},
        {...IntegrityAlarmKind.values},
      );
      expect(
        {..._kindsThatNameADevice}
            .intersection({..._kindsThatNeverNameADevice}),
        isEmpty,
      );
    });

    test('a sentence without a device is today\'s sentence, unchanged', () {
      for (final kind in IntegrityAlarmKind.values) {
        expect(
          sentenceForAlarmCode(kind.code),
          isNot(contains(syncHealthUnnamedDevicePhrase)),
          reason: '${kind.code} names a device it was never told about',
        );
        expect(
          sentenceForAlarmCode(kind.code),
          isNot(contains('Kitchen Tablet')),
          reason: '${kind.code} names a device it was never told about',
        );
      }
    });

    test('the device phrase is the name alone', () {
      expect(
        syncHealthDevicePhrase(const NamedPeerDevice("Asha's Pixel", _peerIdHex)),
        "Asha's Pixel",
      );
      expect(
        syncHealthDevicePhrase(const UnnamedPeerDevice()),
        syncHealthUnnamedDevicePhrase,
      );
    });

    test('a name that carries an id shows the id hidden', () {
      // A name is the user's own text and may be anything, including an id.
      // No text on this surface may carry one. This id belongs to another
      // device, so only the general rule can catch it.
      expect(
        syncHealthDevicePhrase(
          const NamedPeerDevice('Tablet $_otherIdHex', _peerIdHex),
        ),
        'Tablet $syncHealthHiddenIdMarker',
      );
    });

    test('a name that carries an id is named nowhere in the sentence', () {
      final sentence = sentenceForAlarmCode(
        IntegrityAlarmKind.authorChainGap.code,
        device: const NamedPeerDevice('Tablet $_otherIdDashed', _peerIdHex),
      );

      expect(sentence, contains('Tablet $syncHealthHiddenIdMarker'));
      expect(sentence, isNot(contains(_otherIdDashed)));
      expect(sentence, isNot(contains(memberIdToHex(_otherIdDashed))));
    });

    test('the peer\'s own id is hidden even when it is joined to other text',
        () {
      // "cafe" and the id are one long hex run, and a long run is left alone
      // on purpose — but this id is the peer's own, so it goes.
      expect(
        syncHealthDevicePhrase(
          const NamedPeerDevice('cafe$_peerIdHex', _peerIdHex),
        ),
        'cafe$syncHealthHiddenIdMarker',
      );
    });

    test('the peer\'s own id is hidden in every spelling', () {
      expect(
        syncHealthDevicePhrase(
          const NamedPeerDevice('cafe$_peerIdDashed', _peerIdHex),
        ),
        'cafe$syncHealthHiddenIdMarker',
      );
      expect(
        syncHealthDevicePhrase(
          const NamedPeerDevice('cafe$_peerIdUpper', _peerIdHex),
        ),
        'cafe$syncHealthHiddenIdMarker',
      );
    });

    test('a name that carries the peer\'s own id is named nowhere in the '
        'sentence', () {
      final sentence = sentenceForAlarmCode(
        IntegrityAlarmKind.authorChainGap.code,
        device: const NamedPeerDevice('cafe$_peerIdHex', _peerIdHex),
      );

      expect(sentence, contains(syncHealthHiddenIdMarker));
      expect(sentence, isNot(contains(_peerIdHex)));
      expect(sentence, isNot(contains(_peerIdDashed)));
    });
  });

  group('an id never reaches the screen', () {
    const dashed = '01234567-89ab-cdef-0123-456789abcdef';
    const hex = '0123456789abcdef0123456789abcdef';

    test('a dashed id is hidden', () {
      expect(
        syncHealthTextWithoutIds('member $dashed held no live Grant'),
        'member $syncHealthHiddenIdMarker held no live Grant',
      );
    });

    test('the 32-hex spelling is hidden', () {
      expect(
        syncHealthTextWithoutIds('member $hex held no live Grant'),
        'member $syncHealthHiddenIdMarker held no live Grant',
      );
    });

    test('an upper-case id is hidden', () {
      expect(
        syncHealthTextWithoutIds('member ${dashed.toUpperCase()}'),
        'member $syncHealthHiddenIdMarker',
      );
    });

    test('the rest of the detail is kept', () {
      expect(
        syncHealthTextWithoutIds('member $dashed held no live Grant at seq 12'),
        'member $syncHealthHiddenIdMarker held no live Grant at seq 12',
      );
    });

    test('a longer hex run is not an id', () {
      // Redacting half of it would leave a shorter id on screen, which is
      // the failure this rule exists to prevent.
      final longer = 'a' * 64;
      expect(syncHealthTextWithoutIds(longer), longer);
    });

    test('a known id is hidden even when it is joined to other hex text', () {
      // The general rule leaves a long hex run alone on purpose, so an id
      // joined to other text takes the id itself to be found.
      expect(
        syncHealthTextWithoutIds(
          'op hlc member cafe$_peerIdHex is not the header author',
          peerIdHex: _peerIdHex,
        ),
        'op hlc member cafe$syncHealthHiddenIdMarker is not the header author',
      );
    });

    test('a longer hex run is not the peer\'s id', () {
      final longer = 'a' * 64;
      expect(
        syncHealthTextWithoutIds(longer, peerIdHex: _peerIdHex),
        longer,
      );
    });

    test('plain text is untouched', () {
      expect(
        syncHealthTextWithoutIds('the log was short that day'),
        'the log was short that day',
      );
    });

    test('the marker is not a machine word', () {
      expect(
        RegExp(r'\b[a-z]+_[a-z_]+\b').hasMatch(syncHealthHiddenIdMarker),
        isFalse,
      );
    });
  });
}
