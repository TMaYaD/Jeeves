import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/models/focus_session_planning_settings.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/providers/auth_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/focus_session_planning_settings_provider.dart';
import 'package:jeeves/providers/inbox_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/providers/outcome_filter_provider.dart';
import 'package:jeeves/providers/nudge_provider.dart';
import 'package:jeeves/providers/sync_health_detail_provider.dart';
import 'package:jeeves/providers/tag_filter_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/screens/common/tag_cloud.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';
import 'package:jeeves/widgets/nudge_banner.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../helpers/app_title_bar_test_helpers.dart';
import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

// ---------------------------------------------------------------------------
// Mock notifiers — no-ops async operations that touch platform channels
// ---------------------------------------------------------------------------

class _MockFocusSessionPlanningNotifier extends FocusSessionPlanningNotifier {
  @override
  Future<void> reEnterPlanning() async {}
}

class _MockFocusSessionPlanningSettingsNotifier
    extends FocusSessionPlanningSettingsNotifier {
  _MockFocusSessionPlanningSettingsNotifier(this._settings);
  final FocusSessionPlanningSettings _settings;

  @override
  FocusSessionPlanningSettings build() => _settings;
}

class _MockAuthNotifier extends AuthNotifier {
  _MockAuthNotifier({this.onLogout});
  final VoidCallback? onLogout;

  @override
  Future<String?> build() async => null; // no FlutterSecureStorage call

