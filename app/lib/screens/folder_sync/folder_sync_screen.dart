/// Sync through a folder: choose the folder, pair the other devices, turn it off.
///
/// Opt-in and pushed from Settings, for a device that is not signed in. Choosing a
/// folder goes through a confirmation that the folder is not encrypted — accepted
/// before anything is written — and the screen says so permanently.
///
/// One plugin at a time (#914): Settings offers this only where the vault and the
/// account are not in use, and hides both of theirs while this is on
/// ([folderSyncOfferFor]).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/session_gate.dart';
import '../../providers/folder_sync_provider.dart';
import '../../sync/chain_verifier.dart' show IntegrityAlarmKind;
import '../../sync/folder/folder_refusal.dart';
import '../../sync/folder/folder_setup.dart';
import '../../sync/folder/segment_folder_factory.dart' show folderLocationForDisplay;
import '../../sync/folder/segment_folder.dart' show FolderSizeUnknown;
import '../../sync/folder_sync_controller.dart';
import '../sync_health/sync_health_copy.dart' show sentenceForAlarmCode;

/// The wording the person accepts before a folder is used.
const String folderNotEncryptedWarning =
    'Jeeves does not encrypt this folder. Anyone who can open it can read your '
    'tasks and notes: other apps with storage access, the company that runs your '
    'file sync service, or anyone who gets a copy. Jeeves can tell if someone '
    'changes them, but cannot stop them reading them. Things you delete later '
    'stay readable in its files.';

const String folderTurnOffNotice =
    'The files already in the folder stay there, and on every device your file '
    'sync service has copied them to, until you delete them.';

/// What Settings shows for folder sync.
enum FolderSyncOffer {
  /// Nothing: the device may not use a folder right now.
  none,

  /// The tile that starts it.
  offer,

  /// The tile that opens the screen for a folder that is on.
  manage,
}

/// What Settings shows for folder sync, and — by the same inputs — what it hides.
///
/// Folder sync runs on a device that is signed out, has never enrolled and is not
/// running the vault, so it is offered only there. While it is on, the screen is reachable whatever
/// else has happened, because it is where it is turned off. The caller hides the
/// vault tile and the sign-in tile while the result is [FolderSyncOffer.manage].
FolderSyncOffer folderSyncOfferFor({
  required SessionGate gate,
  required bool platformAvailable,
  required bool folderOn,
  required bool neverEnrolled,
  required bool vaultKnown,
  required bool vaultOn,
}) {
  if (!platformAvailable) return FolderSyncOffer.none;
  if (folderOn) return FolderSyncOffer.manage;
  if (gate != SessionGate.signedOut || !neverEnrolled) return FolderSyncOffer.none;
  if (!vaultKnown || vaultOn) return FolderSyncOffer.none;
  return FolderSyncOffer.offer;
}

class FolderSyncScreen extends ConsumerStatefulWidget {
  const FolderSyncScreen({super.key});

  static const String routePath = '/settings/folder-sync';

  @override
  ConsumerState<FolderSyncScreen> createState() => _FolderSyncScreenState();
}

class _FolderSyncScreenState extends ConsumerState<FolderSyncScreen> {
  bool _busy = false;
  String? _message;

