import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/models/focus_session_planning_settings.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/providers/auth_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/focus_session_planning_settings_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/providers/inbox_provider.dart';
import 'package:jeeves/providers/nudge_provider.dart';
import 'package:jeeves/providers/projects_provider.dart';
import 'package:jeeves/providers/sync_health_detail_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/screens/someday_maybe/sublist_screen.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart'
    show appTitleBarFilterKey;
import 'package:jeeves/widgets/nudge_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../helpers/app_title_bar_test_helpers.dart';
import '../test_helpers.dart';

// ---------------------------------------------------------------------------
// The drawer's Sublist rows: the Sublists the user made, in their order,
// under Someday/Maybe, each with the number of Outcomes in it (issue #1305).
// ---------------------------------------------------------------------------

class _MockAuthNotifier extends AuthNotifier {
  @override
  Future<String?> build() async => null; // no FlutterSecureStorage call
}

class _MockFocusSessionPlanningNotifier
    extends FocusSessionPlanningNotifier {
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

Tag _sublist(String id, String name) =>
    Tag(id: id, name: name, type: 'sublist', userId: 'u');

Todo _todo(String id, String title) => Todo(
      id: id,
      title: title,
      createdAt: DateTime.now(),
      doneAt: null,
      intent: 'maybe',
      userId: 'u',
    );

/// Builds the shell with the Sublists [sublists] and a stubbed Sublist list
/// per Sublist id ([outcomesBySublist]).
Widget _buildShell({
  List<Tag> sublists = const [],
  Map<String, List<Todo>> outcomesBySublist = const {},
  String initialLocation = '/someday-maybe',
}) {
  return ProviderScope(
    overrides: [
      outboxRefusalsProvider.overrideWith((_) => Stream.value(const [])),
      authTokenProvider.overrideWith(() => _MockAuthNotifier()),
      inboxItemsProvider.overrideWith((_) => Stream.value([])),
      nextProvider.overrideWith((_) => Stream.value([])),
      waitingForProvider.overrideWith((_) => Stream.value([])),
      somedayMaybeProvider.overrideWith((_) => Stream.value([])),
      folderTagsProvider.overrideWith((_) => Stream.value([])),
      // The Projects the drawer's one entry counts (#1333) — none here.
      projectsProvider.overrideWith((_) => Stream.value([])),
      contextTagsProvider.overrideWith((_) => Stream.value([])),
      contextTagsWithCountProvider.overrideWith((_) => Stream.value([])),
      focusSessionPlanningSelectedTasksProvider
          .overrideWith((_) => Stream.value([])),
      focusSessionPlanningProvider
          .overrideWith(() => _MockFocusSessionPlanningNotifier()),
      focusSessionPlanningSettingsProvider.overrideWith(
          () => _MockFocusSessionPlanningSettingsNotifier(
              const FocusSessionPlanningSettings(bannerEnabled: false))),
      activeSessionProvider.overrideWith((_) => Stream.value(null)),
      activeSessionTasksProvider.overrideWith((_) => Stream.value([])),
      nudgeQueueProvider.overrideWith((ref) => const <RitualId>[]),
      // The Nudge head would otherwise reach for a real store.
      nudgeSurfaceHeadProvider.overrideWith((ref) => null),
      // The Sublists the user made, in their order.
      orderedSublistsProvider.overrideWithValue(sublists),
      // The same Sublists, as the Sublist page reads them: a Sublist that is
      // not among them has gone, and the page leaves for the default list.
      tagsByTypeProvider.overrideWith((ref, type) => Stream.value(sublists)),
      // Each Sublist's own list — the same list its page shows.
      sublistOutcomesProvider.overrideWith((ref, sublistTagId) =>
          Stream.value(outcomesBySublist[sublistTagId] ?? const [])),
    ],
    child: MaterialApp(
      home: Builder(
        builder: (ctx) {
          final router = GoRouter(
            initialLocation: initialLocation,
            routes: [
              ShellRoute(
                builder: (context, state, child) => AppShell(child: child),
                routes: [
                  GoRoute(
                    path: '/someday-maybe',
                    builder: (_, _) => const Scaffold(body: Text('Someday body')),
                  ),
                  GoRoute(
                    path: '/sublists/:id',
                    builder: (_, state) => SublistScreen(
                        sublistTagId: state.pathParameters['id']!),
                  ),
                ],
              ),
            ],
          );
          return MaterialApp.router(routerConfig: router);
        },
      ),
    ),
  );
}

/// Opens the drawer and scrolls it far enough to show the Sublist rows,
/// which sit below Someday/Maybe.
Future<void> _openDrawerOnSublists(WidgetTester tester) async {
  await tester.tap(find.byKey(appTitleBarLeadingKey));
  await tester.pumpAndSettle();
  await tester.drag(find.byType(Drawer), const Offset(0, -300));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('the drawer lists the Sublists', () {
    testWidgets('under Someday/Maybe, in the order the user put them in',
        (tester) async {
      await tester.pumpWidget(_buildShell(sublists: [
        _sublist('s2', 'Trips'),
        _sublist('s1', 'Books'),
      ]));
      await tester.pump();

      await _openDrawerOnSublists(tester);

      final drawer = find.byType(Drawer);
      expect(find.descendant(of: drawer, matching: find.text('Books')),
          findsOneWidget);
      expect(find.descendant(of: drawer, matching: find.text('Trips')),
          findsOneWidget);
      // The order the user set, not the name order.
      expect(
          tester
              .getTopLeft(find.descendant(
                  of: drawer, matching: find.text('Trips')))
              .dy,
          lessThan(
              tester
                  .getTopLeft(find.descendant(
                      of: drawer, matching: find.text('Books')))
                  .dy));
      // Under Someday/Maybe, not somewhere else in the nav.
      final somedayTile = find.descendant(
          of: drawer, matching: find.text('Someday/Maybe'));
      expect(tester.getTopLeft(somedayTile).dy,
          lessThan(tester.getTopLeft(find.text('Trips')).dy));
      // Indented under it, not level with it.
      expect(tester.getTopLeft(find.text('Trips')).dx,
          greaterThan(tester.getTopLeft(somedayTile).dx));
    });

    testWidgets('each with the number of Outcomes in it', (tester) async {
      await tester.pumpWidget(_buildShell(
        sublists: [_sublist('s1', 'Books')],
        outcomesBySublist: {
          's1': [_todo('t1', 'Read a book'), _todo('t2', 'Buy a book')],
        },
      ));
      await tester.pump();

      await _openDrawerOnSublists(tester);

      final badge = find.descendant(
        of: find.ancestor(
            of: find.text('Books'), matching: find.byType(ListTile)),
        matching: find.text('2'),
      );
      expect(badge, findsOneWidget);
    });

    testWidgets('a deleted Sublist leaves no row', (tester) async {
      await tester.pumpWidget(_buildShell());
      await tester.pump();

      await _openDrawerOnSublists(tester);

      expect(find.text('Books'), findsNothing);
      expect(find.text('Trips'), findsNothing);
    });

    testWidgets('tapping a Sublist opens its own list, and the bar names it',
        (tester) async {
      await tester.pumpWidget(_buildShell(
        sublists: [_sublist('s1', 'Books')],
        outcomesBySublist: {
          's1': [_todo('t1', 'Read a book')],
        },
      ));
      await tester.pump();

      await _openDrawerOnSublists(tester);

      await tester.tap(find.text('Books'));
      await tester.pumpAndSettle();

      expect(find.text('Read a book'), findsOneWidget);
      expect(find.text('Books'), findsOneWidget,
          reason: 'the bar titles the page with the Sublist\'s name');
      expect(find.byType(Drawer), findsNothing,
          reason: 'the drawer closes behind the Sublist');
    });
  });

  group('the Sublist page', () {
    testWidgets('carries the funnel, like the lists the filters narrow',
        (tester) async {
      await tester.pumpWidget(_buildShell(
        sublists: [_sublist('s1', 'Books')],
        initialLocation: '/sublists/s1',
      ));
      await tester.pump();

      expect(find.byKey(appTitleBarFilterKey), findsOneWidget);
    });

    testWidgets('shows the Outcomes of that Sublist and no other',
        (tester) async {
      await tester.pumpWidget(_buildShell(
        sublists: [_sublist('s1', 'Books')],
        outcomesBySublist: {
          's1': [_todo('t1', 'Read a book')],
          's2': [_todo('t2', 'Book a trip')],
        },
      ));
      await tester.pump();

      await _openDrawerOnSublists(tester);
      await tester.tap(find.text('Books'));
      await tester.pumpAndSettle();

      expect(find.text('Read a book'), findsOneWidget);
      expect(find.text('Book a trip'), findsNothing,
          reason: 'another Sublist\'s Outcome is not on this list');
    });
  });
}