  @override
  Future<void> logout() async => onLogout?.call();
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

Widget _buildShellOnly({
  List<Capture> items = const [],
  Stream<List<Capture>>? inboxStream,
  VoidCallback? onLogout,
  String initialLocation = '/inbox',
  List<Tag> projectTags = const [],
  FocusSession? activeSession,
  List<Todo> sessionTasks = const [],
  FocusSessionPlanningSettings planningSettings =
      const FocusSessionPlanningSettings(bannerEnabled: false),
  NudgeSurfaceHead? head,
  void Function(WidgetRef ref)? captureRef,
}) {
  return ProviderScope(
    overrides: [
      outboxRefusalsProvider.overrideWith((_) => Stream.value(const [])),
      ...pinAllOnOneScreen,
      authTokenProvider.overrideWith(() => _MockAuthNotifier(onLogout: onLogout)),
      inboxItemsProvider
          .overrideWith((_) => inboxStream ?? Stream.value(items)),
      nextProvider.overrideWith((_) => Stream.value([])),
      waitingForProvider.overrideWith((_) => Stream.value([])),
      somedayMaybeProvider.overrideWith((_) => Stream.value([])),
      projectTagsProvider.overrideWith((_) => Stream.value(projectTags)),
      // The Sublists the drawer lists under Someday/Maybe — none here.
      orderedSublistsProvider.overrideWithValue(const []),
      contextTagsProvider.overrideWith((_) => Stream.value([])),
      // The filter sidebar mounts on every filtered route, and it reads the
      // tags-with-count stream — stub it so the shell test never opens a
      // real store.
      contextTagsWithCountProvider.overrideWith((_) => Stream.value([])),
      // The Now route's Re-plan page action derives from these two providers
      // (via hasOpenSessionProvider). Default them so the derived
      // provider never reaches the un-overridden databaseProvider — the
      // route-title iteration test mounts every shell route, /focus included.
      activeSessionProvider.overrideWith((_) => Stream.value(activeSession)),
      activeSessionTasksProvider.overrideWith((_) => Stream.value(sessionTasks)),
      focusSessionPlanningSelectedTasksProvider.overrideWith((_) => Stream.value([])),
      focusSessionPlanningProvider
          .overrideWith(() => _MockFocusSessionPlanningNotifier()),
      focusSessionPlanningSettingsProvider.overrideWith(
          () => _MockFocusSessionPlanningSettingsNotifier(planningSettings)),
      // AppShell now mounts NudgeBanner; the banner reads the Nudge queue,
      // which transitively depends on the database / synced-prefs that this
      // test does not mock. Force the queue empty so the banner is a no-op
      // and the test's focus on shell structure is preserved.
      nudgeQueueProvider.overrideWith((ref) => const <RitualId>[]),
      nudgeSurfaceHeadProvider.overrideWith((ref) => head),
    ],
    child: Consumer(
      builder: (context, ref, _) {
        captureRef?.call(ref);
        return MaterialApp(
          home: Builder(
            builder: (ctx) {
              final router = GoRouter(
                initialLocation: initialLocation,
                routes: [
                  // /focus-session-planning is outside the ShellRoute — matches
                  // production router where FocusSessionPlanningScreen renders
                  // without the AppShell wrapper.
                  GoRoute(
                    path: '/focus-session-planning',
                    builder: (_, _) => const Scaffold(body: Text('Planning body')),
                  ),
                  ShellRoute(
                    builder: (context, state, child) => AppShell(child: child),
                    routes: [
                      GoRoute(
                        path: '/inbox',
                        // Plain body — the drawer opens from the shared title bar's
                        // leading slot now, not a per-screen menu button.
                        builder: (_, _) => const Scaffold(body: Text('Inbox body')),
                      ),
                      GoRoute(
                        path: '/next',
                        builder: (_, _) => const Scaffold(body: Text('Next body')),
                      ),
                      GoRoute(
                        path: '/time',
                        builder: (_, _) => const Scaffold(body: Text('Time body')),
                      ),
                      GoRoute(
                        path: '/places',
                        builder: (_, _) => const Scaffold(body: Text('Places body')),
                      ),
                      GoRoute(
                        path: '/projects/:id',
                        builder: (_, state) => Scaffold(
                            body: Text('Project body ${state.pathParameters['id']}')),
                      ),
                      GoRoute(
                        path: '/sublists/:id',
                        builder: (_, state) => Scaffold(
                            body: Text('Sublist body ${state.pathParameters['id']}')),
                      ),
                      GoRoute(
                        path: '/waiting-for',
                        builder: (_, _) => const Scaffold(body: Text('Waiting For body')),
                      ),
                      GoRoute(
                        path: '/someday-maybe',
                        builder: (_, _) => const Scaffold(body: Text('Someday body')),
                      ),
                      GoRoute(
                        path: '/focus',
                        builder: (_, _) => const Scaffold(body: Text('Focus body')),
                      ),
                      GoRoute(
                        path: '/habits',
                        builder: (_, _) => const Scaffold(body: Text('Habits body')),
                      ),
                      GoRoute(
                        path: '/statistics',
                        builder: (_, _) =>
                            const Scaffold(body: Text('Statistics body')),
                      ),
                      GoRoute(
                        path: '/done',
                        builder: (_, _) => const Scaffold(body: Text('Done body')),
                      ),
                      GoRoute(
                        path: '/trash',
                        builder: (_, _) => const Scaffold(body: Text('Trash body')),
                      ),
                    ],
                  ),
                ],
              );
              return MaterialApp.router(routerConfig: router);
            },
          ),
        );
      },
    ),
  );
}

FocusSession _openSession() => FocusSession(
      id: 'test-session',
      userId: 'test-user',
      startedAt: DateTime.now().toIso8601String(),
      endedAt: null,
      currentTaskId: null,
    );

Todo _todo(String id, String title) => Todo(
      id: id,
      title: title,
      createdAt: DateTime.now(),
      doneAt: null,
      intent: 'next',
      userId: 'test-user',
    );

const _replanKey = Key('focus_replan');

/// One Capture in the Inbox — enough for the Inbox's Clarify action to show.
Capture _capture() => Capture(
      id: 'a',
      title: 'Buy milk',
      notes: null,
      captureSource: 'manual',
      createdAt: DateTime(2024, 1, 1),
      clarifiedAt: null,
      updatedAt: null,
      userId: 'local',
    );

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('AppShell renders CustomDrawer that can be opened', (tester) async {
    await tester.pumpWidget(_buildShellOnly());
    await tester.pump();

    // Drawer is initially hidden — the bar titles the route 'Inbox', so anchor
    // on a drawer-only marker (the Search tile's Ctrl+K hint) instead.
    expect(find.text('Ctrl+K'), findsNothing);

    // Open drawer via the shared title bar's leading (drawer) slot.
    await tester.tap(find.byKey(appTitleBarLeadingKey));
    await tester.pumpAndSettle();

    expect(find.text('Ctrl+K'), findsOneWidget);
    // The drawer only navigates: the Label filter lives in its own sidebar.
    expect(find.byType(TagCloud), findsNothing);
    // The bar's route title and the drawer's Inbox tile both read 'Inbox'.
    expect(find.text('Inbox'), findsWidgets);
    // Scroll the drawer to reveal sections further down.
    await tester.drag(find.byType(Drawer), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(find.text('FOLDERS'), findsOneWidget);
  });

  testWidgets('tapping a Folders tile opens that folder, closes the drawer, '
      'titles the bar with its name and marks the tile selected',
      (tester) async {
    final project = Tag(id: 'p1', name: 'Garden', type: 'project', userId: 'u');
    await tester.pumpWidget(_buildShellOnly(projectTags: [project]));
    await tester.pump();
    await tester.tap(find.byKey(appTitleBarLeadingKey));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(Drawer), const Offset(0, -300));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Garden'));
    await tester.pumpAndSettle();

    expect(find.text('Project body p1'), findsOneWidget);
    expect(find.text('Ctrl+K'), findsNothing, reason: 'drawer should close');
    expect(find.text('Garden'), findsOneWidget,
        reason: 'title bar shows the project name; the drawer is closed');

    await tester.tap(find.byKey(appTitleBarLeadingKey));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(Drawer), const Offset(0, -300));
    await tester.pumpAndSettle();
    final tile = tester.widget<ListTile>(find.ancestor(
        of: find.text('Garden').last, matching: find.byType(ListTile)));
    expect(tile.selected, isTrue);
  });

  testWidgets('AppShell shows Inbox content by default', (tester) async {
    await tester.pumpWidget(_buildShellOnly());
    await tester.pump();

    expect(find.text('Inbox body'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('AppShell drawer entries navigate to their routes',
      (tester) async {
    // One case per drawer destination. "Now" is the user-facing label for the
    // execution home (design review: Focus ↔ Now); its route stays /focus, so
    // tapping it lands on 'Focus body'. Done and Trash sit in the record group
    // at the bottom of the scrollable nav column, so their tiles need the
    // drawer scrolled before they are tappable. Statistics sits below the
    // fold on a short screen for the same reason.
    const cases = <({String label, String body, bool scroll})>[
      (label: 'Next', body: 'Next body', scroll: false),
      (label: 'Waiting For', body: 'Waiting For body', scroll: false),
      (label: 'Someday/Maybe', body: 'Someday body', scroll: false),
      (label: 'Now', body: 'Focus body', scroll: false),
      (label: 'Statistics', body: 'Statistics body', scroll: true),
      (label: 'Done', body: 'Done body', scroll: true),
      (label: 'Trash', body: 'Trash body', scroll: true),
    ];

    for (final c in cases) {
      await tester.pumpWidget(_buildShellOnly());
      await tester.pump();

      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await tester.pumpAndSettle();

      if (c.scroll) {
        await tester.drag(find.byType(Drawer), const Offset(0, -600));
        await tester.pumpAndSettle();
      }

      await tester.tap(find.text(c.label));
      await tester.pumpAndSettle();

      expect(find.text(c.body), findsOneWidget,
          reason: 'tapping ${c.label} should navigate to ${c.body}');
      await tester.pump(const Duration(milliseconds: 100));
    }
  });

  testWidgets('the Statistics tile sits under Habits in the drawer',
      (tester) async {
    await tester.pumpWidget(_buildShellOnly());
    await tester.pump();

    await tester.tap(find.byKey(appTitleBarLeadingKey));
    await tester.pumpAndSettle();

    // Statistics follows the places the user works in, and comes before the
    // records further down the column.
    expect(
        tester.getTopLeft(find.text('Statistics')).dy >
            tester.getTopLeft(find.text('Habits')).dy,
        isTrue);

    // Directly after: no other place sneaks in between the two.
    final titles = tester
        .widgetList<ListTile>(
            find.descendant(
                of: find.byType(Drawer), matching: find.byType(ListTile)))
        .map((tile) => (tile.title as Text).data)
        .toList();
    expect(titles.indexOf('Statistics'), titles.indexOf('Habits') + 1,
        reason: 'Statistics is the tile right after Habits');
  });

  testWidgets('AppShell drawer shows Settings tile', (tester) async {
    await tester.pumpWidget(_buildShellOnly());
    await tester.pump();

    await tester.tap(find.byKey(appTitleBarLeadingKey));
    await tester.pumpAndSettle();

    // Scroll to reveal the Settings tile at the bottom.
    await tester.drag(find.byType(Drawer), const Offset(0, -600));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('settings_tile')), findsOneWidget);
  });

  testWidgets(
      'AppShell drawer shows the record group (Done, Trash) at the bottom '
      'of the scrollable nav column, above Settings, without count badges',
      (tester) async {
    await tester.pumpWidget(_buildShellOnly());
    await tester.pump();

    await tester.tap(find.byKey(appTitleBarLeadingKey));
    await tester.pumpAndSettle();

    // Scroll the nav column so the record group at its end is visible.
    await tester.drag(find.byType(Drawer), const Offset(0, -600));
    await tester.pumpAndSettle();

    expect(find.text('Done'), findsOneWidget);
    expect(find.text('Trash'), findsOneWidget);
    // Record group sits above the fixed Settings tile.
    expect(
      tester.getTopLeft(find.text('Trash')).dy <
          tester.getTopLeft(find.byKey(const Key('settings_tile'))).dy,
      isTrue,
    );
    // Record size is not actionable signal — no count badges.
    expect(tester.widget<ListTile>(find.widgetWithText(ListTile, 'Done')).trailing,
        isNull);
    expect(
        tester.widget<ListTile>(find.widgetWithText(ListTile, 'Trash')).trailing,
        isNull);
  });

  testWidgets('the shared bar titles each shell route from the route→title map',
      (tester) async {
    for (final entry in shellRouteTitles.entries) {
      await tester.pumpWidget(_buildShellOnly(initialLocation: entry.key));
      await tester.pump();

      expect(
        find.descendant(
          of: find.byType(AppTitleBar),
          matching: find.text(entry.value),
        ),
        findsOneWidget,
        reason: '${entry.key} should carry the bar title "${entry.value}"',
      );
    }
  });

  testWidgets('the shell bar uses the drawer leading on shell routes',
      (tester) async {
    await tester.pumpWidget(_buildShellOnly());
    await tester.pump();

    final bar = tester.widget<AppTitleBar>(find.byType(AppTitleBar));
    expect(bar.leading, AppTitleBarLeading.drawer);
  });

  testWidgets('NudgeBanner renders inside the shell body below the bar',
      (tester) async {
    await tester.pumpWidget(_buildShellOnly());
    await tester.pump();

    expect(find.byType(NudgeBanner), findsOneWidget);
  });

  group('inbox unprocessed-count badge', () {
    testWidgets('shows the count on /inbox when there are captures',
        (tester) async {
      await tester.pumpWidget(_buildShellOnly(items: [
        Capture(
          id: 'a',
          title: 'Buy milk',
          notes: null,
          captureSource: 'manual',
          createdAt: DateTime(2024, 1, 1),
          clarifiedAt: null,
          updatedAt: null,
          userId: 'local',
        ),
        Capture(
          id: 'b',
          title: 'Call dentist',
          notes: null,
          captureSource: 'manual',
          createdAt: DateTime(2024, 1, 1),
          clarifiedAt: null,
          updatedAt: null,
          userId: 'local',
        ),
      ]));
      await tester.pump();

      expect(find.byKey(appTitleBarBadgeKey), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(appTitleBarBadgeKey),
          matching: find.text('2'),
        ),
        findsOneWidget,
      );
      final bar = tester.widget<AppTitleBar>(find.byType(AppTitleBar));
      expect(bar.badge?.semanticsLabel, '2 unprocessed captures');
    });

    testWidgets('is absent on /inbox when there are no captures',
        (tester) async {
      await tester.pumpWidget(_buildShellOnly());
      await tester.pump();

      expect(find.byKey(appTitleBarBadgeKey), findsNothing);
    });

    testWidgets('is absent on non-inbox routes even with captures',
        (tester) async {
      await tester.pumpWidget(_buildShellOnly(
        initialLocation: '/next',
        items: [
          Capture(
            id: 'a',
            title: 'Buy milk',
            notes: null,
            captureSource: 'manual',
            createdAt: DateTime(2024, 1, 1),
            clarifiedAt: null,
            updatedAt: null,
            userId: 'local',
          ),
        ],
      ));
      await tester.pump();

      expect(find.byKey(appTitleBarBadgeKey), findsNothing);
    });

    testWidgets(
        'retains the last count across a transient stream error instead of '
        'dropping the badge (AsyncValue.value, not .asData?.value)',
        (tester) async {
      final controller = StreamController<List<Capture>>.broadcast();
      addTearDown(controller.close);

      await tester.pumpWidget(
          _buildShellOnly(inboxStream: controller.stream));
      await tester.pumpAndSettle();

      // No emission yet: no previous data to retain, no badge.
      expect(find.byKey(appTitleBarBadgeKey), findsNothing);

      controller.add([
        Capture(
          id: 'a',
          title: 'Buy milk',
          notes: null,
          captureSource: 'manual',
          createdAt: DateTime(2024, 1, 1),
          clarifiedAt: null,
          updatedAt: null,
          userId: 'local',
        ),
      ]);
      await tester.pumpAndSettle();

      expect(find.byKey(appTitleBarBadgeKey), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(appTitleBarBadgeKey),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );

      // A transient error (e.g. a brief hiccup during re-subscription) must
      // not blank the badge: `.value` retains the last-rendered count across
      // AsyncError, unlike `.asData?.value` which drops to null/0.
      controller.addError('transient re-subscription error');
      await tester.pumpAndSettle();

      expect(find.byKey(appTitleBarBadgeKey), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(appTitleBarBadgeKey),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );
    });
  });

  group('pinned capture action (#458)', () {
    const captureKey = Key('capture_action');

    testWidgets('is pinned on every shell route except the Inbox',
        (tester) async {
      for (final path in shellRouteTitles.keys) {
        await tester.pumpWidget(_buildShellOnly(initialLocation: path));
        await tester.pump();

        if (path == '/inbox') {
          // The Inbox keeps its QuickAddBar; the pinned capture is suppressed
          // so the two do not present competing affordances (owner ruling).
          expect(find.byKey(captureKey), findsNothing,
              reason: '$path should suppress the pinned capture action');
        } else {
          // Direct find.byKey, not the overflow-aware findBarAction helper:
          // the pinned slot never overflows, so this proves capture sits in
          // the bar itself rather than having regressed into a page action
          // (which findBarAction would still find via the ⋮ menu).
          expect(find.byKey(captureKey), findsOneWidget,
              reason: '$path should pin the capture action');
        }
      }
    });
  });

  group('pinned filter slot', () {
    const captureKey = Key('capture_action');
    const sidebarKey = Key('filter_sidebar');
    const activeFilterEnergyKey = Key('active_filter_energy');

    testWidgets('is present on every route the sidebar filters narrow',
        (tester) async {
      for (final path in filteredShellRoutes) {
        await tester.pumpWidget(_buildShellOnly(initialLocation: path));
        await tester.pump();

        final filter = find.byKey(appTitleBarFilterKey);
        expect(filter, findsOneWidget, reason: '$path should carry the funnel');

        // Rightmost of the bar's buttons — the same slot on every route.
        final filterX = tester.getCenter(filter).dx;
        final barButtons = find.descendant(
            of: find.byType(AppTitleBar), matching: find.byType(IconButton));
        for (final button in barButtons.evaluate()) {
          expect(tester.getCenter(find.byWidget(button.widget)).dx,
              lessThanOrEqualTo(filterX),
              reason: 'nothing sits right of the filter slot on $path');
        }
      }
    });

    testWidgets('sits immediately right of the pinned capture action',
        (tester) async {
      for (final path in filteredShellRoutes) {
        await tester.pumpWidget(_buildShellOnly(initialLocation: path));
        await tester.pump();

        final capture = find.byKey(captureKey);
        expect(capture, findsOneWidget, reason: '$path should pin capture');
        expect(tester.getCenter(find.byKey(appTitleBarFilterKey)).dx,
            greaterThan(tester.getCenter(capture).dx),
            reason: 'the funnel sits right of capture on $path');
      }
    });

    testWidgets('is absent on the routes the filter does not narrow',
        (tester) async {
      for (final path in const [
        '/inbox',
        '/focus',
        '/habits',
        '/projects/p1',
      ]) {
        await tester.pumpWidget(_buildShellOnly(initialLocation: path));
        await tester.pump();

        expect(find.byKey(appTitleBarFilterKey), findsNothing,
            reason: '$path should not carry the funnel');
      }
    });

    testWidgets(
        'the strip names the active filter exactly once on every route the '
        'sidebar filters narrow', (tester) async {
      for (final path in filteredShellRoutes) {
        late WidgetRef capturedRef;
        await tester.pumpWidget(_buildShellOnly(
          initialLocation: path,
          captureRef: (ref) => capturedRef = ref,
        ));
        await tester.pump();

        // Set, rather than toggle: the provider scope survives each pump, so
        // the previous route's filter is still set when this one is pumped.
        final energy = capturedRef.read(energyFilterProvider.notifier);
        energy.clear();
        energy.toggle('low');
        await tester.pump();

        expect(find.byKey(activeFilterEnergyKey), findsOneWidget,
            reason: '$path should name the active energy filter once');
      }
    });

    testWidgets(
        'a Sublist page names the active filter exactly once, like the shell '
        'lists', (tester) async {
      late WidgetRef capturedRef;
      await tester.pumpWidget(_buildShellOnly(
        initialLocation: '/sublists/s1',
        captureRef: (ref) => capturedRef = ref,
      ));
      await tester.pump();

      final energy = capturedRef.read(energyFilterProvider.notifier);
      energy.clear();
      energy.toggle('low');
      await tester.pump();

      expect(find.byKey(appTitleBarFilterKey), findsOneWidget);
      expect(find.byKey(activeFilterEnergyKey), findsOneWidget);
    });

    testWidgets('the strip is absent on the routes the filter does not narrow',
        (tester) async {
      for (final path in const [
        '/inbox',
        '/focus',
        '/habits',
        '/projects/p1',
      ]) {
        late WidgetRef capturedRef;
        await tester.pumpWidget(_buildShellOnly(
          initialLocation: path,
          captureRef: (ref) => capturedRef = ref,
        ));
        await tester.pump();

        // Set, rather than toggle: the provider scope survives each pump, so
        // the previous route's filter is still set when this one is pumped.
        final energy = capturedRef.read(energyFilterProvider.notifier);
        energy.clear();
        energy.toggle('low');
        await tester.pump();

        expect(find.byKey(activeFilterEnergyKey), findsNothing,
            reason: '$path has no filtered list to name filters for');
      }
    });

    testWidgets('is outlined with no filter set and filled with one',
        (tester) async {
      late WidgetRef capturedRef;
      await tester.pumpWidget(_buildShellOnly(
        initialLocation: '/next',
        captureRef: (ref) => capturedRef = ref,
      ));
      await tester.pump();

      expect(find.byIcon(Icons.filter_alt_outlined), findsOneWidget);
      expect(find.byIcon(Icons.filter_alt), findsNothing);
      expect(find.byTooltip('Filter'), findsOneWidget);

      capturedRef.read(tagFilterProvider.notifier).toggle('ctx1');
      await tester.pump();

      expect(find.byIcon(Icons.filter_alt), findsOneWidget);
      expect(find.byIcon(Icons.filter_alt_outlined), findsNothing);
      expect(find.byTooltip('Filter (active)'), findsOneWidget);
    });

    testWidgets('is filled when only an energy level is selected',
        (tester) async {
      late WidgetRef capturedRef;
      await tester.pumpWidget(_buildShellOnly(
        initialLocation: '/next',
        captureRef: (ref) => capturedRef = ref,
      ));
      await tester.pump();

      expect(find.byIcon(Icons.filter_alt_outlined), findsOneWidget);

      capturedRef.read(energyFilterProvider.notifier).toggle('low');
      await tester.pump();

      expect(find.byIcon(Icons.filter_alt), findsOneWidget);
      expect(find.byIcon(Icons.filter_alt_outlined), findsNothing);
      expect(find.byTooltip('Filter (active)'), findsOneWidget);
    });

    testWidgets('is filled when only a time-estimate ceiling is set',
        (tester) async {
      late WidgetRef capturedRef;
      await tester.pumpWidget(_buildShellOnly(
        initialLocation: '/next',
        captureRef: (ref) => capturedRef = ref,
      ));
      await tester.pump();

      expect(find.byIcon(Icons.filter_alt_outlined), findsOneWidget);

      capturedRef
          .read(timeEstimateCeilingMinutesProvider.notifier)
          .toggle(15);
      await tester.pump();

      expect(find.byIcon(Icons.filter_alt), findsOneWidget);
      expect(find.byIcon(Icons.filter_alt_outlined), findsNothing);
    });

    testWidgets('tapping it opens the filter sidebar', (tester) async {
      await tester.pumpWidget(_buildShellOnly(initialLocation: '/next'));
      await tester.pump();

      await tester.tap(find.byKey(appTitleBarFilterKey));
      await tester.pumpAndSettle();

      expect(find.byKey(sidebarKey), findsOneWidget);
      expect(find.text('Labels'), findsOneWidget);
    });

    testWidgets('the sidebar exists only where the filter narrows',
        (tester) async {
      await tester.pumpWidget(_buildShellOnly(initialLocation: '/habits'));
      await tester.pump();

      expect(find.byKey(sidebarKey), findsNothing);
      // Nor does a swipe in from the right edge open one.
      await tester.dragFrom(const Offset(795, 300), const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(find.byKey(sidebarKey), findsNothing);
    });
  });

  group('Now-route nudge: no Banner, and the sun action', () {
    const sunKey = Key('focus_plan_the_day');

    testWidgets('no Banner on /focus, a Banner on /next, same head',
        (tester) async {
      const head = RitualHead(RitualId.dailyPlanning);
      await tester.pumpWidget(
          _buildShellOnly(initialLocation: '/focus', head: head));
      await tester.pumpAndSettle();
      expect(find.byType(NudgeBanner), findsNothing);

      await tester.pumpWidget(
          _buildShellOnly(initialLocation: '/next', head: head));
      await tester.pump();
      expect(find.byKey(const Key('planning_banner_visible')), findsOneWidget);
    });

    testWidgets(
        'while the Weekly Review holds the empty state the sun action opens '
        'Daily Planning', (tester) async {
      await tester.pumpWidget(_buildShellOnly(
        initialLocation: '/focus',
        head: const RitualHead(RitualId.weeklyReview),
      ));
      await tester.pumpAndSettle();
      expect(await findBarAction(tester, sunKey), findsOneWidget);
      await tester.tap(await findBarAction(tester, sunKey));
      await tester.pumpAndSettle();
      expect(find.text('Planning body'), findsOneWidget);
    });

    testWidgets('a live Focus also offers the sun action', (tester) async {
      await tester.pumpWidget(_buildShellOnly(
        initialLocation: '/focus',
        head: const LiveFocusHead('f1'),
      ));
      await tester.pumpAndSettle();
      expect(await findBarAction(tester, sunKey), findsOneWidget);
    });

    testWidgets('Inbox too full also offers the sun action', (tester) async {
      await tester.pumpWidget(_buildShellOnly(
        initialLocation: '/focus',
        head: const InboxTooFullHead(),
      ));
      await tester.pumpAndSettle();
      expect(await findBarAction(tester, sunKey), findsOneWidget);
    });

    testWidgets('no sun action with a Daily Planning head, no head, or off Now',
        (tester) async {
      for (final (head, location) in <(NudgeSurfaceHead?, String)>[
        (const RitualHead(RitualId.dailyPlanning), '/focus'),
        (null, '/focus'),
        (const RitualHead(RitualId.weeklyReview), '/next'),
      ]) {
        await tester.pumpWidget(
            _buildShellOnly(initialLocation: location, head: head));
        // A Banner pulses forever; one frame is enough.
        await tester.pump();
        await tester.pump();
        expect(find.byKey(sunKey), findsNothing, reason: '$head at $location');
      }
    });

    testWidgets('an open session with tasks keeps Re-plan, not the sun action',
        (tester) async {
      await tester.pumpWidget(_buildShellOnly(
        initialLocation: '/focus',
        activeSession: _openSession(),
        sessionTasks: [_todo('t1', 'Planned task')],
        head: const RitualHead(RitualId.weeklyReview),
      ));
      await tester.pumpAndSettle();
      expect(await findBarAction(tester, _replanKey), findsOneWidget);
      expect(find.byKey(sunKey), findsNothing);
    });
  });

  group('Now-route Re-plan page action (#499)', () {
    testWidgets(
        'shows Re-plan in the shared bar on /focus with an open session '
        'carrying tasks', (tester) async {
      await tester.pumpWidget(_buildShellOnly(
        initialLocation: '/focus',
        activeSession: _openSession(),
        sessionTasks: [_todo('t1', 'Planned task')],
      ));
      await tester.pumpAndSettle();

      expect(await findBarAction(tester, _replanKey), findsOneWidget);
    });

    testWidgets('is absent in each negative gate state on /focus',
        (tester) async {
      // The gate is "open session". Both negatives withhold the action: no
      // session with tasks present, and no session at all.
      const cases = <({FocusSession? session, bool withTask, String desc})>[
        (session: null, withTask: true, desc: 'no session, tasks present'),
        (session: null, withTask: false, desc: 'no session, no tasks'),
      ];

      for (final c in cases) {
        await tester.pumpWidget(_buildShellOnly(
          initialLocation: '/focus',
          activeSession: c.session,
          sessionTasks: c.withTask ? [_todo('t1', 'Task')] : const [],
        ));
        await tester.pumpAndSettle();
        expect(find.byKey(_replanKey), findsNothing, reason: c.desc);
      }
    });

    testWidgets('is present for an open session with an empty Plan', (tester) async {
      await tester.pumpWidget(_buildShellOnly(
        initialLocation: '/focus',
        activeSession: _openSession(),
        sessionTasks: const [],
      ));
      await tester.pumpAndSettle();

      expect(await findBarAction(tester, _replanKey), findsOneWidget);
    });

    testWidgets('is absent on non-Now routes even with an open session+tasks',
        (tester) async {
      await tester.pumpWidget(_buildShellOnly(
        initialLocation: '/next',
        activeSession: _openSession(),
        sessionTasks: [_todo('t1', 'Planned task')],
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(_replanKey), findsNothing);
    });

    testWidgets('tapping Re-plan navigates to /focus-session-planning',
        (tester) async {
      await tester.pumpWidget(_buildShellOnly(
        initialLocation: '/focus',
        activeSession: _openSession(),
        sessionTasks: [_todo('t1', 'Planned task')],
      ));
      await tester.pumpAndSettle();

      await tapBarAction(tester, _replanKey);

      expect(find.text('Planning body'), findsOneWidget);
    });

    testWidgets(
        'at phone width Re-plan and the pinned capture both render in the bar '
        'with no ⋮ overflow (2 ≤ the phone budget of 3)', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_buildShellOnly(
        initialLocation: '/focus',
        activeSession: _openSession(),
        sessionTasks: [_todo('t1', 'Planned task')],
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(_replanKey), findsOneWidget);
      expect(find.byKey(appTitleBarOverflowKey), findsNothing);
    });
  });

  group('Inbox-route Clarify page action (#1232)', () {
    const clarifyKey = Key('inbox_clarify_action');

    testWidgets(
        'sits in the bar at phone, tablet and desktop widths, with no ⋮ '
        'overflow', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final width in [375.0, 800.0, 1280.0]) {
        tester.view.physicalSize = Size(width, 800);

        await tester.pumpWidget(_buildShellOnly(items: [_capture()]));
        await tester.pumpAndSettle();

        // The key is found inside the bar rather than through the finder
        // helper: this test is about where the action sits, and the helper
        // would open the ⋮ menu to find it.
        expect(
          find.descendant(
            of: find.byType(AppTitleBar),
            matching: find.byKey(clarifyKey),
          ),
          findsOneWidget,
          reason: 'at $width px',
        );
        expect(find.byTooltip('Clarify'), findsOneWidget, reason: 'at $width px');
        expect(find.byKey(appTitleBarOverflowKey), findsNothing,
            reason: 'the Inbox pins no capture and no filter, so one action '
                'never overflows — at $width px');
      }
    });

    testWidgets('shows the sweep glyph, not the settings sliders',
        (tester) async {
      await tester.pumpWidget(_buildShellOnly(items: [_capture()]));
      await tester.pumpAndSettle();

      // The sweep glyph is the Inbox being cleared, one Capture at a time.
      // The sliders glyph read as settings, which is not what this action does.
      expect(
        find.descendant(
          of: find.byKey(clarifyKey),
          matching: find.byIcon(Symbols.sweep),
        ),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.tune), findsNothing);
    });

    testWidgets('is absent when the Inbox is empty', (tester) async {
      await tester.pumpWidget(_buildShellOnly());
      await tester.pumpAndSettle();

      expect(find.byKey(clarifyKey), findsNothing);
      // An action pushed into the ⋮ menu is not built until the menu opens, so
      // "finds nothing" alone would also pass for an action that exists. With no
      // ⋮ button there is no menu to hide it in.
      expect(find.byKey(appTitleBarOverflowKey), findsNothing);
    });

    testWidgets('is absent on other shell routes even with a Capture',
        (tester) async {
      for (final location in ['/next', '/focus']) {
        await tester.pumpWidget(
            _buildShellOnly(initialLocation: location, items: [_capture()]));
        await tester.pumpAndSettle();

        expect(find.byKey(clarifyKey), findsNothing, reason: 'on $location');
        // /next supplies no page action, so it has no ⋮ menu to hide one in.
        // /focus does supply actions, and may overflow legitimately, so it is
        // left out.
        if (location == '/next') {
          expect(find.byKey(appTitleBarOverflowKey), findsNothing,
              reason: 'on $location');
        }
      }
    });
  });
}
