import 'package:flutter/material.dart';
import 'package:jeeves/widgets/outcome_row.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/search_result.dart';
import 'package:jeeves/providers/search_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/screens/search/search_screen.dart';
import 'package:jeeves/screens/search/widgets/search_filter_bar.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';
import 'package:jeeves/widgets/priority_label.dart';

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

Widget _buildScreen({
  Stream<List<SearchResult>>? resultsStream,
  Stream<int>? hiddenCountStream,
}) {
  return ProviderScope(
    overrides: [
      // Bypass database + auth; always return empty results unless overridden.
      searchResultsProvider.overrideWith(
        (_) => resultsStream ?? Stream.value(<SearchResult>[]),
      ),
      hiddenDoneMatchCountProvider.overrideWith(
        (_) => hiddenCountStream ?? Stream.value(0),
      ),
      // Bypass SharedPreferences; start with no recent searches.
      recentSearchesProvider.overrideWith(
        () => _EmptyRecentSearchesNotifier(),
      ),
      // The filter sidebar is built even while it is closed, so the Label
      // cloud reads the database; this screen has none.
      contextTagsWithCountProvider.overrideWith((_) => Stream.value([])),
    ],
    child: const MaterialApp(home: SearchScreen()),
  );
}

class _EmptyRecentSearchesNotifier extends RecentSearchesNotifier {
  @override
  List<String> build() => const [];
}

