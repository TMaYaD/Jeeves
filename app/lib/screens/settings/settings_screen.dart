import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:go_router/go_router.dart';

import '../../auth/session_gate.dart';
import '../../models/clarify_layout.dart';
import '../../models/clarify_mode.dart';
import '../../models/focus_session_planning_settings.dart';
import '../../models/bypassed_outcome.dart';
import '../../providers/auth_provider.dart';
import '../../providers/build_version_provider.dart';
import '../../providers/calendar_timeline_provider.dart';
import '../../providers/clarify_layout_provider.dart';
import '../../providers/clarify_mode_provider.dart';
import '../../providers/clock_provider.dart';
import '../../providers/device_names_provider.dart';
import '../../providers/dev_options_provider.dart';
import '../../providers/focus_session_planning_settings_provider.dart';
import '../../providers/focus_settings_provider.dart';
import '../../providers/folder_sync_provider.dart';
import '../../providers/notification_permission_provider.dart';
import '../../providers/outcome_suggestion_provider.dart';
import '../../providers/periodic_review_provider.dart';
import '../../providers/periodic_review_settings_provider.dart';
import '../../providers/shutdown_settings_provider.dart';
import '../../providers/sync_stack_provider.dart';
import '../../providers/bypassed_outcomes_provider.dart';
import '../../providers/vault_sync_provider.dart';
import '../../services/export_service.dart';
import '../../services/linux_keyring.dart';
import '../../sync/device_names.dart';
import '../../sync/folder_sync_controller.dart';
import '../../widgets/app_title_bar/app_title_bar.dart';
import '../enrolment/enrolment_ceremony_screen.dart';
import '../folder_sync/folder_sync_screen.dart';
import '../tag_management/tag_management_screen.dart';
import '../time_window_management/time_window_management_screen.dart';
import 'outcome_suggestion_check_screen.dart';
import 'system_trust_section.dart';
import 'vacation_section.dart';
import '../../widgets/capture/capture_action.dart';
import '../../widgets/jeeves_logo.dart';

