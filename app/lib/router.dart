import 'package:flutter/foundation.dart';
import 'package:go_router/go_router.dart';

import 'auth/auth_mode.dart';
import 'auth/session_gate.dart';
import 'screens/add_to_plan/add_to_plan_screen.dart';
import 'screens/app_shell.dart';
import 'screens/auth/login_screen.dart';
import 'screens/auth/register_screen.dart';
import 'screens/bulk_add/bulk_add_screen.dart';
import 'screens/done/done_screen.dart';
import 'screens/enrolment/enrolment_ceremony_screen.dart';
import 'screens/folder_sync/folder_sync_screen.dart';
import 'screens/habits/habit_calendar_screen.dart';
import 'screens/habits/habit_detail_pane.dart';
import 'screens/habits/habit_focus_screen.dart';
import 'screens/habits/habits_screen.dart';
import 'screens/inbox/inbox_screen.dart';
import 'screens/next/next_screen.dart';
import 'screens/folder/folder_screen.dart';
import 'screens/periodic_review/periodic_review_screen.dart';
import 'screens/project/add_outcomes_screen.dart';
import 'screens/project/project_screen.dart';
import 'screens/projects/projects_screen.dart';
import 'screens/place_management/place_management_screen.dart';
import 'screens/place_page/place_page_screen.dart';
import 'screens/planning/focus_session_planning_screen.dart';
import 'screens/settings/settings_screen.dart';
import 'screens/statistics/estimates_screen.dart';
import 'screens/statistics/statistics_screen.dart';
import 'screens/tag_management/tag_management_screen.dart';
import 'screens/time_window_management/time_window_management_screen.dart';
import 'screens/someday_maybe/someday_maybe_screen.dart';
import 'screens/someday_maybe/sublist_screen.dart';
import 'screens/sync_health/sync_health_screen.dart';
import 'screens/task_detail/new_outcome_screen.dart';
import 'screens/task_detail/task_detail_screen.dart';
import 'screens/time_page/time_page_screen.dart';
import 'screens/trash/trash_screen.dart';
import 'screens/waiting_for/waiting_for_screen.dart';
import 'screens/active_focus_screen.dart';
import 'screens/focus_screen.dart';
import 'screens/import_screen.dart';
import 'screens/inbox/clarify_inbox_flow_screen.dart';
import 'screens/inbox/inbox_clarify_screen.dart';
import 'screens/search/search_screen.dart';
import 'screens/shutdown/shutdown_ritual_screen.dart';

/// Creates the router redirect function with a configurable [swsMode] flag and
/// session [gate].
///
/// The production router uses [appRouterRedirect], which bakes in the
/// [isSwsMode] compile-time constant and the live [sessionGateNotifier]. This
/// factory lets tests drive both without a build flavour and without a
/// `ProviderScope`.
GoRouterRedirect buildAppRouterRedirect({
  bool swsMode = isSwsMode,
  ValueListenable<SessionGate>? gate,
}) => (context, state) {
  // In SWS mode the wallet is the identity — there is no email signup, so
  // /register is meaningless. Bounce any stale deep link / nav entry back to
  // /login where the "Connect wallet" flow lives.
  if (swsMode && state.matchedLocation == '/register') return '/login';

  // **Nothing here routes anybody *to* enrolment.** Enrolment is opt-in
  // (issue #673): local-only is a supported steady state, so a signed-in,
  // un-enrolled device runs the app like any other and reaches the ceremony
  // only by navigating there itself — from Settings, or from the
  // first-launch card. The router used to pin every location to
  // `/enrolment`, which on a device with no network was a trap with no way
  // back to the user's own data.
  //
  // What remains is the negative half: keeping the ceremony out of reach of
  // the two sessions it cannot mean anything for. Bouncing *off* a route is
  // not routing *to* one.
  switch ((gate ?? sessionGateNotifier).value) {
    case SessionGate.checking:
    case SessionGate.signedInNotEnrolled:
      // Restore has not answered, or it has and the answer changes nothing
      // about where the user may be.
      return null;
    case SessionGate.signedOut:
    case SessionGate.ready:
      // The screen has nothing to say to either: a signed-out device has no
      // account to enrol against, and an enrolled one is done — which is
      // also how a completed ceremony hands the user back to the app.
      return state.matchedLocation == EnrolmentCeremonyScreen.routePath
          ? '/inbox'
          : null;
  }
  // Unauthenticated users are deliberately *not* forced to /login: the app
  // is fully usable local-only, so signing out from Settings stays on
  // Settings and /login is always something the user can back out of.
};

