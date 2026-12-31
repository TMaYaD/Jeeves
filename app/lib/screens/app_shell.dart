import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../models/ritual.dart';
import '../providers/focus_session_planning_provider.dart';
import '../providers/inbox_provider.dart';
import '../providers/gtd_lists_provider.dart';
import '../providers/projects_provider.dart';
import '../providers/sync_status_provider.dart';
import '../providers/tags_provider.dart';
import '../widgets/app_title_bar/app_title_bar.dart';
import '../widgets/capture/capture_action.dart';
import '../widgets/capture/capture_sheet.dart';
import '../widgets/jeeves_logo.dart';
import '../widgets/list_commands.dart';
import '../widgets/nudge_banner.dart';
import 'common/filtered_scaffold.dart';
import 'inbox/clarify_inbox_flow_screen.dart';
import 'statistics/statistics_screen.dart';
import 'sync_health/sync_health_copy.dart';
import 'sync_health/sync_health_screen.dart';

/// The shared title-bar title for each shell route, keyed by [GoRouterState]
/// path. The bar's title is a pure function of route state, owned above the
/// child screens — the children no longer hand-roll their own header. "Now" is
/// the user-facing label for `/focus` (epic #35); the route and internal
/// identifiers stay Focus (CONTEXT.md divergence list).
const Map<String, String> shellRouteTitles = {
  '/inbox': 'Inbox',
  '/focus': 'Now',
  '/next': 'Next',
  '/time': 'Time',
  '/places': 'Places',
  '/waiting-for': 'Waiting For',
  '/someday-maybe': 'Someday/Maybe',
  '/projects': 'Projects',
  '/habits': 'Habits',
  '/statistics': 'Statistics',
  '/done': 'Done',
  '/trash': 'Trash',
};

/// The Folder tag id in a `/folders/:id` location, else null.
String? folderIdFromLocation(String location) {
  const prefix = '/folders/';
  return location.startsWith(prefix) ? location.substring(prefix.length) : null;
}

/// The Sublist tag id in a `/sublists/:id` location, else null.
String? sublistIdFromLocation(String location) {
  const prefix = '/sublists/';
  return location.startsWith(prefix) ? location.substring(prefix.length) : null;
}

/// The shell routes whose list the sidebar filters narrow; the funnel and the
/// filter sidebar appear on exactly these.
///
/// The Inbox is not one of them: a Capture carries no Labels, no energy and no time
/// estimate, only tag hints, so narrowing the Inbox would hide Captures the user has yet
/// to process.
const Set<String> filteredShellRoutes = {
  '/next',
  '/time',
  '/places',
  '/waiting-for',
  '/someday-maybe',
  '/done',
  '/trash',
};

/// Whether the sidebar filters narrow the list on [location].
///
/// The Sublist pages are filtered lists too: a Sublist's Outcomes answer the
/// same Labels, energy and estimate filters as Someday/Maybe, so those pages
/// carry the funnel and the filter sidebar as well.
bool isFilteredShellRoute(String location) =>
    filteredShellRoutes.contains(location) ||
    sublistIdFromLocation(location) != null;

