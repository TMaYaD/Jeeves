/// Journey: the Label filter sidebar, across navigation (#1214).
///
/// The real list screens inside the real app shell, over a real in-memory
/// database. Live Drift streams run, so the test pumps bounded frames instead
/// of `pumpAndSettle` — a list that is still loading shows a spinner, and a
/// spinner never lets `pumpAndSettle` settle (TESTING.md).
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/providers/current_location_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/outcome_filter_provider.dart';
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/providers/nudge_provider.dart';
import 'package:jeeves/providers/search_provider.dart';
import 'package:jeeves/providers/tag_filter_provider.dart';
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/screens/done/done_screen.dart';
import 'package:jeeves/screens/inbox/inbox_screen.dart';
import 'package:jeeves/screens/next/next_screen.dart';
import 'package:jeeves/screens/search/search_screen.dart';
import 'package:jeeves/screens/someday_maybe/someday_maybe_screen.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';

import '../helpers/fake_location_source.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// The user is somewhere else: far outside every Place in this test.
const _elsewhere = (latitudeDegrees: 52.0, longitudeDegrees: 4.0);

/// The funnel's filled and outlined glyphs, as the bar renders them.
final _filterFilled = find.byIcon(Icons.filter_alt);
final _filterOutlined = find.byIcon(Icons.filter_alt_outlined);