Todo _fakeTodo() => Todo(
      id: 'fake-1',
      title: 'Fake task',
      notes: null,
      doneAt: null,
      priority: 2,
      dueDate: null,
      createdAt: DateTime(2024, 1, 1),
      updatedAt: null,
      intent: 'next',
      timeEstimate: null,
      energyLevel: null,
      captureSource: 'manual',
      locationId: null,
      userId: 'local',
    );

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  group('SearchScreen', () {
    testWidgets('renders without error on fresh install (no pre-existing provider state)',
        (tester) async {
      // Regression test for https://github.com/TMaYaD/Jeeves/issues/154
      // Previously SearchScreen called ref.read(...).update() synchronously in
      // initState, which threw "Tried to modify a provider while the widget
      // tree was building" when the provider had never been alive before.
      await tester.pumpWidget(_buildScreen());
      await tester.pump();

      // Should not throw; screen should show the search hint text, start with
      // an empty field, and render no result rows.
      expect(find.text('Search tasks…'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(find.byType(ListTile), findsNothing);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller?.text ?? '', isEmpty);
    });

    testWidgets('adopts the shared title bar with a back leading',
        (tester) async {
      // The bar owns the back affordance; the query field is no longer wrapped
      // in a Row with its own back button.
      await tester.pumpWidget(_buildScreen());
      await tester.pump();

      expect(
        find.descendant(
          of: find.byType(AppTitleBar),
          matching: find.text('Search'),
        ),
        findsOneWidget,
      );
      final bar = tester.widget<AppTitleBar>(find.byType(AppTitleBar));
      expect(bar.leading, AppTitleBarLeading.back);
      expect(find.byKey(appTitleBarLeadingKey), findsOneWidget);
    });

    testWidgets('pins the global capture action in the bar (#458)',
        (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pump();

      // Direct find.byKey: the pinned slot never overflows.
      expect(find.byKey(const Key('capture_action')), findsOneWidget);
    });

    testWidgets('the funnel sits right of capture and opens the filter sidebar',
        (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pump();

      expect(find.byKey(appTitleBarFilterKey), findsOneWidget);

      // The funnel is in the title bar's pinned filter slot, immediately
      // right of the pinned capture action.
      final captureX =
          tester.getCenter(find.byKey(const Key('capture_action'))).dx;
      final filterX = tester.getCenter(find.byKey(appTitleBarFilterKey)).dx;
      expect(filterX, greaterThan(captureX));

      // It opens the filter sidebar.
      await tester.tap(find.byKey(appTitleBarFilterKey));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('filter_sidebar')), findsOneWidget);
    });

    testWidgets('the bar carries only Include Done: no Energy and no Time chip',
        (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pump();

      // The energy levels live in the filter sidebar now, so the inline chip
      // is gone. Look inside the bar: the sidebar carries an "Energy"
      // heading of its own.
      final bar = find.byType(SearchFilterBar);
      expect(bar, findsOneWidget);
      expect(
        find.descendant(of: bar, matching: find.text('Energy')),
        findsNothing,
      );
      expect(
        find.descendant(of: bar, matching: find.text('Time')),
        findsNothing,
      );
      expect(
        find.descendant(of: bar, matching: find.text('Include Done')),
        findsOneWidget,
      );
    });

    testWidgets('query resets after leaving and reopening search', (tester) async {
      // Use a single ProviderScope so the same container persists across
      // navigations. Without autoDispose the provider would survive the pop
      // and the text would not clear on reopen.
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            searchResultsProvider.overrideWith(
              (_) => Stream.value(<SearchResult>[]),
            ),
            hiddenDoneMatchCountProvider.overrideWith((_) => Stream.value(0)),
            recentSearchesProvider.overrideWith(
              () => _EmptyRecentSearchesNotifier(),
            ),
            contextTagsWithCountProvider.overrideWith((_) => Stream.value([])),
          ],
          child: MaterialApp(
            navigatorKey: navigatorKey,
            home: const SizedBox.shrink(),
            routes: {'/search': (_) => const SearchScreen()},
          ),
        ),
      );

      navigatorKey.currentState!.pushNamed('/search');
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'inbox');
      await tester.pump();

      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();

      // Reopen within the same container — autoDispose must have reset the provider.
      navigatorKey.currentState!.pushNamed('/search');
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller?.text ?? '', isEmpty);
    });
  });

  group('SearchScreen — hidden done-match hint', () {
    testWidgets('empty results with no hidden matches shows no hint',
        (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pump();

      // Type something and advance past the 300ms debounce so the empty state
      // is visible.
      await tester.enterText(find.byType(TextField), 'foo');
      await tester.pump(const Duration(milliseconds: 400)); // fire debounce
      await tester.pump(); // process stream emissions

      expect(find.textContaining('completed tasks'), findsNothing);
    });

    testWidgets('empty results with hidden matches shows hint with count',
        (tester) async {
      await tester.pumpWidget(
        _buildScreen(hiddenCountStream: Stream.value(3)),
      );
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'foo');
      await tester.pump(const Duration(milliseconds: 400)); // fire debounce
      await tester.pump(); // process stream emissions

      expect(find.textContaining('3 matches in completed tasks'), findsOneWidget);
    });

    testWidgets('hint uses singular form when count is 1', (tester) async {
      await tester.pumpWidget(
        _buildScreen(hiddenCountStream: Stream.value(1)),
      );
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'foo');
      await tester.pump(const Duration(milliseconds: 400)); // fire debounce
      await tester.pump(); // process stream emissions

      expect(find.textContaining('1 match in completed tasks'), findsOneWidget);
    });

    testWidgets('tapping hint sets includeDone to true', (tester) async {
      late ProviderContainer container;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            searchResultsProvider.overrideWith(
              (_) => Stream.value(<SearchResult>[]),
            ),
            hiddenDoneMatchCountProvider.overrideWith(
              (_) => Stream.value(3),
            ),
            recentSearchesProvider.overrideWith(
              () => _EmptyRecentSearchesNotifier(),
            ),
            contextTagsWithCountProvider.overrideWith((_) => Stream.value([])),
          ],
          child: Builder(
            builder: (context) {
              container = ProviderScope.containerOf(context);
              return const MaterialApp(home: SearchScreen());
            },
          ),
        ),
      );
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'foo');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();

      expect(container.read(searchQueryProvider).includeDone, isFalse);

      await tester.tap(find.textContaining('matches in completed tasks'));
      await tester.pump();

      expect(container.read(searchQueryProvider).includeDone, isTrue);
    });

    testWidgets('hint not shown when results are non-empty', (tester) async {
      final fakeResult = SearchResult(
        todo: _fakeTodo(),
        tags: const [],
        matchedFields: const {},
        matchSnippet: null,
      );
      await tester.pumpWidget(
        _buildScreen(
          resultsStream: Stream.value([fakeResult]),
          hiddenCountStream: Stream.value(2),
        ),
      );
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'foo');
      await tester.pump(const Duration(milliseconds: 400)); // fire debounce
      await tester.pump(); // process stream emissions

      expect(find.byType(OutcomeRow), findsOneWidget);
      expect(find.textContaining('completed tasks'), findsNothing);
      expect(find.byType(PriorityLabel), findsOneWidget);
    });

    testWidgets('a Capture result carries no Priority label', (tester) async {
      // A Capture is not an Outcome: it has no Priority of its own to show.
      await tester.pumpWidget(
        _buildScreen(
          resultsStream: Stream.value([
            SearchResult(
              capture: Capture(
                id: 'c1',
                title: 'Buy milk',
                notes: null,
                captureSource: 'manual',
                createdAt: DateTime(2024, 1, 1),
                clarifiedAt: null,
                updatedAt: null,
                userId: 'local',
              ),
              tags: const [],
              matchedFields: const {},
            ),
          ]),
        ),
      );
      await tester.pump();

      // The screen shows results only once the query is set.
      await tester.enterText(find.byType(TextField), 'foo');
      await tester.pump(const Duration(milliseconds: 400)); // fire debounce
      await tester.pump(); // process stream emissions

      expect(find.byType(OutcomeRow), findsOneWidget);
      expect(find.byType(PriorityLabel), findsNothing);
    });
  });
}