/// Persistent scaffold with a collapsible left drawer navigation.
///
/// The [child] is rendered in the body; routes inside the [ShellRoute]
/// automatically replace the body while keeping the drawer state consistent.
///
/// [ListCommandsHost] listens for the list-screen keys — Search and Capture —
/// wherever the focus is, so they work from every list view.
class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final location = GoRouterState.of(context).uri.path;
    final folderId = folderIdFromLocation(location);
    final folderName = folderId == null
        ? null
        : ref
            .watch(folderTagsProvider)
            .asData
            ?.value
            .where((t) => t.id == folderId)
            .map((t) => t.name)
            .firstOrNull;
    final sublistId = sublistIdFromLocation(location);
    final sublistName = sublistId == null
        ? null
        : ref
            .watch(orderedSublistsProvider)
            .where((t) => t.id == sublistId)
            .map((t) => t.name)
            .firstOrNull;
    final title =
        folderName ?? sublistName ?? shellRouteTitles[location] ?? '';

    // The sidebar filters narrow these routes' lists, so these are the routes
    // that carry the funnel, the filter sidebar and the active-filter strip.
    final isFiltered = isFilteredShellRoute(location);

    // The Inbox route carries the unprocessed-capture count as a typed badge;
    // every other shell route shows none. Null at zero preserves the prior
    // "only when > 0" behaviour. `.value` (not `.asData?.value`) retains the
    // last-rendered count across a transient loading/error state (e.g. a
    // brief error during re-subscription), so the badge doesn't flicker away.
    final inboxCount = ref.watch(inboxItemsProvider).value?.length ?? 0;
    // One condition for the Inbox's badge and its Clarify action, so the two
    // come and go together: the Inbox offers nothing to clarify while it is
    // empty.
    final inboxHoldsCaptures = location == '/inbox' && inboxCount > 0;
    final badge = inboxHoldsCaptures
        ? AppTitleBarBadge(
            count: inboxCount,
            semanticsLabel: '$inboxCount unprocessed captures',
          )
        : null;

    // The Now route offers Re-plan as a shared-title-bar page action while the
    // user is in an open session (the shutdown-callout state,
    // #499) — mirroring the Inbox badge: the same route-derived condition,
    // supplied top-down to the bar rather than hand-rolled inside the screen.
    // The Inbox, Now and Folder routes are the three that supply page
    // actions; every other shell route supplies none.
    final showReplan =
        location == '/focus' && ref.watch(hasOpenSessionProvider);
    // While a live Focus, Inbox too full or the Weekly Review holds the Today's
    // Tasks empty state, the same slot offers Daily Planning, which that nudge
    // has pushed out of the empty state. Exclusive with Re-plan: the empty
    // state only renders without an open session.
    final head = ref.watch(nudgeSurfaceHeadProvider);
    final planningPushedOut = location == '/focus' &&
        !showReplan &&
        (head is LiveFocusHead ||
            head is InboxTooFullHead ||
            (head is RitualHead && head.ritual == RitualId.weeklyReview));
    final folderPageActions = folderId != null
        ? [
            // Bulk add fills the Folder from one searchable list of open
            // Outcomes (#1070). The page is pushed, so back returns here.
            AppTitleBarAction(
              key: const Key('folder_bulk_add'),
              icon: Icons.playlist_add,
              label: 'Bulk add',
              onPressed: () => context.push('/bulk-add/$folderId'),
            ),
          ]
        : const <AppTitleBarAction>[];
    final otherPageActions = inboxHoldsCaptures
        ? [
            // Clarify walks the Inbox one Capture at a time (#1232) — the
            // same flow the Inbox too full Banner opens, at any Inbox size.
            // `push`, not `go`: the Inbox stays underneath the flow.
            AppTitleBarAction(
              key: const Key('inbox_clarify_action'),
              // A tick with a list sweeping out beside it: the Inbox being
              // cleared, one Capture at a time. Material Symbols, since the
              // built-in `Icons` has no equivalent.
              icon: Symbols.sweep,
              label: 'Clarify',
              onPressed: () => context.push(ClarifyInboxFlowScreen.routePath),
            ),
          ]
        : showReplan
            ? [
                AppTitleBarAction(
                  key: const Key('focus_add_to_plan'),
                  icon: Icons.add,
                  label: 'Add',
                  onPressed: () => context.push('/add-to-plan'),
                ),
                AppTitleBarAction(
                  key: const Key('focus_replan'),
                  icon: Icons.wb_sunny_outlined,
                  label: 'Re-plan',
                  onPressed: () => context.go('/focus-session-planning'),
                ),
              ]
            : planningPushedOut
                ? [
                    AppTitleBarAction(
                      key: const Key('focus_plan_the_day'),
                      icon: Icons.wb_sunny_outlined,
                      // One action, one name: the Now screen uses the same label.
                      label: 'Plan the Day',
                      onPressed: () => context.go('/focus-session-planning'),
                    ),
                  ]
                : const <AppTitleBarAction>[];
    // The Folder's own action joins the shell's, never replaces it.
    final pageActions = [...folderPageActions, ...otherPageActions];

    return ListCommandsHost(
      // `/search` sits outside the shell, so it covers the list screen and
      // takes the commands with it; Capture's sheet stands on the root
      // navigator for the same reason.
      openSearch: () => context.push('/search'),
      openCapture: () => showCaptureSheet(context),
      child: FilteredScaffold(
        filtered: isFiltered,
        drawer: const CustomDrawer(),
        appBarBuilder: (filter) => AppTitleBar(
          title: title,
          badge: badge,
          pageActions: pageActions,
          leading: AppTitleBarLeading.drawer,
          // Capture is pinned on every shell route except the Inbox, whose
          // QuickAddBar already serves capture — a second affordance would be
          // redundant (owner ruling, #458). Mirrors the badge/pageActions
          // top-down pattern: the bar stays a pure function of route state.
          pinnedAction: location == '/inbox' ? null : captureAction(context),
          // The pinned filter slot, right of capture, on the routes the
          // sidebar filters narrow.
          filter: filter,
        ),
        bodyBuilder: (context, activeFilterBar) => Column(
          children: [
            // The Now screen carries its nudge in the Today's Tasks empty
            // state instead of a Banner.
            if (location != '/focus') const NudgeBanner(),
            // The strip names the filters narrowing the route's list; the
            // routes that are not filtered get no strip at all.
            activeFilterBar,
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

class CustomDrawer extends ConsumerWidget {
  const CustomDrawer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final location = GoRouterState.of(context).uri.path;
    final inboxCount = ref.watch(inboxItemsProvider).asData?.value.length ?? 0;
    final nextCount = ref.watch(nextProvider).asData?.value.length ?? 0;
    final waitingForCount = ref.watch(waitingForProvider).asData?.value.length ?? 0;
    final somedayMaybeCount =
        ref.watch(somedayMaybeProvider).asData?.value.length ?? 0;
    final syncAsync = ref.watch(syncStatusProvider);
    // A throwing health read is a red indicator with nothing behind it: we do
    // not know what to report, so the tile must not offer to explain.
    final syncIndication = syncAsync.hasError
        ? (status: SyncStatus.error, hasSomethingToReport: false)
        : syncAsync.asData?.value;

    final folderTags = ref.watch(folderTagsProvider).asData?.value ?? [];
    // The Sublists the user made, in the order they put them in.
    final sublists = ref.watch(orderedSublistsProvider);
    // The number of rows on the Projects tab: the Projects themselves, not
    // their Outcomes.
    final projectCount = ref.watch(projectsProvider).asData?.value.length ?? 0;

    return Drawer(
      backgroundColor: Colors.white,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 16, 4),
              child: Row(
                children: [
                  // Pointillist at 32 px — threshold for auto, meets clear-space req
                  const JeevesLogo(size: 32),
                  const Spacer(),
                  SyncIndicator(indication: syncIndication),
                ],
              ),
            ),
            const Divider(height: 1, color: Color(0xFFF3F4F6)),
            // Search — fixed (non-scrollable) for consistent visibility
            ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 24),
              leading: const Icon(Icons.search,
                  color: Color(0xFF6B7280)),
              title: const Text(
                'Search',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                  color: Color(0xFF374151),
                ),
              ),
              trailing: Text(
                listShortcutKeysFor(defaultTargetPlatform, isWeb: kIsWeb)
                    .drawerHint,
                style: const TextStyle(
                  fontSize: 11,
                  color: Color(0xFF9CA3AF),
                ),
              ),
              onTap: () {
                Navigator.pop(context);
                context.push('/search');
              },
            ),
            const Divider(height: 1, color: Color(0xFFF3F4F6)),
            // Nav items — scrollable to accommodate all list types + folders
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 8),
                  _buildNavItem(context,
                      icon: Icons.inbox_outlined,
                      title: 'Inbox',
                      path: '/inbox',
                      location: location,
                      count: inboxCount),
                  // User-facing title is "Now" (epic #35 design review);
                  // the route and internal identifiers stay Focus — see
                  // CONTEXT.md's term-unification divergence list.
                  _buildNavItem(context,
                      icon: Icons.center_focus_strong_outlined,
                      title: 'Now',
                      path: '/focus',
                      location: location),
                  _buildNavItem(context,
                      icon: Icons.check_circle_outline,
                      title: 'Next',
                      path: '/next',
                      location: location,
                      count: nextCount),
                  _buildNavItem(context,
                      icon: Icons.schedule_outlined,
                      title: 'Time',
                      path: '/time',
                      location: location),
                  _buildNavItem(context,
                      icon: Icons.place_outlined,
                      title: 'Places',
                      path: '/places',
                      location: location),
                  _buildNavItem(context,
                      icon: Icons.hourglass_empty,
                      title: 'Waiting For',
                      path: '/waiting-for',
                      location: location,
                      count: waitingForCount),
                  _buildNavItem(context,
                      icon: Icons.star_border,
                      title: 'Someday/Maybe',
                      path: '/someday-maybe',
                      location: location,
                      count: somedayMaybeCount),
                  // The Sublists, indented under Someday/Maybe: they are parts
                  // of Someday/Maybe, not places of their own. Each carries the
                  // number of Outcomes filed under it.
                  ...sublists.map((sublist) => _buildSublistTile(
                      context, ref, sublist.id, sublist.name, location)),
                  // One entry for every Project (#1333): a Project gets no
                  // row of its own here. Its count is the number of Projects.
                  _buildNavItem(context,
                      icon: Icons.account_tree_outlined,
                      title: 'Projects',
                      path: '/projects',
                      location: location,
                      count: projectCount),
                  _buildNavItem(context,
                      icon: Icons.repeat,
                      title: 'Habits',
                      path: '/habits',
                      location: location),
                  // Statistics sits with the places the user works in, not with
                  // the records: it is what the app knows about the work so far
                  // (issue #51).
                  _buildNavItem(context,
                      icon: Icons.insights_outlined,
                      title: 'Statistics',
                      path: StatisticsScreen.routePath,
                      location: location),
                  const SizedBox(height: 8),
                  const Divider(height: 1, color: Color(0xFFF3F4F6)),
                  const SizedBox(height: 16),
                  _buildSectionHeader('FOLDERS'),
                  ...folderTags.map((t) => ListTile(
                        contentPadding:
                            const EdgeInsets.symmetric(horizontal: 24),
                        leading: const Icon(Icons.folder_outlined,
                            color: Color(0xFF9CA3AF)),
                        title: Text(t.name,
                            style: const TextStyle(
                                fontSize: 14, color: Color(0xFF374151))),
                        selected: location == '/folders/${t.id}',
                        selectedTileColor: const Color(0xFFEFF6FF),
                        onTap: () {
                          context.go('/folders/${t.id}');
                          Navigator.pop(context);
                        },
                      )),
                  const SizedBox(height: 8),
                  const Divider(height: 1, color: Color(0xFFF3F4F6)),
                  const SizedBox(height: 8),
                  // Record group — Done and Trash are records, not working
                  // lists: de-emphasised, no count badges (record size is
                  // not actionable signal), scrolls with the nav column.
                  _buildNavItem(context,
                      icon: Icons.task_alt,
                      title: 'Done',
                      path: '/done',
                      location: location,
                      muted: true),
                  _buildNavItem(context,
                      icon: Icons.delete_outline,
                      title: 'Trash',
                      path: '/trash',
                      location: location,
                      muted: true),
                  const SizedBox(height: 8),
                ],
              ),
              ),
            ),
            const Divider(height: 1, color: Color(0xFFF3F4F6)),
            ListTile(
              key: const Key('settings_tile'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              leading: const Icon(Icons.settings_outlined,
                  color: Color(0xFF9CA3AF)),
              title: const Text(
                'Settings',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                  color: Color(0xFF374151),
                ),
              ),
              onTap: () {
                Navigator.pop(context);
                context.push('/settings');
              },
            ),
          ],
        ),
      ),
    );
  }

  /// Builds one Sublist row: indented under Someday/Maybe, named, and carrying
  /// the number of Outcomes filed under it.
  Widget _buildSublistTile(
    BuildContext context,
    WidgetRef ref,
    String sublistId,
    String sublistName,
    String location,
  ) {
    final isSelected = location == '/sublists/$sublistId';
    // The count comes off the same list the Sublist's own page shows, so the
    // badge and the page can never disagree.
    final outcomes = ref.watch(sublistOutcomesProvider(sublistId));
    final count = outcomes.asData?.value.length ?? 0;
    return ListTile(
      contentPadding: const EdgeInsets.only(left: 80, right: 24),
      title: Text(
        sublistName,
        style: TextStyle(
          fontSize: 14,
          fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
          color: isSelected ? const Color(0xFF2563EB) : const Color(0xFF374151),
        ),
      ),
      trailing: count > 0
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                  color: const Color(0xFFF3F4F6),
                  borderRadius: BorderRadius.circular(4)),
              child: Text('$count',
                  style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF4B5563))),
            )
          : null,
      selected: isSelected,
      selectedTileColor: const Color(0xFFEFF6FF),
      onTap: () {
        context.go('/sublists/$sublistId');
        Navigator.pop(context);
      },
    );
  }

  Widget _buildSectionHeader(String title, {int? badge}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
      child: Row(
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              letterSpacing: 1.2,
              color: Color(0xFF9CA3AF),
            ),
          ),
          if (badge != null) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: const Color(0xFF2563EB),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                '$badge',
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Builds one drawer nav tile. [muted] renders the de-emphasised record
  /// idiom (grey icon, smaller label — matching the FOLDERS tiles) used by
  /// the Done / Trash group; the selected-state highlight still applies.
  Widget _buildNavItem(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String path,
    required String location,
    int count = 0,
    bool muted = false,
  }) {
    final isSelected = location.startsWith(path);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 24),
      leading: Icon(icon,
          color: isSelected
              ? const Color(0xFF2563EB)
              : muted
                  ? const Color(0xFF9CA3AF)
                  : const Color(0xFF6B7280)),
      title: Text(
        title,
        style: TextStyle(
          fontSize: muted ? 14 : 16,
          fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
          color:
              isSelected ? const Color(0xFF2563EB) : const Color(0xFF374151),
        ),
      ),
      trailing: count > 0
          ? Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                  color: const Color(0xFFF3F4F6),
                  borderRadius: BorderRadius.circular(4)),
              child: Text('$count',
                  style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF4B5563))),
            )
          : null,
      selected: isSelected,
      selectedTileColor: const Color(0xFFEFF6FF),
      onTap: () {
        context.go(path);
        Navigator.pop(context);
      },
    );
  }
}