/// Bounded frames: long enough for a drawer animation to finish, and for a
/// live Drift stream's first emission to land.
///
/// The emission arrives on the real event loop, so the queue is drained inside
/// `runAsync`; the frames are bounded, so a pending animation cannot spin the
/// wait for ever.
Future<void> _settle(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Waits for [finder] to match, on the real event loop — the same reason
/// [_settle] does.
///
/// Bounded, so a row that never arrives fails the test rather than hanging it.
Future<void> _untilFound(
  WidgetTester tester,
  Finder finder, {
  int rounds = 20,
}) async {
  for (var i = 0; i < rounds && finder.evaluate().isEmpty; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// The Search screen's recent-searches list, empty. The real notifier reads
/// the synced preferences, which this test does not stand up.
class _EmptyRecentSearchesNotifier extends RecentSearchesNotifier {
  @override
  List<String> build() => const [];
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  ProviderContainer? container;
  late GoRouter router;
  late FakeLocationSource location;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    location = FakeLocationSource()..freshPoint = _elsewhere;

    // Two context Labels, and one Outcome per List carrying one of them.
    for (final (id, name) in const [('home', 'Home'), ('errands', 'Errands')]) {
      await db.tagDao.upsertTag(TagsCompanion(
        id: Value(id),
        name: Value(name),
        type: const Value('context'),
        userId: const Value(_userId),
      ));
    }

    final now = DateTime.now();
    Future<void> outcome(
      String id,
      String title,
      String intent, {
      String? label,
      String? energyLevel,
      int? timeEstimate,
    }) async {
      await db.into(db.todos).insert(TodosCompanion(
            id: Value(id),
            title: Value(title),
            intent: Value(intent),
            energyLevel: Value(energyLevel),
            timeEstimate: Value(timeEstimate),
            userId: const Value(_userId),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
      if (label != null) {
        await db.tagDao.assignTag(id, label, _userId);
      }
    }

    await outcome('s1', 'Paint the fence', 'maybe', label: 'home');
    await outcome('s2', 'Learn the banjo', 'maybe');
    await outcome('n1', 'Fix the tap', 'next', label: 'home', energyLevel: 'low', timeEstimate: 10);
    await outcome('n2', 'Buy stamps', 'next',
        label: 'errands', energyLevel: 'medium', timeEstimate: 10);
    // An active Outcome carrying no Label, so the Search journey can tell a
    // Label-narrowed search from an unfiltered one.
    await outcome('n3', 'Fix the bike', 'next');
    // Two more Next Outcomes, one High and one Low, so the energy journey can
    // tell the levels apart and can tell an Outcome with no energy from one
    // with a level the user did not pick.
    await outcome('n4', 'Replace the roof', 'next',
        label: 'home', energyLevel: 'high', timeEstimate: 120);
    await outcome('n5', 'Sweep the hall', 'next',
        energyLevel: 'low', timeEstimate: 30);

    // Two completed Outcomes for the Done journey: one carrying Home, one
    // carrying no Label.
    await outcome('d1', 'Fix the gate', 'next', label: 'home');
    await outcome('d2', 'Fix the car', 'next');
    await db.todoDao.markDone('d1');
    await db.todoDao.markDone('d2');

    // Two Inbox Captures for the Search journey: one carrying a tag hint for
    // Home, one carrying none. A hint is only a suggestion, so a Capture must
    // not survive a Label filter that it cannot carry.
    Future<void> capture(String id, String title, {String? hint}) async {
      await db.captureDao.insertCapture(CapturesCompanion(
            id: Value(id),
            title: Value(title),
            userId: const Value(_userId),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
      if (hint != null) {
        await db.captureDao.assignTagHint(id, hint, _userId);
      }
    }

    await capture('c1', 'Fix the printer', hint: 'home');
    await capture('c2', 'Fix the radio');
  });

  tearDown(() async {
    router.dispose();
    await location.dispose();
    await db.close();
  });

  Future<void> openApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        locationSourceProvider.overrideWithValue(location),
        // The phone knows where the user is, so Next carries no "where are
        // you" line and no Place gate hides anything.
        currentLocationProvider.overrideWith(
          () => FixedLocationNotifier(const LocationKnown(_elsewhere)),
        ),
        // The Nudge queue would otherwise reach into the Trigger chain and
        // build a second store; an empty queue keeps the shell quiet.
        nudgeQueueProvider.overrideWith((ref) => const <RitualId>[]),
        // The recent-searches list would read the synced preferences; an
        // empty list keeps the Search screen's empty state deterministic.
        recentSearchesProvider.overrideWith(
          () => _EmptyRecentSearchesNotifier(),
        ),
      ],
    );
    router = GoRouter(
      initialLocation: '/someday-maybe',
      routes: [
        ShellRoute(
          builder: (_, _, child) => AppShell(child: child),
          routes: [
            GoRoute(
              path: '/someday-maybe',
              builder: (_, _) => const SomedayMaybeScreen(),
            ),
            GoRoute(
              path: '/next',
              builder: (_, _) => const NextScreen(),
            ),
            GoRoute(
              path: '/done',
              builder: (_, _) => const DoneScreen(),
            ),
            GoRoute(
              path: '/inbox',
              builder: (_, _) => const InboxScreen(),
            ),
          ],
        ),
        // /search sits outside the shell, as in router.dart: it has its own
        // Scaffold and its own title bar.
        GoRoute(
          path: '/search',
          builder: (_, _) => const SearchScreen(),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container!,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _untilFound(tester, find.text('Paint the fence'));
    await _settle(tester);
  }

  /// Opens the filter sidebar from the title bar's pinned filter slot.
  Future<void> openSidebar(WidgetTester tester) async {
    await tester.tap(find.byKey(appTitleBarFilterKey));
    await _settle(tester);
  }

  /// Closes the filter sidebar by tapping the scrim on its left.
  Future<void> closeSidebar(WidgetTester tester) async {
    await tester.tapAt(const Offset(20, 300));
    await _settle(tester);
  }

  /// Unmounts the widget tree and disposes the container, in that order: the
  /// container holds the drift watchers, and the tear-down's database close
  /// waits for queries nobody will read (TESTING.md, Frontend traps).
  ///
  /// It runs in the test body's `finally` rather than in a tear-down, because
  /// Flutter checks for pending timers when the body ends — and because a
  /// failed assertion must not skip it: the tear-down closes the database
  /// while the container still owns its drift subscriptions.
  Future<void> releaseApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      container?.dispose();
      await pumpEventQueue();
    });
  }

  testWidgets(
      'open the funnel, select a Label, the list narrows, it survives '
      'navigation, and Clear all clears it', (tester) async {
    try {
      await openApp(tester);

      // Both Someday/Maybe Outcomes are on the list, and nothing is filtered.
      expect(find.text('Paint the fence'), findsOneWidget);
      expect(find.text('Learn the banjo'), findsOneWidget);
      expect(_filterOutlined, findsOneWidget);
      expect(_filterFilled, findsNothing);

      // Open the sidebar and select the Home Label.
      await openSidebar(tester);
      expect(find.byKey(const Key('filter_sidebar')), findsOneWidget);
      await tester.tap(find.byKey(const Key('tag_chip_home')));
      await _settle(tester);
      expect(container!.read(tagFilterProvider), contains('home'));
      await closeSidebar(tester);
      await _settle(tester);

      // The list narrowed to the Outcomes carrying Home.
      expect(find.text('Paint the fence'), findsOneWidget);
      expect(find.text('Learn the banjo'), findsNothing);
      // The funnel says so.
      expect(_filterFilled, findsOneWidget);
      expect(_filterOutlined, findsNothing);

      // Navigate to Next: the selection is sticky across navigation.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Next'));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);

      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Buy stamps'), findsNothing);
      expect(_filterFilled, findsOneWidget,
          reason: 'the funnel still says a filter is active');

      // Clear all from the list's own filter bar.
      await tester.tap(find.byKey(const Key('active_filter_clear_all')));
      await _settle(tester);
      await _untilFound(tester, find.text('Buy stamps'));
      await _settle(tester);

      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Buy stamps'), findsOneWidget);
      expect(_filterOutlined, findsOneWidget);
      expect(_filterFilled, findsNothing);
      expect(container!.read(tagFilterProvider), isEmpty);

      // Select it again, and clear it from the sidebar this time.
      await openSidebar(tester);
      await tester.tap(find.byKey(const Key('tag_chip_home')));
      await _settle(tester);
      expect(container!.read(tagFilterProvider), contains('home'));
      expect(find.byKey(const Key('filter_sidebar_clear_all')), findsOneWidget);

      await tester.tap(find.byKey(const Key('filter_sidebar_clear_all')));
      await _settle(tester);
      expect(container!.read(tagFilterProvider), isEmpty);
      await closeSidebar(tester);
      await _settle(tester);

      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Buy stamps'), findsOneWidget);
      expect(_filterOutlined, findsOneWidget);
      expect(_filterFilled, findsNothing);
    } finally {
      // Unmount, then dispose the container inside the body: the container
      // holds the drift watchers, and the tear-down's database close waits for
      // queries nobody will read (TESTING.md, Frontend traps).
      await releaseApp(tester);
    }
  });

  testWidgets(
      'the Label filter narrows Done: only the completed Outcomes carrying '
      'the Label are listed, and the funnel is filled', (tester) async {
    try {
      await openApp(tester);

      // Drawer → Next.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Next'));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);

      // Select the Home Label from the funnel.
      await openSidebar(tester);
      expect(find.byKey(const Key('filter_sidebar')), findsOneWidget);
      await tester.tap(find.byKey(const Key('tag_chip_home')));
      await _settle(tester);
      expect(container!.read(tagFilterProvider), contains('home'));
      await closeSidebar(tester);
      await _settle(tester);

      expect(_filterFilled, findsOneWidget,
          reason: 'the funnel says a filter is active on Next');

      // Drawer → Done. The Done tile is at the bottom of the drawer's list.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.ensureVisible(find.text('Done'));
      await _settle(tester);
      await tester.tap(find.text('Done'));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the gate'));
      await _settle(tester);

      expect(find.text('Fix the gate'), findsOneWidget);
      expect(find.text('Fix the car'), findsNothing,
          reason: 'a completed Outcome without the Label is hidden on Done');
      expect(_filterFilled, findsOneWidget,
          reason: 'the funnel says a filter is active on Done');
    } finally {
      // Unmount, then dispose the container inside the body: the container
      // holds the drift watchers, and the tear-down's database close waits for
      // queries nobody will read (TESTING.md, Frontend traps).
      await releaseApp(tester);
    }
  });

  testWidgets(
      'Search narrows by the selected Labels on top of the term, and the '
      'selection applies without retyping', (tester) async {
    try {
      await openApp(tester);

      // Drawer → Next.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Next'));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);

      // Select the Home Label from the funnel.
      await openSidebar(tester);
      expect(find.byKey(const Key('filter_sidebar')), findsOneWidget);
      await tester.tap(find.byKey(const Key('tag_chip_home')));
      await _settle(tester);
      expect(container!.read(tagFilterProvider), contains('home'));
      await closeSidebar(tester);
      await _settle(tester);

      // Drawer → Done, then Drawer → Search. /search sits outside the shell,
      // so the Search screen has its own title bar and its own funnel.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.ensureVisible(find.text('Done'));
      await _settle(tester);
      await tester.tap(find.text('Done'));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the gate'));
      await _settle(tester);

      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Search'));
      await _settle(tester);
      await _untilFound(tester, find.text('Search tasks…'));
      await _settle(tester);

      // Nothing typed yet: a Label narrows a search, it does not start one,
      // so the recent searches still stand in for the results.
      expect(find.text('Start typing to search'), findsOneWidget);
      expect(find.text('Fix the tap'), findsNothing);
      expect(_filterFilled, findsOneWidget,
          reason: 'the funnel says the Label selection is still active');

      // Type a term. Only the Outcome carrying Home is listed: the Outcome
      // without a Label is hidden, and so are both Captures — a tag hint is
      // not a Label.
      await tester.enterText(find.byType(TextField), 'Fix');
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);

      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Fix the bike'), findsNothing,
          reason: 'an Outcome without the Label is hidden');
      expect(find.text('Fix the printer'), findsNothing,
          reason: 'a Capture has no Labels, only hints');
      expect(find.text('Fix the radio'), findsNothing,
          reason: 'a Capture has no Labels, only hints');

      // Clear the Label: the same term now finds everything, Captures
      // included.
      await tester.tap(find.byKey(const Key('active_filter_clear_all')));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the bike'));
      await _settle(tester);

      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Fix the bike'), findsOneWidget);
      expect(find.text('Fix the printer'), findsOneWidget);
      expect(find.text('Fix the radio'), findsOneWidget);
      expect(_filterOutlined, findsOneWidget);
      expect(_filterFilled, findsNothing);

      // Select Home again from the funnel on Search itself: the results
      // narrow again, without the term being retyped.
      await openSidebar(tester);
      expect(find.byKey(const Key('filter_sidebar')), findsOneWidget);
      await tester.tap(find.byKey(const Key('tag_chip_home')));
      await _settle(tester);
      await closeSidebar(tester);
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);

      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Fix the bike'), findsNothing);
      expect(find.text('Fix the printer'), findsNothing);
      expect(find.text('Fix the radio'), findsNothing);
      expect(_filterFilled, findsOneWidget);

      // The "N matches in completed tasks" hint counts under the same Labels,
      // so it never promises rows that Include Done then hides.
      await tester.enterText(find.byType(TextField), 'car');
      await _settle(tester);
      await _untilFound(tester, find.textContaining('No tasks match'));
      await _settle(tester);

      expect(find.textContaining('No tasks match'), findsOneWidget);
      expect(find.textContaining('completed tasks'), findsNothing,
          reason: 'the completed Outcome carries no Label');

      await tester.enterText(find.byType(TextField), 'gate');
      await _settle(tester);
      await _untilFound(tester, find.textContaining('match in completed tasks'));
      await _settle(tester);

      expect(find.textContaining('1 match in completed tasks'), findsOneWidget);

      // Back to Done through the title bar's back button: /search sits
      // outside the shell, so its bar leads with a back arrow.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the gate'));
      await _settle(tester);

      expect(find.text('Fix the gate'), findsOneWidget);
      expect(_filterFilled, findsOneWidget,
          reason: 'the Label selection survived the visit to Search');

      // Drawer → Inbox.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Inbox'));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the printer'));
      await _settle(tester);

      // The Inbox is never filtered: both Captures show, even the one whose
      // tag hint names the selected Label — a hint is a suggestion, not a
      // Label, and the Inbox is never narrowed.
      expect(find.text('Fix the printer'), findsOneWidget);
      expect(find.text('Fix the radio'), findsOneWidget);
      expect(find.byKey(appTitleBarFilterKey), findsNothing,
          reason: 'the Inbox carries no funnel');
      expect(find.byKey(const Key('active_filter_clear_all')), findsNothing,
          reason: 'the Inbox carries no filter strip');

      // The title bar still badges the Inbox with its unprocessed count.
      expect(find.byKey(appTitleBarBadgeKey), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.descendant(
                of: find.byKey(appTitleBarBadgeKey), matching: find.byType(Text)))
            .data,
        '2',
      );

      // Drawer → Next: the filter survived the visit to the Inbox and still
      // narrows Next.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Next'));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);

      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Fix the bike'), findsNothing,
          reason: 'the Outcome without the Label is hidden');
      expect(_filterFilled, findsOneWidget,
          reason: 'the Label selection survived the visit to the Inbox');
    } finally {
      // Unmount, then dispose the container inside the body: the container
      // holds the drift watchers, and the tear-down's database close waits for
      // queries nobody will read (TESTING.md, Frontend traps).
      await releaseApp(tester);
    }
  });

  testWidgets(
      'the Energy section narrows the list, the strip names the filter and '
      'clears it, and the filter works together with a Label',
      (tester) async {
    try {
      await openApp(tester);

      // Drawer → Next.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Next'));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);

      // Select Low from the sidebar's Energy section.
      await openSidebar(tester);
      expect(find.byKey(const Key('filter_sidebar')), findsOneWidget);
      await tester.tap(find.byKey(const Key('energy_filter_low')));
      await _settle(tester);
      expect(container!.read(energyFilterProvider), contains('low'));
      await closeSidebar(tester);
      await _settle(tester);

      // Only the Low Outcomes are listed: the Medium one, the High one and
      // the one with no energy at all are hidden.
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);
      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Sweep the hall'), findsOneWidget);
      expect(find.text('Buy stamps'), findsNothing);
      expect(find.text('Replace the roof'), findsNothing);
      expect(find.text('Fix the bike'), findsNothing);
      expect(_filterFilled, findsOneWidget,
          reason: 'the funnel says a filter is active');

      // The strip names the energy filter, so it can be dismissed.
      expect(find.byKey(const Key('active_filter_energy')), findsOneWidget);

      // Medium joins Low.
      await openSidebar(tester);
      await tester.tap(find.byKey(const Key('energy_filter_medium')));
      await _settle(tester);
      expect(container!.read(energyFilterProvider), contains('medium'));
      await closeSidebar(tester);
      await _settle(tester);
      await _untilFound(tester, find.text('Buy stamps'));
      await _settle(tester);

      expect(find.text('Buy stamps'), findsOneWidget);
      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Replace the roof'), findsNothing);

      // Dismissing the strip's energy chip clears the energy filter only.
      await tester.tap(find.byKey(const Key('active_filter_energy')));
      await _settle(tester);
      await _untilFound(tester, find.text('Replace the roof'));
      await _settle(tester);

      expect(container!.read(energyFilterProvider), isEmpty);
      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Buy stamps'), findsOneWidget);
      expect(find.text('Replace the roof'), findsOneWidget);
      expect(find.text('Fix the bike'), findsOneWidget);
      expect(_filterOutlined, findsOneWidget);
      expect(_filterFilled, findsNothing);

      // Low together with the Home Label: only the Outcome carrying both is
      // listed.
      await openSidebar(tester);
      await tester.tap(find.byKey(const Key('energy_filter_low')));
      await _settle(tester);
      // The Energy section sits above the Label cloud, so the chip may need
      // scrolling into reach.
      await tester.ensureVisible(find.byKey(const Key('tag_chip_home')));
      await tester.tap(find.byKey(const Key('tag_chip_home')));
      await _settle(tester);
      expect(container!.read(tagFilterProvider), contains('home'));
      await closeSidebar(tester);
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);

      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Replace the roof'), findsNothing,
          reason: 'the High Outcome does not match the Low filter');
      expect(find.text('Sweep the hall'), findsNothing,
          reason: 'the Low Outcome carries no Home Label');

      // Dismissing the energy chip leaves the Label filter standing: the
      // Home Outcome is back, the one without the Label is not.
      await tester.tap(find.byKey(const Key('active_filter_energy')));
      await _settle(tester);
      await _untilFound(tester, find.text('Replace the roof'));
      await _settle(tester);

      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Replace the roof'), findsOneWidget);
      expect(find.text('Sweep the hall'), findsNothing);
      expect(_filterFilled, findsOneWidget,
          reason: 'the Label filter is still active');

      // Low again, on Someday/Maybe: both Outcomes there carry no energy, so
      // the list is empty.
      await openSidebar(tester);
      await tester.tap(find.byKey(const Key('energy_filter_low')));
      await _settle(tester);
      await closeSidebar(tester);
      await _settle(tester);
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Someday/Maybe'));
      await _settle(tester);
      await _settle(tester);

      expect(find.text('Paint the fence'), findsNothing);
      expect(find.text('Learn the banjo'), findsNothing);
      expect(_filterFilled, findsOneWidget,
          reason: 'the funnel says the energy filter is still active');

      // Back to Next, and Clear all from the list's own filter strip: every
      // Outcome is back and both filters are empty.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Next'));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);

      await tester.tap(find.byKey(const Key('active_filter_clear_all')));
      await _settle(tester);
      await _untilFound(tester, find.text('Replace the roof'));
      await _settle(tester);

      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Buy stamps'), findsOneWidget);
      expect(find.text('Fix the bike'), findsOneWidget);
      expect(find.text('Replace the roof'), findsOneWidget);
      expect(find.text('Sweep the hall'), findsOneWidget);
      expect(container!.read(energyFilterProvider), isEmpty);
      expect(container!.read(tagFilterProvider), isEmpty);
      expect(_filterOutlined, findsOneWidget);
      expect(_filterFilled, findsNothing);

      // Select Low once more and clear it from the sidebar this time.
      await openSidebar(tester);
      await tester.tap(find.byKey(const Key('energy_filter_low')));
      await _settle(tester);
      expect(container!.read(energyFilterProvider), contains('low'));
      expect(find.byKey(const Key('filter_sidebar_clear_all')), findsOneWidget);

      await tester.tap(find.byKey(const Key('filter_sidebar_clear_all')));
      await _settle(tester);
      expect(container!.read(energyFilterProvider), isEmpty);
      await closeSidebar(tester);
      await _settle(tester);

      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Replace the roof'), findsOneWidget);
      expect(_filterOutlined, findsOneWidget);
      expect(_filterFilled, findsNothing);
    } finally {
      // Unmount, then dispose the container inside the body: the container
      // holds the drift watchers, and the tear-down's database close waits for
      // queries nobody will read (TESTING.md, Frontend traps).
      await releaseApp(tester);
    }
  });

  testWidgets(
      'the Time estimate section narrows the list to a ceiling, the strip '
      'names it and clears it, and it works with energy and a Label',
      (tester) async {
    try {
      await openApp(tester);

      // Drawer → Next.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Next'));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);

      // A ceiling of 10 minutes: the two 10 minute Outcomes stay; the 30
      // and 120 minute ones go, and so does the one with no estimate.
      await openSidebar(tester);
      // The sidebar offers the coarse estimates only.
      expect(find.text('≤ 2m'), findsOneWidget);
      expect(find.text('≤ 4h'), findsOneWidget);
      expect(find.text('≤ 8h'), findsOneWidget);
      expect(find.text('≤ 5m'), findsNothing);
      expect(find.text('≤ 15m'), findsNothing);
      await tester.tap(find.byKey(const Key('time_estimate_filter_10')));
      await _settle(tester);
      expect(container!.read(timeEstimateCeilingMinutesProvider), 10);
      await closeSidebar(tester);
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);

      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Buy stamps'), findsOneWidget);
      expect(find.text('Sweep the hall'), findsNothing);
      expect(find.text('Replace the roof'), findsNothing);
      expect(find.text('Fix the bike'), findsNothing);
      expect(_filterFilled, findsOneWidget);
      expect(find.byKey(const Key('active_filter_time_estimate')),
          findsOneWidget);
      expect(find.text('≤ 10m'), findsOneWidget);

      // 30 replaces 10; it does not join it.
      await openSidebar(tester);
      await tester.tap(find.byKey(const Key('time_estimate_filter_30')));
      await _settle(tester);
      expect(container!.read(timeEstimateCeilingMinutesProvider), 30);
      await closeSidebar(tester);
      await _settle(tester);
      await _untilFound(tester, find.text('Sweep the hall'));
      await _settle(tester);
      expect(find.text('Sweep the hall'), findsOneWidget);
      expect(find.text('Replace the roof'), findsNothing);

      // Dismissing the strip's chip clears the ceiling.
      await tester.tap(find.byKey(const Key('active_filter_time_estimate')));
      await _settle(tester);
      await _untilFound(tester, find.text('Replace the roof'));
      await _settle(tester);
      expect(container!.read(timeEstimateCeilingMinutesProvider), isNull);
      for (final title in const [
        'Fix the tap',
        'Buy stamps',
        'Sweep the hall',
        'Replace the roof',
        'Fix the bike',
      ]) {
        expect(find.text(title), findsOneWidget);
      }
      expect(_filterOutlined, findsOneWidget);
      expect(_filterFilled, findsNothing);

      // 10 minutes and Low together: only the Low Outcome that fits.
      await openSidebar(tester);
      await tester.tap(find.byKey(const Key('time_estimate_filter_10')));
      await tester.tap(find.byKey(const Key('energy_filter_low')));
      await _settle(tester);
      await closeSidebar(tester);
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);
      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Buy stamps'), findsNothing);
      expect(find.byKey(const Key('active_filter_energy')), findsOneWidget);
      expect(find.byKey(const Key('active_filter_time_estimate')),
          findsOneWidget);

      // Dismissing the energy chip leaves the ceiling standing.
      await tester.tap(find.byKey(const Key('active_filter_energy')));
      await _settle(tester);
      await _untilFound(tester, find.text('Buy stamps'));
      await _settle(tester);
      expect(find.text('Buy stamps'), findsOneWidget);
      expect(find.text('Sweep the hall'), findsNothing);
      expect(_filterFilled, findsOneWidget);

      // Add the Home Label: only the Outcome carrying it that fits.
      await openSidebar(tester);
      await tester.ensureVisible(find.byKey(const Key('tag_chip_home')));
      await tester.tap(find.byKey(const Key('tag_chip_home')));
      await _settle(tester);
      await closeSidebar(tester);
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);
      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Buy stamps'), findsNothing);

      // Someday/Maybe: both Outcomes there have no estimate, so none shows.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Someday/Maybe'));
      await _settle(tester);
      await _settle(tester);
      expect(find.text('Paint the fence'), findsNothing);
      expect(find.text('Learn the banjo'), findsNothing);
      expect(_filterFilled, findsOneWidget);

      // Back on Next, Clear all from the strip clears all three.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Next'));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('active_filter_clear_all')));
      await _settle(tester);
      await _untilFound(tester, find.text('Replace the roof'));
      await _settle(tester);
      expect(find.text('Fix the bike'), findsOneWidget);
      expect(container!.read(timeEstimateCeilingMinutesProvider), isNull);
      expect(container!.read(energyFilterProvider), isEmpty);
      expect(container!.read(tagFilterProvider), isEmpty);

      // Set 10 once more and clear it from the sidebar this time.
      await openSidebar(tester);
      await tester.tap(find.byKey(const Key('time_estimate_filter_10')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('filter_sidebar_clear_all')));
      await _settle(tester);
      expect(container!.read(timeEstimateCeilingMinutesProvider), isNull);
      await closeSidebar(tester);
      await _settle(tester);
      expect(_filterOutlined, findsOneWidget);
    } finally {
      await releaseApp(tester);
    }
  });

  testWidgets(
      'Search narrows by the time-estimate ceiling on top of the term, and '
      'the selection applies without retyping', (tester) async {
    try {
      await openApp(tester);

      // Drawer → Next, and set 10 minutes from the sidebar.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Next'));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);
      await openSidebar(tester);
      await tester.tap(find.byKey(const Key('time_estimate_filter_10')));
      await _settle(tester);
      await closeSidebar(tester);
      await _settle(tester);

      // Drawer → Search.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Search'));
      await _settle(tester);
      await _untilFound(tester, find.text('Search tasks…'));
      await _settle(tester);

      // A ceiling narrows a search; it does not start one.
      expect(find.text('Start typing to search'), findsOneWidget);
      expect(_filterFilled, findsOneWidget);

      // Only the Outcome that fits is listed: the one with no estimate and
      // both Captures are hidden.
      await tester.enterText(find.byType(TextField), 'Fix');
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);
      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Fix the bike'), findsNothing);
      expect(find.text('Fix the printer'), findsNothing);
      expect(find.text('Fix the radio'), findsNothing);

      // Clearing the filter brings them all back for the same term.
      await tester.tap(find.byKey(const Key('active_filter_clear_all')));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the bike'));
      await _settle(tester);
      expect(find.text('Fix the bike'), findsOneWidget);
      expect(find.text('Fix the printer'), findsOneWidget);
      expect(find.text('Fix the radio'), findsOneWidget);
      expect(_filterOutlined, findsOneWidget);

      // Set 10 from the funnel on Search itself: narrowed again, no retyping.
      await openSidebar(tester);
      await tester.tap(find.byKey(const Key('time_estimate_filter_10')));
      await _settle(tester);
      await closeSidebar(tester);
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);
      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Fix the bike'), findsNothing);

      // The completed "Fix the gate" has no estimate, so the hint about
      // matches in completed tasks does not promise it.
      await tester.enterText(find.byType(TextField), 'gate');
      await _settle(tester);
      expect(find.textContaining('completed tasks'), findsNothing);

      // Without the ceiling the same term does show the hint.
      await tester.tap(find.byKey(const Key('active_filter_clear_all')));
      await _settle(tester);
      await _untilFound(tester, find.textContaining('match in completed tasks'));
      expect(find.textContaining('1 match in completed tasks'), findsOneWidget);
    } finally {
      await releaseApp(tester);
    }
  });

  testWidgets(
      'Search narrows by the energy levels on top of the term, and the '
      'selection applies without retyping', (tester) async {
    try {
      await openApp(tester);

      // Drawer → Next, and select Low from the sidebar's Energy section.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Next'));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);

      await openSidebar(tester);
      await tester.tap(find.byKey(const Key('energy_filter_low')));
      await _settle(tester);
      expect(container!.read(energyFilterProvider), contains('low'));
      await closeSidebar(tester);
      await _settle(tester);

      // Drawer → Search. /search sits outside the shell, so the Search screen
      // has its own title bar and its own funnel.
      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await _settle(tester);
      await tester.tap(find.text('Search'));
      await _settle(tester);
      await _untilFound(tester, find.text('Search tasks…'));
      await _settle(tester);

      // Nothing typed yet: an energy level narrows a search, it does not
      // start one, so the recent searches still stand in for the results.
      expect(find.text('Start typing to search'), findsOneWidget);
      expect(_filterFilled, findsOneWidget,
          reason: 'the funnel says the energy selection is still active');

      // Type a term. Only the Low Outcome is listed: the Outcome with no
      // energy is hidden, and so are both Captures — a Capture carries no
      // energy at all.
      await tester.enterText(find.byType(TextField), 'Fix');
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);

      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Fix the bike'), findsNothing,
          reason: 'an Outcome with no energy is hidden');
      expect(find.text('Fix the printer'), findsNothing,
          reason: 'a Capture carries no energy');
      expect(find.text('Fix the radio'), findsNothing,
          reason: 'a Capture carries no energy');

      // Clear the filter: the same term now finds everything, Captures
      // included.
      await tester.tap(find.byKey(const Key('active_filter_clear_all')));
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the bike'));
      await _settle(tester);

      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Fix the bike'), findsOneWidget);
      expect(find.text('Fix the printer'), findsOneWidget);
      expect(find.text('Fix the radio'), findsOneWidget);
      expect(_filterOutlined, findsOneWidget);
      expect(_filterFilled, findsNothing);

      // Select Low again from the funnel on Search itself: the results
      // narrow again, without the term being retyped.
      await openSidebar(tester);
      await tester.tap(find.byKey(const Key('energy_filter_low')));
      await _settle(tester);
      await closeSidebar(tester);
      await _settle(tester);
      await _untilFound(tester, find.text('Fix the tap'));
      await _settle(tester);

      expect(find.text('Fix the tap'), findsOneWidget);
      expect(find.text('Fix the bike'), findsNothing);
      expect(find.text('Fix the printer'), findsNothing);
      expect(_filterFilled, findsOneWidget);

      // The completed Outcome carries no energy, so the hint never offers it.
      await tester.enterText(find.byType(TextField), 'gate');
      await _settle(tester);
      await _untilFound(tester, find.textContaining('No tasks match'));
      await _settle(tester);

      expect(find.textContaining('No tasks match'), findsOneWidget);
      expect(find.textContaining('completed tasks'), findsNothing,
          reason: 'the completed Outcome carries no energy');
    } finally {
      // Unmount, then dispose the container inside the body: the container
      // holds the drift watchers, and the tear-down's database close waits for
      // queries nobody will read (TESTING.md, Frontend traps).
      await releaseApp(tester);
    }
  });
}