  Future<bool> _confirm({
    required String title,
    required String body,
    required String action,
    required Key actionKey,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(body),
          // Long text on a small screen must not be cut off.
          scrollable: true,
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            TextButton(
              key: actionKey,
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    // The container is taken before the await: the screen may be gone by the
    // time the action returns, and `ref` cannot be used after that.
    final container = ProviderScope.containerOf(context);
    try {
      await action();
    } on FolderSyncRefusal catch (refusal) {
      _message = refusal.message;
    } on FolderSizeUnknown {
      _message = sentenceForAlarmCode(IntegrityAlarmKind.folderSizeUnknown.code);
    } on Object catch (error) {
      debugPrint('folder sync: $error');
      _message = 'Something went wrong. Try again.';
    }
    container.invalidate(folderSyncSummaryProvider);
    container.invalidate(folderBindingActiveProvider);
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _chooseFolder() async {
    final accepted = await _confirm(
      title: 'This folder is not encrypted',
      body: folderNotEncryptedWarning,
      action: 'I understand, choose a folder',
      actionKey: const Key('folder_sync_accept_unencrypted'),
    );
    if (!accepted || !mounted) return;
    await _pickAndTurnOn();
  }

  /// Show the picker and turn folder sync on in what was chosen; cancelling
  /// changes nothing. The warning has been accepted by then: just now, or when
  /// the folder that is on was chosen, and any other folder is refused.
  Future<void> _pickAndTurnOn() => _run(() async {
        final location = await ref.read(folderPlatformProvider).pickFolder();
        if (location == null) return;
        final controller = await ref.read(folderSyncControllerProvider.future);
        await controller.turnOn(
          location: location,
          acknowledgedUnencrypted: true,
        );
      });

  Future<void> _pair(FolderMemberCandidate member, FolderSyncSummary summary) async {
    final accepted = await _confirm(
      title: 'Pair with ${member.deviceLabel}?',
      body: 'On ${member.deviceLabel}, check that its key fingerprint reads '
          '${member.fingerprint}. Then pair only if it matches.\n\n'
          'This device\'s fingerprint is ${summary.fingerprint}; check that '
          '${member.deviceLabel} shows the same when you pair there.\n\n'
          'If ${member.deviceLabel} can no longer show its fingerprint, for '
          'example because you reinstalled Jeeves, compare with a fingerprint '
          'you noted from its folder sync screen earlier. If you have none, you '
          'can pair without comparing, but that trusts everyone who can write '
          'to this folder.',
      action: 'Pair',
      actionKey: const Key('folder_sync_confirm_pair'),
    );
    final shownKey = member.signPublicKey;
    if (!accepted || !mounted || shownKey == null) return;
    await _run(() async {
      final controller = await ref.read(folderSyncControllerProvider.future);
      await controller.pair(member.memberId, shownKey);
    });
  }

  Future<void> _turnOff() async {
    final accepted = await _confirm(
      title: 'Turn off folder sync?',
      body: folderTurnOffNotice,
      action: 'Turn off',
      actionKey: const Key('folder_sync_confirm_turn_off'),
    );
    if (!accepted || !mounted) return;
    await _run(() async {
      final controller = await ref.read(folderSyncControllerProvider.future);
      await controller.turnOff();
    });
  }

  @override
  Widget build(BuildContext context) {
    final summary = ref.watch(folderSyncSummaryProvider);
    final failing = ref.watch(folderSyncRunStateProvider).value ==
        FolderSyncRunState.failing;
    return Scaffold(
      appBar: AppBar(title: const Text('Sync through a folder')),
      backgroundColor: Colors.white,
      body: summary.when(
        // A change in the run state reads the folder again: no spinner for that.
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        // The folder cannot be read right now, but turning folder sync off needs
        // no access to it: it only changes this device's own records.
        error: (error, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ..._attention(),
            if (_message != null) ...[
              const SizedBox(height: 12),
              Text(_message!,
                  key: const Key('folder_sync_message'),
                  style: const TextStyle(color: Color(0xFFB91C1C))),
            ],
            const SizedBox(height: 16),
            _turnOffButton(),
          ],
        ),
        data: (current) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (current != null && failing) ...[
              ..._attention(),
              const SizedBox(height: 16),
            ],
            const Text(
              'Choose a folder that your file sync app (Syncthing, Nextcloud, '
              'Dropbox, …) keeps the same on each of your devices. No account or '
              'server is needed.',
              key: Key('folder_sync_intro'),
            ),
            const SizedBox(height: 8),
            const Text(
              folderNotEncryptedWarning,
              key: Key('folder_sync_permanent_warning'),
              style: TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
            ),
            if (_message != null) ...[
              const SizedBox(height: 12),
              Text(_message!,
                  key: const Key('folder_sync_message'),
                  style: const TextStyle(color: Color(0xFFB91C1C))),
            ],
            const SizedBox(height: 16),
            if (current == null)
              FilledButton(
                key: const Key('folder_sync_choose'),
                onPressed: _busy ? null : _chooseFolder,
                child: const Text('Choose a folder'),
              )
            else ..._active(current),
          ],
        ),
      ),
    );
  }

  /// The folder that is on cannot be used: say so, and offer to choose it again
  /// where it is now.
  List<Widget> _attention() => [
        const Text(
          'Jeeves cannot use the folder. It may have been moved or deleted, or '
          'its disk may not be connected. If it has moved, choose it where it '
          'is now. If it is gone, turn folder sync off and start again in a new '
          'folder.',
          key: Key('folder_sync_unreadable'),
          style: TextStyle(color: Color(0xFFB91C1C)),
        ),
        const SizedBox(height: 12),
        FilledButton(
          key: const Key('folder_sync_choose_again'),
          onPressed: _busy ? null : _pickAndTurnOn,
          child: const Text('Choose the folder again'),
        ),
      ];

  List<Widget> _active(FolderSyncSummary summary) => [
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Folder'),
          subtitle: Text(folderLocationForDisplay(summary.folderLocation),
              key: const Key('folder_sync_location')),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(summary.deviceLabel),
          subtitle: Text('Key fingerprint ${summary.fingerprint}',
              key: const Key('folder_sync_fingerprint')),
        ),
        const Divider(),
        const Text('Other devices in this folder'),
        if (summary.members.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'None yet. Turn on folder sync on another device, then come back '
              'here once your file sync app has copied its files over.',
              key: Key('folder_sync_no_members'),
            ),
          ),
        for (final member in summary.members)
          ListTile(
            key: Key('folder_sync_member_${member.memberId}'),
            contentPadding: EdgeInsets.zero,
            title: Text(member.deviceLabel.isEmpty ? member.memberId : member.deviceLabel),
            subtitle: Text(member.problem ??
                (member.isPaired ? 'Paired' : 'Not paired — ${member.fingerprint}')),
            trailing: member.isPaired || member.problem != null
                ? null
                : TextButton(
                    key: Key('folder_sync_pair_${member.memberId}'),
                    onPressed: _busy ? null : () => _pair(member, summary),
                    child: const Text('Pair'),
                  ),
          ),
        const SizedBox(height: 16),
        _turnOffButton(),
      ];

  Widget _turnOffButton() => OutlinedButton(
        key: const Key('folder_sync_turn_off'),
        onPressed: _busy ? null : _turnOff,
        child: const Text('Turn off folder sync'),
      );
}