/// Small sync indicator shown in the drawer header.
///
/// [SyncStatus.worthKnowing] differs from healthy in **both glyph and tone**,
/// because colour alone is not an accessible difference: amber against green can
/// collapse under deuteranopia at 20px. Filled `cloud_done` in green stays
/// healthy; the calm state is the outlined glyph in amber, a shape difference
/// readable with no colour at all.
///
/// Public **so that the tests assert this widget** rather than a second copy of
/// its status-to-(glyph, tone, tooltip) table. A test that re-declares the table
/// passes whatever the shell happens to render, which would leave the one thing
/// this surface exists to get right — the calm band being visibly neither
/// healthy nor an error — unguarded.
class SyncIndicator extends StatelessWidget {
  const SyncIndicator({super.key, required this.indication});
  final SyncIndication? indication;

  @override
  Widget build(BuildContext context) {
    final (icon, color, tooltip) = switch (indication?.status) {
      SyncStatus.localOnly => (Icons.cloud_off_outlined, const Color(0xFF9CA3AF), 'Local only'),
      SyncStatus.connecting => (Icons.cloud_upload_outlined, const Color(0xFF9CA3AF), 'Connecting'),
      SyncStatus.syncing => (Icons.cloud_sync, const Color(0xFF2563EB), 'Syncing'),
      SyncStatus.synced => (Icons.cloud_done, const Color(0xFF16A34A), 'Synced'),
      SyncStatus.worthKnowing => (
          Icons.cloud_done_outlined,
          const Color(0xFFF59E0B),
          syncHealthWorthKnowingTooltip,
        ),
      SyncStatus.error => (Icons.cloud_off, const Color(0xFFDC2626), 'Sync error'),
      SyncStatus.syncingThroughFolder => (
          Icons.folder_shared,
          const Color(0xFF16A34A),
          'Syncing through a folder',
        ),
      null => (Icons.cloud_outlined, const Color(0xFF9CA3AF), 'Checking sync'),
    };

    final glyph = Tooltip(
      message: tooltip,
      child: Icon(icon, size: 20, color: color),
    );

    // Tappable **iff there is something to report**, read off the same value the
    // glyph came from so the tile and its tappability cannot disagree. A healthy
    // device has no entry point at all — see docs/DESIGN.md § Sync health for
    // why that is a decision rather than an omission.
    if (indication?.hasSomethingToReport != true) return glyph;
    return InkWell(
      borderRadius: BorderRadius.circular(4),
      onTap: () {
        Navigator.pop(context);
        context.push(SyncHealthScreen.routePath);
      },
      child: Padding(padding: const EdgeInsets.all(8), child: glyph),
    );
  }
}
