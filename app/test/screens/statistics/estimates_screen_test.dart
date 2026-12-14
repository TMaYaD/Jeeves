/// The Estimates page: the ledger in full (issue #51).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import 'package:jeeves/models/estimate_accuracy.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/estimates_provider.dart';
import 'package:jeeves/screens/statistics/estimates_copy.dart';
import 'package:jeeves/screens/statistics/estimates_screen.dart';
import 'package:jeeves/screens/statistics/estimates_style.dart';
import 'package:jeeves/screens/statistics/statistics_screen.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';

final _now = DateTime.utc(2026, 12, 12, 12);

CountedOutcome _outcome(
  String id,
  String title, {
  required int daysAgo,
  required int estimateMinutes,
  required int loggedMinutes,
}) => CountedOutcome(
  outcomeId: id,
  title: title,
  estimateMinutes: estimateMinutes,
  loggedMinutes: loggedMinutes,
  doneAtUtc: _now.subtract(Duration(days: daysAgo)),
);

/// The ledger the page is given: three Outcomes in the last week, three in
/// the week before it, and one more in the last thirty days.
List<CountedOutcome> _ledger() => [
  _outcome(
    'a',
    'Write the report',
    daysAgo: 1,
    estimateMinutes: 30,
    loggedMinutes: 30,
  ),
  _outcome(
    'b',
    'Review the deck',
    daysAgo: 2,
    estimateMinutes: 30,
    loggedMinutes: 60,
  ),
  _outcome(
    'c',
    'Send the invoice',
    daysAgo: 3,
    estimateMinutes: 30,
    loggedMinutes: 30,
  ),
  _outcome(
    'd',
    'Plan the quarter',
    daysAgo: 20,
    estimateMinutes: 60,
    loggedMinutes: 60,
  ),
  _outcome(
    'e',
    'Book the flights',
    daysAgo: 10,
    estimateMinutes: 30,
    loggedMinutes: 60,
  ),
  _outcome(
    'f',
    'Answer the backlog',
    daysAgo: 11,
    estimateMinutes: 30,
    loggedMinutes: 90,
  ),
  _outcome(
    'g',
    'Archive the notes',
    daysAgo: 12,
    estimateMinutes: 30,
    loggedMinutes: 30,
  ),
];

/// A ledger whose last seven days hold nothing: the thirty days do.
List<CountedOutcome> _ledgerWithoutAWeek() => [
  _outcome(
    'd',
    'Plan the quarter',
    daysAgo: 20,
    estimateMinutes: 60,
    loggedMinutes: 60,
  ),
];

/// The page over the ledger.
///
/// The page reads the ledger from the store and dates it itself, so the
/// tests hand it the ledger and fix the clock: "Yesterday" stays a fact
/// rather than a coincidence of the day it runs.
Widget _app(List<CountedOutcome> ledger) => ProviderScope(
  overrides: [
    countedOutcomesProvider.overrideWithValue(
      AsyncValue<List<CountedOutcome>>.data(ledger),
    ),
    // The page reads the clock for the rows' dates: a fixed clock keeps
    // "Yesterday" a fact rather than a coincidence of the day it runs.
    clockProvider.overrideWithValue(() => _now),
  ],
  child: const MaterialApp(home: EstimatesScreen()),
);

/// The page over a router, for the way back to Now.
Widget _appWithRouter(List<CountedOutcome> ledger) => ProviderScope(
  overrides: [
    countedOutcomesProvider.overrideWithValue(
      AsyncValue<List<CountedOutcome>>.data(ledger),
    ),
    clockProvider.overrideWithValue(() => _now),
  ],
  child: MaterialApp.router(
    routerConfig: GoRouter(
      initialLocation: '/statistics/estimates',
      routes: [
        GoRoute(
          path: '/statistics/estimates',
          builder: (_, _) => const EstimatesScreen(),
        ),
        GoRoute(
          path: '/focus',
          builder: (_, _) => const Scaffold(body: Text('Now body')),
        ),
      ],
    ),
  ),
);