/// Top-level redirect callback used by [appRouter].
///
/// Exported as a named symbol so router unit tests can wire up a stub-route
/// router with the real redirect logic, catching regressions without needing
/// every screen's provider dependencies.
final GoRouterRedirect appRouterRedirect = buildAppRouterRedirect();

final appRouter = GoRouter(
  initialLocation: '/inbox',
  redirect: appRouterRedirect,
  // Kept for the one move the gate still makes: a completed ceremony has to
  // hand the user back to the app, and without this the bounce would wait for
  // the next navigation.
  refreshListenable: sessionGateNotifier,
  routes: [
    GoRoute(path: '/login', builder: (context, state) => const LoginScreen()),
    GoRoute(
      path: '/register',
      builder: (context, state) => const RegisterScreen(),
    ),
    GoRoute(
      path: '/focus-session-planning',
      builder: (context, state) => const FocusSessionPlanningScreen(),
    ),
    GoRoute(
      path: '/add-to-plan',
      builder: (context, state) => const AddToPlanScreen(),
    ),
    // The Outcome detail page in its create state, reached from the
    // "Create" row on "Add to Today's Plan" (issue #1358). One definition of
    // the route, so the app router and the test routers cannot drift.
    NewOutcomeScreen.route,
    GoRoute(
      path: '/periodic-review',
      builder: (context, state) => const PeriodicReviewScreen(),
    ),
    GoRoute(
      path: '/shutdown',
      builder: (context, state) => ShutdownRitualScreen(
        allDone: state.uri.queryParameters['allDone'] == '1',
      ),
    ),
    GoRoute(
      path: '/settings',
      builder: (context, state) => const SettingsScreen(),
    ),
    // Outside the shell, like /settings: management lists opened from Settings.
    for (final kind in TagManagementKind.values)
      GoRoute(
        path: kind.routePath,
        builder: (context, state) => TagManagementScreen(kind: kind),
      ),
    // Outside the shell, like the other management lists.
    GoRoute(
      path: TimeWindowManagementScreen.routePath,
      builder: (context, state) => const TimeWindowManagementScreen(),
    ),
    // Outside the shell too: the user's named places (issue #55).
    GoRoute(
      path: '/manage/places',
      builder: (context, state) => const PlaceManagementScreen(),
    ),
    // Outside the shell, like /settings: it is an account of what happened
    // rather than a place in the app. Nothing routes here on its own — the
    // drawer indicator pushes it, and only while there is something to report.
    GoRoute(
      path: SyncHealthScreen.routePath,
      builder: (context, state) => const SyncHealthScreen(),
    ),
    // Outside the shell, like /settings: a ceremony rather than a place in the
    // app. Nothing routes here — Settings and the first-launch card push it, on
    // purpose, and the user can back out of it at any point.
    GoRoute(
      path: EnrolmentCeremonyScreen.routePath,
      builder: (context, state) => const EnrolmentCeremonyScreen(),
    ),
    // Outside the shell, like the enrolment ceremony: pushed from Settings only.
    GoRoute(
      path: FolderSyncScreen.routePath,
      builder: (context, state) => const FolderSyncScreen(),
    ),
    // Outside the shell, like /settings: the ledger in full, opened from the
    // Statistics page's card. It is a page over that page, not a place in the
    // app, and its way back names where it leads (issue #51).
    GoRoute(
      path: EstimatesScreen.routePath,
      builder: (context, state) => const EstimatesScreen(),
    ),
    ShellRoute(
      builder: (context, state, child) => AppShell(child: child),
      routes: [
        GoRoute(
          path: '/inbox',
          builder: (context, state) => const InboxScreen(),
        ),
        GoRoute(path: '/next', builder: (context, state) => const NextScreen()),
        // Every Outcome with a Place, grouped by Place (issue #55).
        // "?place=<id>" opens the page at that Place.
        GoRoute(
          path: '/places',
          builder: PlacePageScreen.buildRoute,
        ),
        GoRoute(
          path: '/time',
          builder: (context, state) => const TimePageScreen(),
        ),
        GoRoute(
          path: '/folders/:id',
          builder: (context, state) =>
              FolderScreen(folderTagId: state.pathParameters['id']!),
        ),
        GoRoute(
          path: '/waiting-for',
          builder: (context, state) => const WaitingForScreen(),
        ),
        GoRoute(
          path: '/someday-maybe',
          builder: (context, state) => const SomedayMaybeScreen(),
        ),
        // A Sublist's own list — the Outcomes filed under that Sublist,
        // reached from the drawer's Sublist rows (issue #1305).
        GoRoute(
          path: '/sublists/:id',
          builder: (context, state) =>
              SublistScreen(sublistTagId: state.pathParameters['id']!),
        ),
        // Every Project on one tab (#1333). The Project's own page stays
        // outside the shell, pushed over this tab.
        GoRoute(
          path: '/projects',
          builder: (context, state) => const ProjectsScreen(),
        ),
        GoRoute(
          path: '/habits',
          builder: (context, state) => const HabitsScreen(),
        ),
        // Statistics: what the app knows about the work, not a list of it
        // (issue #51).
        GoRoute(
          path: StatisticsScreen.routePath,
          builder: (context, state) => const StatisticsScreen(),
        ),
        GoRoute(
          path: '/focus',
          builder: (context, state) => const FocusScreen(),
        ),
        GoRoute(path: '/done', builder: (context, state) => const DoneScreen()),
        GoRoute(
          path: '/trash',
          builder: (context, state) => const TrashScreen(),
        ),
      ],
    ),
    GoRoute(
      path: '/inbox/:id/clarify',
      builder: (context, state) =>
          InboxClarifyScreen(captureId: state.pathParameters['id']!),
    ),
    // The Inbox's one-step clarify flow (#1166), opened by the Inbox's own
    // Clarify action too (#1232). Outside the shell, beside the standalone
    // clarify screen: a sitting over the Inbox, not a place in the app.
    GoRoute(
      path: ClarifyInboxFlowScreen.routePath,
      builder: (context, state) => const ClarifyInboxFlowScreen(),
    ),
    // A Project's page (#1761), pushed over the shell like an Outcome's page.
    GoRoute(
      path: '/projects/:id',
      builder: (context, state) =>
          ProjectScreen(projectId: state.pathParameters['id']!),
    ),
    // "Add Outcomes", pushed from that page (#1775).
    GoRoute(
      path: '/projects/:id/add',
      builder: (context, state) =>
          AddOutcomesScreen(projectId: state.pathParameters['id']!),
    ),
    GoRoute(
      path: '/habits/new',
      builder: (context, state) => const HabitDetailScreen(habitId: null),
    ),
    GoRoute(
      path: '/habits/:id/focus',
      builder: (context, state) =>
          HabitFocusScreen(habitId: state.pathParameters['id']!),
    ),
    GoRoute(
      path: '/habits/:id/calendar',
      builder: (context, state) =>
          HabitCalendarScreen(habitId: state.pathParameters['id']!),
    ),
    GoRoute(
      path: '/habits/:id',
      builder: (context, state) => HabitDetailScreen(
        habitId: state.pathParameters['id']!,
        justCreated: state.uri.queryParameters['new'] == '1',
      ),
    ),
    GoRoute(
      path: '/task/:id',
      builder: (context, state) =>
          TaskDetailScreen(todoId: state.pathParameters['id']!),
    ),
    GoRoute(
      path: '/focus/active',
      builder: (context, state) => const ActiveFocusScreen(),
    ),
    GoRoute(path: '/import', builder: (context, state) => const ImportScreen()),
    GoRoute(
      path: '/search',
      builder: (context, state) => const SearchScreen(),
    ),
    // The bulk add page: fill a Folder or a Label from one searchable list.
    // Outside the shell, like /search: it is a page over the list the user
    // came from, not a place in the app.
    GoRoute(
      path: BulkAddScreen.routePath,
      builder: (context, state) => BulkAddScreen(
        targetTagId: state.pathParameters['tagId']!,
      ),
    ),
  ],
);