/// Settings.
///
/// The SYNC section offers the one thing there is to do next — sign in, set this
/// device up for sync, or sign out — and says nothing about how sync is *going*.
/// Sync state is the drawer indicator's job (`app_shell.dart`, derived from the
/// op-log spine's `SyncHealth`): a second presentation here was where the
/// untruth lived, a "Sync active" subtitle that a device syncing nothing still
/// showed.
///
/// **This screen is where enrolment is found.** Nothing routes a signed-in,
/// un-enrolled device into the ceremony (issue #673), so the tile below is the
/// difference between opt-in and unreachable.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  /// Taps on the Jeeves nameplate accumulated so far. Seven unlocks the hidden
  /// developer options — the Android build-number Easter egg, applied to the one
  /// name the About section already shows.
  static const int _tapsToUnlock = 7;
  int _jeevesTaps = 0;

  /// Whether the folder picker is open.
  ///
  /// The picker is a system dialog: while it is open the action that opened
  /// it is off, so a second tap cannot reach the picker behind it.
  bool _vaultPickerPending = false;

  @override
  void initState() {
    super.initState();
    // The day timeline under this screen holds the last answer. Asked after
    // the frame: a provider cannot be invalidated while widgets are building.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.invalidate(calendarAvailableProvider);
    });
  }

  @override
  Widget build(BuildContext context) {
    final devUnlocked = ref.watch(devOptionsUnlockedProvider);
    return Scaffold(
      appBar: AppTitleBar(
        title: 'Settings',
        pinnedAction: captureAction(context),
      ),
      backgroundColor: Colors.white,
      body: ValueListenableBuilder<SessionGate>(
        valueListenable: sessionGateNotifier,
        builder: (context, gate, _) {
          // `checking` shows the signed-out offer: it is the honest thing to say
          // while restore is in flight, and the tile is an offer rather than a
          // claim about the account.
          final isAuthenticated = gate == SessionGate.signedInNotEnrolled ||
              gate == SessionGate.ready;
          // The vault's whole setting is the folder it points at: a folder set
          // means the vault is on, and no folder means it is off. While the
          // string is still being read the answer is not known, and the screen
          // says so rather than claiming the vault is off.
          final vaultSetting = ref.watch(vaultFolderProvider);
          final vaultOn = vaultSetting.asData?.value != null;
          final vaultKnown = vaultSetting.asData != null;
          // Folder sync is the other plugin: one at a time (#914). While it is on
          // the vault's offer and the account's offer are both withdrawn, and
          // while the vault is on it is not offered.
          final folderPlatformAvailable = ref.watch(folderPlatformProvider).isAvailable;
          // The binding is read only where folder sync can exist at all. Until
          // it is read the answer is not known, as the vault's setting is not.
          final bindingState = ref.watch(folderBindingActiveProvider);
          // A device that has ever set up sync with an account is not offered
          // a folder, and nor is one where that is not known yet.
          final enrolledState = ref.watch(deviceHasEnrolledProvider);
          final folderOffer = folderSyncOfferFor(
            gate: gate,
            platformAvailable: folderPlatformAvailable,
            folderOn: folderPlatformAvailable && (bindingState.asData?.value ?? false),
            neverEnrolled: enrolledState.asData?.value == false,
            vaultKnown: vaultKnown && (!folderPlatformAvailable || bindingState.hasValue),
            vaultOn: vaultOn,
          );
          final folderOn = folderOffer == FolderSyncOffer.manage;
          // The competing activations (vault folder, sign-in) are offered only
          // once the binding has been read and found inactive where folder sync
          // can exist. Loading or an error is not "off": an active binding whose
          // read is pending must not let the person start the other plugin.
          final competingOffersAllowed = !folderOn &&
              (!folderPlatformAvailable ||
                  (bindingState.asData != null && !bindingState.asData!.value));
          return ListView(
        children: [
          const SystemTrustSection(),
          ListTile(
            key: const Key('bypass_threshold_tile'),
            leading: const Icon(Icons.low_priority_outlined,
                color: Color(0xFF9CA3AF)),
            title: const Text(
              'Bypassed after',
              style: TextStyle(
                  fontWeight: FontWeight.w500, color: Color(0xFF374151)),
            ),
            subtitle: Text(
              '${ref.watch(bypassThresholdProvider)} passes in Daily Planning',
              style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
            ),
            onTap: () => _pickBypassThreshold(context, ref),
          ),
          const VacationSection(),
          const Divider(height: 1, color: Color(0xFFF3F4F6)),
          _sectionHeader('SYNC'),
          // The name this device goes by on the user's other devices. It is
          // ordinary synced data, so it travels with the account; the row is
          // here in every state because a device can be named before it is
          // signed in, and a name set while signed out carries into the
          // account later.
          _deviceNameTile(context, ref),
          // The vault: one plugin at a time (#914). It is offered where the op
          // log's own door is not — a device that has not enrolled for the op
          // log — and it is not offered where there is no folder to pick.
          if (competingOffersAllowed)
            ..._vaultRows(
              context,
              ref,
              gate,
              vaultSetting,
            ),
          if (folderOffer != FolderSyncOffer.none) _folderSyncTile(context, ref, folderOffer),
          if (!isAuthenticated &&
              competingOffersAllowed &&
              _isKeyringShut(ref, authTokenProvider))
            // Reads the session again: an opened keyring signs the user in.
            _keyringTile(() => ref.invalidate(authTokenProvider))
          else if (!isAuthenticated && competingOffersAllowed) ...[
            ListTile(
              key: const Key('sign_in_to_sync_tile'),
              leading: const Icon(Icons.cloud_upload_outlined,
                  color: Color(0xFF2563EB)),
              title: const Text(
                'Sign in to sync across devices',
                style: TextStyle(
                  fontWeight: FontWeight.w500,
                  color: Color(0xFF2563EB),
                ),
              ),
              subtitle: const Text(
                'Your data stays local until you choose to sync.',
                style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
              ),
              onTap: () => context.push('/login'),
            ),
          ] else if (isAuthenticated) ...[
            // Signed in, but the keyring shut before the sync stack read this
            // device's keys: nothing syncs until it is assembled again.
            if (_isKeyringShut(ref, syncStackProvider))
              _keyringTile(
                () => ref.read(authTokenProvider.notifier).retrySyncStack(),
              ),
            // The only door into the enrolment ceremony. `push`, not `go`: the
            // user is choosing to look at it and must be able to back out with
            // the app bar's own arrow.
            //
            // Hidden while the vault is on: one plugin at a time (#914), and the
            // op log is not yet behind the plugin interface.
            //
            // Hidden while the vault's own setting is still being read: the
            // ceremony changes what this device syncs through, and it may not
            // be offered before the answer is known.
            if (gate == SessionGate.signedInNotEnrolled && vaultKnown && !vaultOn)
              ListTile(
                key: const Key('enrolment_ceremony_tile'),
                leading: const Icon(Icons.cloud_sync_outlined,
                    color: Color(0xFF2563EB)),
                title: const Text(
                  'Set up sync on this device',
                  style: TextStyle(
                    fontWeight: FontWeight.w500,
                    color: Color(0xFF2563EB),
                  ),
                ),
                subtitle: const Text(
                  'Enrol this device with a recovery passphrase. Until you do, '
                  'everything stays here.',
                  style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
                ),
                // Not while a folder turn is in progress: the vault's setting
                // is not yet saved, so the ceremony could start beside it.
                onTap: _vaultPickerPending
                    ? null
                    : () => context.push(EnrolmentCeremonyScreen.routePath),
              ),
            ListTile(
              key: const Key('sign_out_tile'),
              leading: const Icon(Icons.logout, color: Color(0xFF9CA3AF)),
              title: const Text(
                'Sign out',
                style: TextStyle(
                  fontWeight: FontWeight.w500,
                  color: Color(0xFF374151),
                ),
              ),
              subtitle: const Text(
                'Your local data will remain on this device.',
                style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
              ),
              onTap: () => _confirmLogout(context),
            ),
          ],
          const Divider(height: 1, color: Color(0xFFF3F4F6)),
          _sectionHeader('MANAGE'),
          for (final kind in TagManagementKind.values)
            ListTile(
              key: Key('manage_${kind.name}_tile'),
              leading: Icon(
                switch (kind) {
                  TagManagementKind.tags => Icons.label_outline,
                  TagManagementKind.folders => Icons.folder_outlined,
                  TagManagementKind.people => Icons.people_outline,
                  TagManagementKind.sublists => Icons.bookmark_outline,
                },
                color: const Color(0xFF9CA3AF),
              ),
              title: Text(
                kind.title,
                style: const TextStyle(
                    fontWeight: FontWeight.w500, color: Color(0xFF374151)),
              ),
              subtitle: Text(
                kind == TagManagementKind.sublists
                    ? 'Rename, merge or delete sublists, and reorder them.'
                    : 'Rename, merge or delete ${kind.title.toLowerCase()}.',
                style:
                    const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
              ),
              onTap: () => context.push(kind.routePath),
            ),
          ListTile(
            key: const Key('manage_time_windows_tile'),
            leading: const Icon(Icons.schedule_outlined, color: Color(0xFF9CA3AF)),
            title: const Text(
              'Time windows',
              style:
                  TextStyle(fontWeight: FontWeight.w500, color: Color(0xFF374151)),
            ),
            subtitle: const Text(
              'Name the hours a thing can be done in.',
              style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
            ),
            onTap: () => context.push(TimeWindowManagementScreen.routePath),
          ),
          ListTile(
            key: const Key('manage_places_tile'),
            leading: Icon(
              Icons.place_outlined,
              color: const Color(0xFF9CA3AF),
            ),
            title: Text(
              'Places',
              style: const TextStyle(
                  fontWeight: FontWeight.w500, color: Color(0xFF374151)),
            ),
            subtitle: Text(
              'Name the places you go, and how far they reach.',
              style:
                  const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
            ),
            onTap: () => context.push('/manage/places'),
          ),
          const Divider(height: 1, color: Color(0xFFF3F4F6)),
          _sectionHeader('IMPORT'),
          ListTile(
            leading:
                const Icon(Icons.download_outlined, color: Color(0xFF9CA3AF)),
            title: const Text(
              'Import from Nirvana',
              style: TextStyle(
                  fontWeight: FontWeight.w500, color: Color(0xFF374151)),
            ),
            subtitle: const Text(
              'Import tasks and folders from a Nirvana export.',
              style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
            ),
            onTap: () => context.push('/import'),
          ),
          const Divider(height: 1, color: Color(0xFFF3F4F6)),
          _sectionHeader('CLARIFY'),
          const _ClarifySettings(),
          const _OutcomeSuggestionDisclosure(),
          const Divider(height: 1, color: Color(0xFFF3F4F6)),
          _sectionHeader('CLARIFY · LAYOUT'),
          const _ClarifyLayoutSettings(),
          const Divider(height: 1, color: Color(0xFFF3F4F6)),
          _sectionHeader('DAILY PLANNING'),
          _FocusSessionPlanningSettings(),
          const Divider(height: 1, color: Color(0xFFF3F4F6)),
          _sectionHeader('FOCUS MODE'),
          _FocusModeSettings(),
          const Divider(height: 1, color: Color(0xFFF3F4F6)),
          _sectionHeader('WEEKLY REVIEW'),
          const _PeriodicReviewSettings(),
          const Divider(height: 1, color: Color(0xFFF3F4F6)),
          _sectionHeader('EVENING SHUTDOWN'),
          _EveningShutdownSettings(),
          const Divider(height: 1, color: Color(0xFFF3F4F6)),
          _sectionHeader('ABOUT'),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Center(
              child: Column(
                children: [
                  JeevesLogo(
                    variant: JeevesLogoVariant.pointillist,
                    size: 64,
                    appIcon: true,
                  ),
                  const SizedBox(height: 4),
                  GestureDetector(
                    key: const Key('about_jeeves_name'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _onJeevesTapped,
                    child: const Text(
                      'Jeeves',
                      style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 18,
                          color: Color(0xFF1A1A2E)),
                    ),
                  ),
                  const Text(
                    'Offline-first GTD task manager',
                    style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
                  ),
                  Consumer(
                    builder: (context, ref, _) {
                      final buildVersionText =
                          ref.watch(buildVersionLabelProvider).value;
                      if (buildVersionText == null) {
                        return const SizedBox.shrink();
                      }
                      return Text(
                        buildVersionText,
                        key: const Key('about_build_version'),
                        style: const TextStyle(
                            fontSize: 12, color: Color(0xFF9CA3AF)),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
          ListTile(
            leading:
                const Icon(Icons.article_outlined, color: Color(0xFF9CA3AF)),
            title: const Text(
              'Open source licenses',
              style: TextStyle(
                  fontWeight: FontWeight.w500, color: Color(0xFF374151)),
            ),
            onTap: () =>
                showLicensePage(context: context, applicationName: 'Jeeves'),
          ),
          if (devUnlocked) ...[
            const Divider(height: 1, color: Color(0xFFF3F4F6)),
            _sectionHeader('DEVELOPER OPTIONS'),
            ListTile(
              key: const Key('developer_options_export_tile'),
              leading: const Icon(Icons.code, color: Color(0xFF9CA3AF)),
              title: const Text(
                'Export data',
                style: TextStyle(
                    fontWeight: FontWeight.w500, color: Color(0xFF374151)),
              ),
              subtitle: const Text(
                'Save a copy of your data to a file.',
                style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
              ),
              onTap: () => _exportData(context),
            ),
            ListTile(
              key: const Key('outcome_suggestion_check_tile'),
              leading:
                  const Icon(Icons.auto_awesome, color: Color(0xFF9CA3AF)),
              title: const Text(
                'Check Outcome suggestions',
                style: TextStyle(
                    fontWeight: FontWeight.w500, color: Color(0xFF374151)),
              ),
              subtitle: const Text(
                'Send twelve fixed samples to this phone’s built-in model.',
                style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
              ),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const OutcomeSuggestionCheckScreen(),
                ),
              ),
            ),
          ],
        ],
      );
        },
      ),
    );
  }

  /// Counts a tap on the Jeeves nameplate; the seventh unlocks the hidden
  /// developer options for the rest of the session. A no-op once unlocked.
  void _onJeevesTapped() {
    if (ref.read(devOptionsUnlockedProvider)) return;
    _jeevesTaps++;
    if (_jeevesTaps >= _tapsToUnlock) {
      ref.read(devOptionsUnlockedProvider.notifier).unlock();
    }
  }

  /// Build the export and hand it to the platform save dialog. The file-picker
  /// writes [bytes] itself, so this works the same on mobile and desktop.
  Future<void> _exportData(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    // Taken before the await: `ref` is unusable once the screen is left.
    final clock = ref.read(clockProvider);
    try {
      final json = await ref.read(exportServiceProvider).buildJson();
      final savedUri = await FilePicker.saveFile(
        dialogTitle: 'Export data',
        fileName: _exportFileName(clock()),
        bytes: Uint8List.fromList(utf8.encode(json)),
      );
      if (savedUri != null && messenger.mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Data exported')),
        );
      }
    } catch (e) {
      if (messenger.mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Export failed: $e')),
        );
      }
    }
  }

  /// A dated default name so successive exports do not clobber one another; the
  /// user can still rename it in the save dialog.
  String _exportFileName(DateTime now) {
    final year = now.year.toString().padLeft(4, '0');
    final month = now.month.toString().padLeft(2, '0');
    final day = now.day.toString().padLeft(2, '0');
    return 'jeeves-export-$year$month$day.json';
  }

  Future<void> _pickBypassThreshold(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final current = ref.read(bypassThresholdProvider);
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Bypassed after how many passes?'),
        children: kBypassThresholdOptions
            .map((n) => SimpleDialogOption(
                  key: Key('bypass_threshold_option_$n'),
                  onPressed: () => Navigator.pop(ctx, n),
                  child: Text(
                    '$n passes',
                    style: TextStyle(
                      fontWeight:
                          n == current ? FontWeight.w700 : FontWeight.normal,
                    ),
                  ),
                ))
            .toList(),
      ),
    );
    if (picked != null) {
      await ref.read(bypassThresholdProvider.notifier).set(picked);
    }
  }

  /// The row that shows the name this device goes by, and the way to change
  /// it.
  ///
  /// The name is stored as an ordinary synced preference, so it follows the
  /// account and the user's other devices can show it. **Only this device is
  /// named here**: naming another device is a different thing, and this screen
  /// has no list of devices to name.
  ///
  /// The subtitle is the name, or "Not named yet" when there is none. A device
  /// that has never been named is a normal state, not an error.
  Widget _deviceNameTile(BuildContext context, WidgetRef ref) {
    final name = ref.watch(thisDeviceNameProvider).asData?.value;
    return ListTile(
      key: const Key('device_name_tile'),
      leading: const Icon(Icons.devices_outlined, color: Color(0xFF9CA3AF)),
      title: const Text(
        'This device',
        style: TextStyle(fontWeight: FontWeight.w500, color: Color(0xFF374151)),
      ),
      subtitle: Text(
        name ?? 'Not named yet',
        style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
      ),
      onTap: () => _renameThisDevice(context, ref),
    );
  }

  /// Asks for a name and stores it under every id this device has.
  ///
  /// The name is normalised by the store, so what the user typed is not what
  /// is stored — an empty or all-space name is refused by the dialog before
  /// it gets here.
  Future<void> _renameThisDevice(BuildContext context, WidgetRef ref) async {
    final current = ref.read(thisDeviceNameProvider).asData?.value ?? '';
    final typed = await showDialog<String>(
      context: context,
      builder: (ctx) => _DeviceNameDialog(initialName: current),
    );
    if (typed == null) return;
    try {
      await ref
          .read(deviceNamesProvider)
          .renameThisDevice(ref.read(currentUserIdProvider), typed);
    } on Object catch (error) {
      // A name that could not be written is a device without a name, which is
      // a state the screen already shows. It is not worth a crash.
      debugPrint('settings: could not name this device — $error');
    }
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.bold,
          letterSpacing: 1.2,
          color: Color(0xFF9CA3AF),
        ),
      ),
    );
  }

  /// The row for sync through a folder of files: the offer, or the way back into
  /// the screen where it is turned off.
  Widget _folderSyncTile(
    BuildContext context,
    WidgetRef ref,
    FolderSyncOffer offer,
  ) {
    final on = offer == FolderSyncOffer.manage;
    // Watched only while folder sync is on: it builds the folder controller.
    final failing = on &&
        ref.watch(folderSyncRunStateProvider).value ==
            FolderSyncRunState.failing;
    final color = failing ? const Color(0xFFDC2626) : const Color(0xFF2563EB);
    return ListTile(
      key: const Key('folder_sync_tile'),
      leading: Icon(
        failing ? Icons.warning_amber_outlined : Icons.folder_shared_outlined,
        color: color,
      ),
      title: Text(
        failing
            ? 'Folder sync needs attention'
            : on
                ? 'Folder sync is on'
                : 'Sync through a folder',
        style: TextStyle(fontWeight: FontWeight.w500, color: color),
      ),
      subtitle: Text(
        failing
            ? 'Jeeves cannot use the folder. Open this to choose it again.'
            : on
                ? 'Pair other devices, or turn it off.'
                : 'Use a folder your file sync app carries. No account or server '
                    'needed.',
        style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
      ),
      onTap: () => context.push(FolderSyncScreen.routePath),
    );
  }

  /// The vault's rows in the SYNC section.
  ///
  /// **One setting, three states.** The vault's whole setting is one string:
  /// this device's reference to the folder.
  ///
  /// - The setting is still being read, or could not be read: the row says so
  ///   and offers nothing. The enrolment ceremony and the folder picker both
  ///   change what this device syncs through, and neither may be offered
  ///   before the answer is known.
  /// - The setting names no folder: the vault is off, and the row offers the
  ///   picker — but only where the op log's own door is not (a device that has
  ///   not enrolled for the op log) and only where a folder can be picked.
  /// - The setting names a folder: the row offers to forget it, whatever the
  ///   gate says. The op log's arrival may have stopped the vault, but the
  ///   folder is still this device's to forget.
  List<Widget> _vaultRows(
    BuildContext context,
    WidgetRef ref,
    SessionGate gate,
    AsyncValue<String?> vaultSetting,
  ) {
    final vaultOn = vaultSetting.asData?.value != null;
    final vaultKnown = vaultSetting.asData != null;
    if (!vaultKnown) {
      return [
        ListTile(
          key: const Key('vault_folder_loading_tile'),
          leading: const Icon(Icons.folder_outlined, color: Color(0xFF9CA3AF)),
          title: const Text(
            'Sync through a folder of pages',
            style: TextStyle(
                fontWeight: FontWeight.w500, color: Color(0xFF9CA3AF)),
          ),
          subtitle: Text(
            vaultSetting.hasError
                ? 'This device\'s folder setting could not be read.'
                : 'Reading this device\'s folder setting…',
            style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
          trailing: vaultSetting.hasError
              ? TextButton(
                  key: const Key('vault_folder_retry_button'),
                  onPressed: () => ref.invalidate(vaultFolderProvider),
                  child: const Text('Try again'),
                )
              : null,
        ),
      ];
    }
    if (vaultOn) {
      final needsAttention =
          ref.watch(vaultNeedsAttentionProvider).value ?? false;
      return [
        if (needsAttention && ref.watch(vaultFolderPickerAvailableProvider))
          ListTile(
            key: const Key('vault_folder_attention_tile'),
            leading: const Icon(Icons.warning_amber_outlined,
                color: Color(0xFFDC2626)),
            title: const Text(
              'Choose the folder again',
              style: TextStyle(
                fontWeight: FontWeight.w500,
                color: Color(0xFFDC2626),
              ),
            ),
            subtitle: const Text(
              'Jeeves cannot open the folder. It may have been moved or '
              'deleted, or its disk may not be connected.',
              style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
            ),
            onTap: _vaultPickerPending
                ? null
                : () => _toggleVault(context, ref, vaultOn: false),
          ),
        ListTile(
          key: const Key('vault_folder_tile'),
          leading: const Icon(Icons.folder_outlined, color: Color(0xFF2563EB)),
          title: const Text(
            'Stop syncing through this folder',
            style: TextStyle(
              fontWeight: FontWeight.w500,
              color: Color(0xFF2563EB),
            ),
          ),
          subtitle: const Text(
            'Your Outcomes, sessions and captures stay as Markdown pages in a '
            'folder you chose.',
            style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
          onTap: () => _toggleVault(context, ref, vaultOn: true),
        ),
      ];
    }
    // No folder: the vault is off. It is offered where the op log's own door
    // is not — a device that has not enrolled for the op log — and only where
    // a folder can be picked at all.
    if (gate != SessionGate.signedOut &&
        gate != SessionGate.signedInNotEnrolled) {
      return const [];
    }
    if (!ref.watch(vaultFolderPickerAvailableProvider)) return const [];
    return [
      ListTile(
        key: const Key('vault_folder_tile'),
        leading: const Icon(Icons.folder_outlined, color: Color(0xFF2563EB)),
        title: const Text(
          'Sync through a folder of pages',
          style: TextStyle(
            fontWeight: FontWeight.w500,
            color: Color(0xFF2563EB),
          ),
        ),
        subtitle: const Text(
          'Keep your Outcomes, sessions and captures as Markdown pages in a '
          'folder you choose.',
          style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
        ),
        // The picker is a system dialog: while it is open the action that
        // opened it is off, so a second tap cannot reach the picker behind it.
        onTap: _vaultPickerPending
            ? null
            : () => _toggleVault(context, ref, vaultOn: false),
      ),
    ];
  }

  /// Turn the vault on, or off.
  ///
  /// Turning it on asks the person for a folder; turning it off only stops
  /// this device syncing through it — the folder and everything in it are left
  /// exactly where they are.
  Future<void> _toggleVault(
    BuildContext context,
    WidgetRef ref, {
    required bool vaultOn,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    final controller = ref.read(vaultControllerProvider);
    if (vaultOn) {
      _reportVaultOutcome(messenger, await controller.turnOff());
      return;
    }
    setState(() => _vaultPickerPending = true);
    VaultTurnOutcome outcome = VaultTurnOutcome.cancelled;
    try {
      outcome = await controller.turnOn();
    } finally {
      if (mounted) setState(() => _vaultPickerPending = false);
    }
    _reportVaultOutcome(messenger, outcome);
  }

  /// Say what the turn did, when it did not do what was asked.
  void _reportVaultOutcome(
    ScaffoldMessengerState messenger,
    VaultTurnOutcome outcome,
  ) {
    final message = switch (outcome) {
      VaultTurnOutcome.changed => null,
      VaultTurnOutcome.cancelled => null,
      VaultTurnOutcome.pickerFailed =>
        'The folder could not be chosen. Try again.',
      VaultTurnOutcome.notPersisted =>
        'The folder setting could not be saved. Try again.',
    };
    if (message == null) return;
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  bool _isKeyringShut(
    WidgetRef ref,
    ProviderListenable<AsyncValue<Object?>> read,
  ) {
    // Only Linux has this keyring, so no other platform needs [read] here.
    if (!usesLinuxKeyring) return false;
    final error = ref.watch(read).error;
    return error != null && isKeyringUnavailable(error);
  }

  Widget _keyringTile(VoidCallback onTap) => ListTile(
        key: const Key('keyring_unavailable_tile'),
        leading: const Icon(Icons.lock_outline, color: Color(0xFFDC2626)),
        title: const Text(
          "Jeeves can't open your keyring",
          style: TextStyle(
            fontWeight: FontWeight.w500,
            color: Color(0xFF374151),
          ),
        ),
        subtitle: const Text(
          keyringUnavailableMessage,
          style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
        ),
        onTap: onTap,
      );

  Future<void> _confirmLogout(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
          'Your data will remain on this device. Sign in again to re-sync.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Sign out',
              style: TextStyle(color: Color(0xFFDC2626)),
            ),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      final messenger = ScaffoldMessenger.of(context);
      try {
        await ref.read(authTokenProvider.notifier).logout();
      } on Object catch (error) {
        if (!isKeyringUnavailable(error)) rethrow;
        messenger.showSnackBar(
            const SnackBar(content: Text(keyringSignOutRefusedMessage)));
      }
      // Stay on Settings; the screen rebuilds to show the signed-out state.
    }
  }
}

const String _kEqualRitualTimesMessage =
    "Daily Planning and Evening Shutdown can't be at the same time.";

/// The dialog that names this device.
///
/// One field, pre-filled with the name the device already has, so the user
/// edits a name rather than writes one from scratch. **Save is disabled while
/// the field holds no name**: a name that is empty once trimmed is not a name,
/// and the store would refuse it anyway.
class _DeviceNameDialog extends StatefulWidget {
  const _DeviceNameDialog({required this.initialName});

  /// The name this device already has, or the empty string when it has none.
  final String initialName;

  @override
  State<_DeviceNameDialog> createState() => _DeviceNameDialogState();
}

class _DeviceNameDialogState extends State<_DeviceNameDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialName);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final canSave = normaliseDeviceName(_controller.text) != null;
    return AlertDialog(
      title: const Text('Name this device'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            key: const Key('device_name_field'),
            controller: _controller,
            maxLength: maxDeviceNameLength,
            autofocus: true,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          const Text('Your other devices show this name.'),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(
          key: const Key('device_name_save'),
          onPressed: canSave
              ? () => Navigator.pop(context, _controller.text)
              : null,
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// Daily Planning and Evening Shutdown must not share a time. True when
/// [picked] equals [other]; the caller then saves nothing and this has told the
/// user why.
bool _refuseEqualRitualTimes(
  BuildContext context,
  TimeOfDay picked,
  TimeOfDay other,
) {
  if (picked.hour != other.hour || picked.minute != other.minute) return false;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(const SnackBar(content: Text(_kEqualRitualTimesMessage)));
  return true;
}

class _FocusSessionPlanningSettings extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(focusSessionPlanningSettingsProvider);
    final notifier = ref.read(focusSessionPlanningSettingsProvider.notifier);

    final calendar = ref.watch(calendarTimelineProvider);
    final calendarSwitchOn = ref.watch(calendarSwitchProvider).asData?.value ??
        calendar.isConnected;
    return Column(
      children: [
        ListTile(
          key: const Key('planning_time_tile'),
          leading: const Icon(Icons.schedule_outlined, color: Color(0xFF9CA3AF)),
          title: const Text(
            'Planning time',
            style: TextStyle(fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          subtitle: Text(
            settings.planningTime.format(context),
            style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
          onTap: () async {
            final picked = await showTimePicker(
              context: context,
              initialTime: settings.planningTime,
            );
            if (picked != null && context.mounted) {
              final shutdownTime = ref.read(shutdownSettingsProvider).shutdownTime;
              if (_refuseEqualRitualTimes(context, picked, shutdownTime)) return;
              await notifier.setPlanningTime(picked);
            }
          },
        ),
        SwitchListTile(
          key: const Key('planning_notification_toggle'),
          secondary: const Icon(Icons.notifications_outlined,
              color: Color(0xFF9CA3AF)),
          title: const Text(
            'Notify me at planning time',
            style: TextStyle(fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          value: settings.notificationEnabled,
          onChanged: (v) {
            notifier.setNotificationEnabled(v);
            ref
                .read(notificationPermissionProvider.notifier)
                .reminderSwitched(on: v);
          },
        ),
        if (settings.notificationEnabled)
          const NotificationPermissionDeniedRow(),
        if (settings.notificationEnabled)
          ListTile(
            key: const Key('planning_snooze_tile'),
            leading: const Icon(Icons.snooze_outlined, color: Color(0xFF9CA3AF)),
            title: const Text(
              'Default snooze duration',
              style: TextStyle(
                  fontWeight: FontWeight.w500, color: Color(0xFF374151)),
            ),
            subtitle: Text(
              _snoozeLabel(settings.defaultSnoozeDuration),
              style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
            ),
            onTap: () => _pickSnoozeDuration(context, ref, settings),
          ),
        SwitchListTile(
          key: const Key('planning_banner_toggle'),
          secondary: const Icon(Icons.campaign_outlined, color: Color(0xFF9CA3AF)),
          title: const Text(
            'Show banner on main views',
            style: TextStyle(fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          subtitle: const Text(
            'A reminder banner until you plan your day.',
            style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
          value: settings.bannerEnabled,
          onChanged: (v) => notifier.setBannerEnabled(v),
        ),
        ListTile(
          key: const Key('planning_default_estimate_tile'),
          leading: const Icon(Icons.timer_outlined, color: Color(0xFF9CA3AF)),
          title: const Text(
            'Default time estimate',
            style:
                TextStyle(fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          subtitle: Text(
            '${settings.defaultTimeEstimate} min',
            style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
          onTap: () => _pickDefaultTimeEstimate(context, ref, settings),
        ),
        if (ref.watch(calendarAvailableProvider).asData?.value == true)
        SwitchListTile(
          key: const Key('calendar_timeline_toggle'),
          secondary: const Icon(Icons.calendar_today_outlined,
              color: Color(0xFF9CA3AF)),
          title: const Text(
            'Show my calendar on the timeline',
            style: TextStyle(fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          subtitle: Text(
            calendar.status == CalendarTimelineStatus.permissionRefused
                ? 'Jeeves was not allowed to read your calendar. Allow it in '
                    "your phone's settings."
                : 'Read-only, on this device only. Events are never saved or '
                    'synced.',
            style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
          value: calendarSwitchOn,
          onChanged: (on) async {
            await ref.read(calendarTimelineProvider.notifier).setSwitch(on);
            ref.invalidate(calendarSwitchProvider);
          },
        ),
      ],
    );
  }

  static const _defaultEstimateOptions = [5, 10, 15, 20, 30, 45, 60];

  Future<void> _pickDefaultTimeEstimate(
    BuildContext context,
    WidgetRef ref,
    FocusSessionPlanningSettings settings,
  ) async {
    final current = settings.defaultTimeEstimate;
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Default time estimate'),
        children: _defaultEstimateOptions
            .map((m) => SimpleDialogOption(
                  key: Key('planning_default_estimate_option_$m'),
                  onPressed: () => Navigator.pop(ctx, m),
                  child: Text(
                    '$m min',
                    style: TextStyle(
                      fontWeight:
                          m == current ? FontWeight.w700 : FontWeight.normal,
                    ),
                  ),
                ))
            .toList(),
      ),
    );
    if (picked != null) {
      await ref
          .read(focusSessionPlanningSettingsProvider.notifier)
          .setDefaultTimeEstimate(picked);
    }
  }

  String _snoozeLabel(int minutes) {
    if (minutes < 60) return '$minutes min';
    if (minutes == 60) return '1 hour';
    if (minutes < 1440) return '${minutes ~/ 60} hours';
    return 'Tomorrow';
  }

  Future<void> _pickSnoozeDuration(
    BuildContext context,
    WidgetRef ref,
    FocusSessionPlanningSettings settings,
  ) async {
    final durations = settings.snoozeDurations;
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Default snooze duration'),
        children: durations
            .map((d) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, d),
                  child: Text(_snoozeLabel(d)),
                ))
            .toList(),
      ),
    );
    if (picked != null) {
      await ref
          .read(focusSessionPlanningSettingsProvider.notifier)
          .setDefaultSnoozeDuration(picked);
    }
  }
}

// ---------------------------------------------------------------------------
// Clarify settings
// ---------------------------------------------------------------------------

class _ClarifySettings extends ConsumerWidget {
  const _ClarifySettings();

  static String _label(ClarifyMode mode) => switch (mode) {
        ClarifyMode.oneToOne => '1-1 mode',
        ClarifyMode.nToM => 'n-m mode',
      };

  static String _description(ClarifyMode mode) => switch (mode) {
        // "at most" because discarding is a legitimate verdict that clarifies
        // the Capture without creating anything (ADR-0006).
        ClarifyMode.oneToOne => 'Each Capture becomes at most one Outcome.',
        ClarifyMode.nToM => 'Each Capture can become several Outcomes, and '
            'several Captures can merge into one.',
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(clarifyModeProvider);

    return ListTile(
      key: const Key('clarify_mode_tile'),
      leading: const Icon(Icons.call_split_outlined, color: Color(0xFF9CA3AF)),
      title: const Text(
        'Clarify mode',
        style:
            TextStyle(fontWeight: FontWeight.w500, color: Color(0xFF374151)),
      ),
      subtitle: Text(
        '${_label(mode)} — ${_description(mode)}',
        style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
      ),
      onTap: () => _pickMode(context, ref, current: mode),
    );
  }

  Future<void> _pickMode(
    BuildContext context,
    WidgetRef ref, {
    required ClarifyMode current,
  }) async {
    final picked = await showDialog<ClarifyMode>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Clarify mode'),
        children: ClarifyMode.values
            .map((mode) => SimpleDialogOption(
                  key: Key('clarify_mode_option_${mode.name}'),
                  onPressed: () => Navigator.pop(ctx, mode),
                  child: Text(
                    '${_label(mode)} — ${_description(mode)}',
                    style: TextStyle(
                      fontWeight: mode == current
                          ? FontWeight.w700
                          : FontWeight.normal,
                    ),
                  ),
                ))
            .toList(),
      ),
    );
    if (picked != null) {
      await ref.read(clarifyModeProvider.notifier).setMode(picked);
    }
  }
}

/// Says what makes Outcome suggestions, and what Google is told about it.
///
/// Shown only where the model can actually suggest. On a phone without it,
/// nothing is ever sent, so a disclosure there would describe something that
/// does not happen.
class _OutcomeSuggestionDisclosure extends ConsumerStatefulWidget {
  const _OutcomeSuggestionDisclosure();

  @override
  ConsumerState<_OutcomeSuggestionDisclosure> createState() =>
      _OutcomeSuggestionDisclosureState();
}

class _OutcomeSuggestionDisclosureState
    extends ConsumerState<_OutcomeSuggestionDisclosure> {
  // Asked once: rebuilding with a fresh future would ask again and again.
  late final Future<bool> _ready = ref.read(onDeviceModelProvider).isReady();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _ready,
      builder: (context, snapshot) {
        if (snapshot.data != true) return const SizedBox.shrink();
        return const Padding(
          key: Key('outcome_suggestion_disclosure'),
          padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Text(
            'Outcome suggestions are made on this phone by its built-in '
            'model. Google receives usage figures, such as speed and errors.',
            style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
        );
      },
    );
  }
}

/// Chooses between the guided clarify flow and today's single-screen card.
class _ClarifyLayoutSettings extends ConsumerWidget {
  const _ClarifyLayoutSettings();

  static String _label(ClarifyLayout layout) => switch (layout) {
        ClarifyLayout.guided => 'One question at a time',
        ClarifyLayout.allOnOneScreen => 'All on one screen',
      };

  static String _description(ClarifyLayout layout) => switch (layout) {
        ClarifyLayout.guided => 'Jeeves asks, you answer.',
        ClarifyLayout.allOnOneScreen => 'Every field and destination together.',
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(clarifyLayoutProvider);

    return Column(
      children: [
        for (final layout in ClarifyLayout.values)
          ListTile(
            key: Key('clarify_layout_option_${layout.name}'),
            selected: layout == current,
            selectedColor: const Color(0xFF374151),
            leading: Icon(
              layout == current
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              color: layout == current
                  ? const Color(0xFF6366F1)
                  : const Color(0xFF9CA3AF),
            ),
            title: Text(
              _label(layout),
              style: const TextStyle(
                  fontWeight: FontWeight.w500, color: Color(0xFF374151)),
            ),
            subtitle: Text(
              _description(layout),
              style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
            ),
            onTap: () =>
                ref.read(clarifyLayoutProvider.notifier).setLayout(layout),
          ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Text(
            'Today\u2019s 1-1 / n-m setting applies to \u201cAll on one screen\u201d.',
            key: Key('clarify_layout_mode_note'),
            style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Focus mode settings
// ---------------------------------------------------------------------------

class _FocusModeSettings extends ConsumerWidget {
  const _FocusModeSettings();

  static const _sprintOptions = [5, 10, 15, 20, 25, 30];
  static const _shortBreakOptions = [1, 2, 3, 5, 10];
  static const _longBreakOptions = [10, 15, 20, 25, 30];
  static const _sprintsBeforeLongBreakOptions = [2, 3, 4, 5, 6];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(focusSettingsProvider);
    final notifier = ref.read(focusSettingsProvider.notifier);

    return Column(
      children: [
        ListTile(
          key: const Key('focus_sprint_length_tile'),
          leading: const Icon(Icons.timer_outlined, color: Color(0xFF9CA3AF)),
          title: const Text(
            'Sprint length',
            style: TextStyle(
                fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          subtitle: const Text(
            'Each Sprint starts at this. You may stop early or run over.',
            style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
          trailing: _valueLabel('${settings.sprintDurationMinutes}m',
              const Key('focus_sprint_length_value')),
          onTap: () => _pickDuration(
            context,
            title: 'Sprint length',
            options: _sprintOptions,
            current: settings.sprintDurationMinutes,
            onPicked: notifier.setSprintDurationMinutes,
          ),
        ),
        ListTile(
          key: const Key('focus_short_break_tile'),
          leading: const Icon(Icons.self_improvement, color: Color(0xFF9CA3AF)),
          title: const Text(
            'Short break',
            style: TextStyle(
                fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          subtitle: const Text(
            'After a Sprint.',
            style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
          trailing: _valueLabel('${settings.shortBreakDurationMinutes}m',
              const Key('focus_short_break_value')),
          onTap: () => _pickDuration(
            context,
            title: 'Short break',
            options: _shortBreakOptions,
            current: settings.shortBreakDurationMinutes,
            onPicked: notifier.setShortBreakDurationMinutes,
          ),
        ),
        ListTile(
          key: const Key('focus_long_break_tile'),
          leading: const Icon(Icons.self_improvement, color: Color(0xFF9CA3AF)),
          title: const Text(
            'Long break',
            style: TextStyle(
                fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          subtitle: const Text(
            'After a run of Sprints.',
            style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
          trailing: _valueLabel('${settings.longBreakDurationMinutes}m',
              const Key('focus_long_break_value')),
          onTap: () => _pickDuration(
            context,
            title: 'Long break',
            options: _longBreakOptions,
            current: settings.longBreakDurationMinutes,
            onPicked: notifier.setLongBreakDurationMinutes,
          ),
        ),
        ListTile(
          key: const Key('focus_sprints_before_long_break_tile'),
          leading: const Icon(Icons.repeat, color: Color(0xFF9CA3AF)),
          title: const Text(
            'Sprints before a long break',
            style: TextStyle(
                fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          subtitle: const Text(
            'The count runs across Outcomes and Actions.',
            style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
          trailing: _valueLabel('${settings.sprintsBeforeLongBreak}',
              const Key('focus_sprints_before_long_break_value')),
          onTap: () => _pickDuration(
            context,
            title: 'Sprints before a long break',
            options: _sprintsBeforeLongBreakOptions,
            current: settings.sprintsBeforeLongBreak,
            onPicked: notifier.setSprintsBeforeLongBreak,
            unit: 'sprints',
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(
            'The count starts over after a long break, or after a gap '
            'with no Sprint as long as a long break.',
            style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
        ),
      ],
    );
  }

  /// The setting's value, on the right of its row.
  static Widget _valueLabel(String value, Key key) => Text(
        value,
        key: key,
        style: const TextStyle(
          fontWeight: FontWeight.w500,
          color: Color(0xFF374151),
        ),
      );

  Future<void> _pickDuration(
    BuildContext context, {
    required String title,
    required List<int> options,
    required int current,
    required Future<void> Function(int) onPicked,
    String unit = 'minutes',
  }) async {
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(title),
        children: options
            .map((m) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, m),
                  child: Text(
                    '$m $unit',
                    style: TextStyle(
                      fontWeight: m == current
                          ? FontWeight.w700
                          : FontWeight.normal,
                    ),
                  ),
                ))
            .toList(),
      ),
    );
    if (picked != null) await onPicked(picked);
  }
}

// ---------------------------------------------------------------------------
// Weekly review settings
// ---------------------------------------------------------------------------

class _PeriodicReviewSettings extends ConsumerWidget {
  const _PeriodicReviewSettings();

  String _formatLastCompleted(DateTime? when) {
    if (when == null) return 'Never';
    final local = when.toLocal();
    return '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(periodicReviewSettingsProvider);
    final notifier = ref.read(periodicReviewSettingsProvider.notifier);
    final reviewNotifier = ref.read(periodicReviewProvider.notifier);
    final lastCompleted = ref.watch(periodicReviewLastCompletedProvider);

    return Column(
      children: [
        ListTile(
          key: const Key('periodic_review_time_tile'),
          leading: const Icon(Icons.schedule_outlined,
              color: Color(0xFF9CA3AF)),
          title: const Text(
            'Remind me at',
            style: TextStyle(
                fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          subtitle: Text(
            settings.notificationTime.format(context),
            style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
          onTap: () async {
            final picked = await showTimePicker(
              context: context,
              initialTime: settings.notificationTime,
            );
            if (picked != null) {
              await notifier.setNotificationTime(picked);
            }
          },
        ),
        SwitchListTile(
          key: const Key('periodic_review_notification_toggle'),
          secondary: const Icon(Icons.notifications_outlined,
              color: Color(0xFF9CA3AF)),
          title: const Text(
            'Weekly Review Reminder',
            style: TextStyle(
                fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          value: settings.notificationEnabled,
          onChanged: (v) {
            notifier.setNotificationEnabled(v);
            ref
                .read(notificationPermissionProvider.notifier)
                .reminderSwitched(on: v);
          },
        ),
        if (settings.notificationEnabled)
          const NotificationPermissionDeniedRow(),
        SwitchListTile(
          key: const Key('periodic_review_banner_toggle'),
          secondary: const Icon(Icons.campaign_outlined,
              color: Color(0xFF9CA3AF)),
          title: const Text(
            'Show Weekly Review banner',
            style: TextStyle(
                fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          subtitle: const Text(
            'A reminder banner once a weekly review is due.',
            style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
          value: settings.bannerEnabled,
          onChanged: (v) => notifier.setBannerEnabled(v),
        ),
        ListTile(
          key: const Key('periodic_review_last_completed_tile'),
          leading: const Icon(Icons.history, color: Color(0xFF9CA3AF)),
          title: const Text(
            'Last completed',
            style: TextStyle(
                fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          subtitle: Text(
            _formatLastCompleted(lastCompleted),
            style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
        ),
        ListTile(
          key: const Key('start_periodic_review_tile'),
          leading: const Icon(Icons.refresh, color: Color(0xFF059669)),
          title: const Text(
            'Start Weekly Review',
            style: TextStyle(
              fontWeight: FontWeight.w500,
              color: Color(0xFF059669),
            ),
          ),
          subtitle: const Text(
            'Walk through the wizard now without waiting for the cadence.',
            style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
          onTap: () {
            context.pop();
            // Reset the wizard cursor to the intro; the screen's initState
            // reloads every step's snapshot so a manual start sees current
            // state (and the intro's estimate).
            reviewNotifier.goToStep(PeriodicReviewNotifier.kStepIntro);
            context.push('/periodic-review');
          },
        ),
      ],
    );
  }
}

class _EveningShutdownSettings extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(shutdownSettingsProvider);
    final notifier = ref.read(shutdownSettingsProvider.notifier);

    return Column(
      children: [
        ListTile(
          key: const Key('shutdown_time_tile'),
          leading: const Icon(Icons.nightlight_outlined,
              color: Color(0xFF9CA3AF)),
          title: const Text(
            'Shutdown time',
            style: TextStyle(
                fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          subtitle: Text(
            settings.shutdownTime.format(context),
            style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
          onTap: () async {
            final picked = await showTimePicker(
              context: context,
              initialTime: settings.shutdownTime,
            );
            if (picked != null && context.mounted) {
              final planningTime =
                  ref.read(focusSessionPlanningSettingsProvider).planningTime;
              if (_refuseEqualRitualTimes(context, picked, planningTime)) return;
              await notifier.setShutdownTime(picked);
            }
          },
        ),
        SwitchListTile(
          key: const Key('shutdown_notification_toggle'),
          secondary: const Icon(Icons.notifications_outlined,
              color: Color(0xFF9CA3AF)),
          title: const Text(
            'Notify me at shutdown time',
            style: TextStyle(
                fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          value: settings.notificationEnabled,
          onChanged: (v) {
            notifier.setNotificationEnabled(v);
            ref
                .read(notificationPermissionProvider.notifier)
                .reminderSwitched(on: v);
          },
        ),
        if (settings.notificationEnabled)
          const NotificationPermissionDeniedRow(),
        SwitchListTile(
          key: const Key('shutdown_banner_toggle'),
          secondary:
              const Icon(Icons.campaign_outlined, color: Color(0xFF9CA3AF)),
          title: const Text(
            'Show banner at shutdown time',
            style: TextStyle(
                fontWeight: FontWeight.w500, color: Color(0xFF374151)),
          ),
          subtitle: const Text(
            'A reminder banner after your configured shutdown time.',
            style: TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
          ),
          value: settings.bannerEnabled,
          onChanged: (v) => notifier.setBannerEnabled(v),
        ),
      ],
    );
  }
}

/// Shown under a Ritual's reminder switch when the switch is on but the OS
/// blocks notifications, so a silent reminder is never a mystery.
class NotificationPermissionDeniedRow extends ConsumerWidget {
  const NotificationPermissionDeniedRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final allowed = ref.watch(notificationPermissionProvider);
    if (allowed) return const SizedBox.shrink();
    return ListTile(
      key: const Key('notification_permission_denied_row'),
      leading: const Icon(Icons.notifications_off_outlined,
          color: Color(0xFFB45309)),
      title: const Text(
        'Notifications are turned off for Jeeves, so this reminder will not appear.',
        style: TextStyle(fontSize: 13, color: Color(0xFF374151)),
      ),
      subtitle: const Text(
          'If no prompt appears, enable notifications for Jeeves in system settings.'),
      trailing: TextButton(
        key: const Key('notification_permission_request_button'),
        onPressed: () =>
            ref.read(notificationPermissionProvider.notifier).request(),
        child: const Text('Allow'),
      ),
    );
  }
}