/// The date label a row shows, worked out from the local calendar.
///
/// The page counts days on the device's calendar, so the expectation is
/// worked out the same way: a test that assumed a time zone would fail on a
/// machine in another one.
String _dateLabel(Duration ago) {
  final done = _now.subtract(ago).toLocal();
  final today = _now.toLocal();
  // The calendar days, not the hours between them: across a daylight-saving
  // change two consecutive local midnights can be 23 hours apart.
  final days = DateTime.utc(
    today.year,
    today.month,
    today.day,
  ).difference(DateTime.utc(done.year, done.month, done.day)).inDays;
  if (days == 0) return 'Today';
  if (days == 1) return 'Yesterday';
  return DateFormat('EEE, MMM d').format(done);
}

/// The row that holds [title].
Finder _row(String title) => find.ancestor(
  of: find.text(title),
  matching: find.byWidgetPredicate(
    (widget) =>
        widget is Container &&
        widget.decoration is BoxDecoration &&
        (widget.decoration as BoxDecoration).color == estimatesDoneRowFill,
  ),
);

void main() {
  testWidgets('the page holds a card for each period', (tester) async {
    await tester.pumpWidget(_app(_ledger()));
    await tester.pumpAndSettle();

    expect(find.text('LAST 7 DAYS'), findsOneWidget);
    expect(find.text('LAST 30 DAYS'), findsOneWidget);
  });

  testWidgets('a period names its figure, its count and its trend', (
    tester,
  ) async {
    await tester.pumpWidget(_app(_ledger()));
    await tester.pumpAndSettle();

    // The week: 30 minutes planned, 60 logged, over three Outcomes.
    expect(find.text('33% longer'), findsOneWidget);
    expect(find.text('3 Outcomes'), findsOneWidget);
    expect(find.text('Improving'), findsOneWidget);
    expect(find.text('Was 100% longer the week before'), findsOneWidget);

    // The thirty days hold the week as well.
    expect(find.text('50% longer'), findsOneWidget);
    expect(find.text('7 Outcomes'), findsOneWidget);
  });

  testWidgets('a period with nothing before it shows no trend', (tester) async {
    await tester.pumpWidget(_app(_ledger()));
    await tester.pumpAndSettle();

    // The thirty days have nothing before them to be compared with, so no
    // trend is shown at all: no glyph, no word, no gap.
    expect(find.byIcon(Icons.trending_down), findsNothing);
    expect(find.text('Steady'), findsNothing);
    expect(find.text('Getting worse'), findsNothing);
    expect(find.text('Was as planned the month before'), findsNothing);
  });

  testWidgets('the Outcomes are listed with what they took beside what was '
      'expected', (tester) async {
    await tester.pumpWidget(_app(_ledger()));
    await tester.pumpAndSettle();

    expect(find.text('Write the report'), findsOneWidget);
    expect(find.text('Review the deck'), findsOneWidget);
    expect(find.text('Est 30m'), findsWidgets);
    // Two of the three Outcomes took thirty minutes; the third took an hour.
    expect(find.text('Actual 30m'), findsNWidgets(2));
    expect(find.text('Actual 1h'), findsOneWidget);

    // The row's own wording, beside its title.
    expect(find.text('As planned'), findsNWidgets(2));
    expect(find.text('100% longer'), findsOneWidget);
  });

  testWidgets('the rows are newest first', (tester) async {
    await tester.pumpWidget(_app(_ledger()));
    await tester.pumpAndSettle();

    final titles = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(ListView),
            matching: find.byType(Text),
          ),
        )
        .map((text) => text.data)
        .where((data) => data != null && data.contains('the '))
        .toList();

    expect(
      titles.indexOf('Write the report'),
      lessThan(titles.indexOf('Review the deck')),
      reason: 'the Outcome finished yesterday comes before the one before it',
    );
  });

  testWidgets('a row draws both bars, the longer one full width', (
    tester,
  ) async {
    await tester.pumpWidget(_app(_ledger()));
    await tester.pumpAndSettle();

    final bars = tester
        .widgetList<FractionallySizedBox>(
          find.descendant(
            of: _row('Review the deck'),
            matching: find.byType(FractionallySizedBox),
          ),
        )
        .toList();

    expect(bars, hasLength(2));
    // Thirty minutes planned against sixty logged: half the width, and the
    // whole of it.
    expect(bars.first.widthFactor, 0.5);
    expect(bars.last.widthFactor, 1);
  });

  testWidgets('tapping a period card swaps the list', (tester) async {
    await tester.pumpWidget(_app(_ledger()));
    await tester.pumpAndSettle();

    expect(find.text('LAST 7 DAYS · 3 OUTCOMES'), findsOneWidget);
    expect(find.text('Plan the quarter'), findsNothing);

    await tester.tap(find.text('LAST 30 DAYS'));
    await tester.pumpAndSettle();

    expect(find.text('LAST 30 DAYS · 7 OUTCOMES'), findsOneWidget);
    // The newest Outcome is at the top of the list.
    expect(find.text('Write the report'), findsOneWidget);
    // The month holds the fourth Outcome too, at the bottom of the list:
    // the list scrolls to it.
    await tester.scrollUntilVisible(find.text('Plan the quarter'), 200);
    expect(find.text('Plan the quarter'), findsOneWidget);
  });

  testWidgets('the week is selected when the page opens', (tester) async {
    await tester.pumpWidget(_app(_ledger()));
    await tester.pumpAndSettle();

    expect(find.text('LAST 7 DAYS · 3 OUTCOMES'), findsOneWidget);
  });

  testWidgets('the thirty days are selected when the week holds nothing', (
    tester,
  ) async {
    await tester.pumpWidget(_app(_ledgerWithoutAWeek()));
    await tester.pumpAndSettle();

    expect(find.text('LAST 30 DAYS · 1 OUTCOME'), findsOneWidget);
  });

  testWidgets('the cards and the rows read as sentences', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(_app(_ledger()));
    await tester.pumpAndSettle();

    const card =
        'Last 7 days: work took 33% longer than planned, from 3 '
        'Outcomes. Improving: the 7 days before took 100% longer.';
    expect(tester.getSemantics(find.bySemanticsLabel(card)).label, card);

    final row =
        'Write the report, done ${_dateLabel(const Duration(days: 1))}. '
        'Estimated 30m, took 30m: As planned.';
    expect(tester.getSemantics(find.bySemanticsLabel(row)).label, row);

    handle.dispose();
  });

  testWidgets('the way back names where it leads', (tester) async {
    await tester.pumpWidget(_app(_ledger()));
    await tester.pumpAndSettle();

    final leading = tester.widget<IconButton>(
      find.byKey(appTitleBarLeadingKey),
    );
    expect(leading.tooltip, 'Back to Statistics');
    // The glyph is the shared one: the tooltip names the way out, it does not
    // replace it.
    expect(find.byIcon(Icons.arrow_back_ios_new), findsOneWidget);
  });

  testWidgets('the page says nothing while the ledger is still being read', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          countedOutcomesProvider.overrideWithValue(
            const AsyncValue<List<CountedOutcome>>.loading(),
          ),
        ],
        child: const MaterialApp(home: EstimatesScreen()),
      ),
    );
    await tester.pump();

    // The read is local and quick: no spinner, nothing said.
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(EstimatesView), findsNothing);
  });

  testWidgets('a failed read leaves the page with its empty state', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          countedOutcomesProvider.overrideWithValue(
            AsyncValue<List<CountedOutcome>>.error(
              StateError('the read failed'),
              StackTrace.current,
            ),
          ),
        ],
        child: const MaterialApp(home: EstimatesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // The page has an empty state and no error state of its own: a failed
    // read lands on the empty page rather than on a blank one, and the read
    // is tried again when the page is opened next.
    expect(find.text(estimatesEmptyPageLine), findsOneWidget);
    expect(find.byType(EstimatesView), findsNothing);
  });

  testWidgets('the page dates the ledger at its own opening', (tester) async {
    // The Statistics card is open and reads the clock. Two days later the
    // Estimates page opens and reads the clock again: the Outcome that has
    // fallen out of the last seven days is no longer counted there.
    var now = _now;
    final container = ProviderContainer(
      overrides: [
        countedOutcomesProvider.overrideWithValue(
          AsyncValue<List<CountedOutcome>>.data([
            _outcome(
              'a',
              'Write the report',
              daysAgo: 6,
              estimateMinutes: 30,
              loggedMinutes: 30,
            ),
          ]),
        ),
        clockProvider.overrideWithValue(() => now),
      ],
    );
    addTearDown(container.dispose);

    final router = GoRouter(
      initialLocation: '/statistics',
      routes: [
        GoRoute(
          path: '/statistics',
          builder: (_, _) => const StatisticsScreen(),
        ),
        GoRoute(
          path: '/statistics/estimates',
          builder: (_, _) => const EstimatesScreen(),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    // Six days old: inside the last seven days.
    expect(find.textContaining('over the last 7 days'), findsOneWidget);

    // Two days pass.
    now = _now.add(const Duration(days: 2));

    router.push('/statistics/estimates');
    await tester.pumpAndSettle();

    // Eight days old now: out of the last seven days, in the last thirty.
    expect(find.text('LAST 30 DAYS · 1 OUTCOME'), findsOneWidget);
    expect(find.text('LAST 7 DAYS · 1 OUTCOME'), findsNothing);
  });

  testWidgets('the list note is read out', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(_app(_ledger()));
    await tester.pumpAndSettle();

    // The note says what the list holds and how it is ordered, so it is
    // read out with the rest of the page.
    expect(find.bySemanticsLabel(estimatesListNote), findsOneWidget);

    handle.dispose();
  });

  testWidgets('a row dates the Outcome on the calendar', (tester) async {
    // Half past midnight on the ninth, and an Outcome finished at half past
    // eleven on the seventh: two calendar days back, though the clock has
    // run for only a day and an hour. A row that counted the hours between
    // the two local midnights would call it yesterday. Across a
    // daylight-saving change the two midnights can be 23 hours apart, and
    // counting hours would call last night's Outcome "today" there.
    final now = DateTime(2026, 3, 9, 0, 30);
    final done = DateTime(2026, 3, 7, 23, 30);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          countedOutcomesProvider.overrideWithValue(
            AsyncValue<List<CountedOutcome>>.data([
              CountedOutcome(
                outcomeId: 'a',
                title: 'Write the report',
                estimateMinutes: 30,
                loggedMinutes: 30,
                doneAtUtc: done.toUtc(),
              ),
            ]),
          ),
          clockProvider.overrideWithValue(() => now),
        ],
        child: const MaterialApp(home: EstimatesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(DateFormat('EEE, MMM d').format(done)), findsOneWidget);
    expect(find.text('Yesterday'), findsNothing);
  });

  group('the empty page', () {
    testWidgets('says so in Jeeves\' words', (tester) async {
      await tester.pumpWidget(_app(const []));
      await tester.pumpAndSettle();

      // The pool's line: one of the three, drawn once.
      expect(
        find.textContaining('sir.'),
        findsOneWidget,
        reason: 'the first line comes from the pool, the second is guidance',
      );
      expect(find.text(estimatesEmptyPageLine), findsOneWidget);
      expect(find.text('Go to Now'), findsOneWidget);
      // The mark: the insight glyph on a soft brand circle.
      expect(find.byIcon(Icons.insights), findsOneWidget);
    });

    testWidgets('says what is missing when the ledger has held Outcomes', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app([
          _outcome(
            'old',
            'Long gone',
            daysAgo: 90,
            estimateMinutes: 30,
            loggedMinutes: 30,
          ),
        ]),
      );
      await tester.pumpAndSettle();

      expect(find.text(estimatesEmptyNothingRecentLine), findsOneWidget);
      expect(find.text(estimatesEmptyPageLine), findsOneWidget);
    });

    testWidgets('Go to Now opens Now', (tester) async {
      await tester.pumpWidget(_appWithRouter(const []));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Go to Now'));
      await tester.pumpAndSettle();

      expect(find.text('Now body'), findsOneWidget);
    });
  });
}
