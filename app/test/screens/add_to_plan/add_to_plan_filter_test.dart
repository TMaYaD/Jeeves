/// Widget tests for the filter sidebar narrowing "Add to Today's Plan"
/// (GitHub issue #1366).
///
/// The sidebar's Labels, energy levels and time-estimate ceiling narrow the
/// rows on show and the search results alike, the off-Next group included.
/// The screen is mounted through the real router over a real in-memory store,
/// so the test sees the wiring the screen does and not a stand-in.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/tag_filter_provider.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';

import '../../helpers/add_to_plan_harness.dart';
import '../../helpers/settle.dart';
import '../../test_helpers.dart';

/// A row on "Add to Today's Plan".
Finder _row(String id) => find.byKey(ValueKey('add_to_plan_row_$id'));

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late AddToPlanApp app;

  setUp(() async {
    db = GtdDatabase(NativeDatabase.memory());
    // A session is open, with one Outcome already on its Plan: the screen
    // offers the Outcomes that are not on it.
    await insertAddToPlanOutcome(db, id: 'planned');
    await db.focusSessionDao.openSession(
        userId: addToPlanUserId,
        taskIds: ['planned'],
        now: addToPlanSessionStart);
    app = AddToPlanApp(db);
  });

  tearDown(() async => db.close());

  /// Opens the filter sidebar and selects the Label chip [tagId].
  Future<void> selectLabel(WidgetTester tester, String tagId) async {
    await tester.tap(find.byKey(appTitleBarFilterKey));
    await drainRealAsync(tester);
    await tester.tap(find.byKey(Key('tag_chip_$tagId')));
    await drainRealAsync(tester);
  }

  testWidgets('a Label narrows the rows to the Outcomes carrying it',
      (tester) async {
    try {
      final home = await addToPlanLabel(db, 'home');
      await insertAddToPlanOutcome(db, id: 'plants', label: 'home');
      await insertAddToPlanOutcome(db, id: 'sink', label: 'home');
      await insertAddToPlanOutcome(db, id: 'milk', label: 'shop');
      await app.open(tester);

      expect(_row('plants'), findsOneWidget);
      expect(_row('sink'), findsOneWidget);
      expect(_row('milk'), findsOneWidget);

      await selectLabel(tester, home);

      // The Outcome carrying the Label stays; the one without it goes.
      expect(_row('plants'), findsOneWidget);
      expect(_row('sink'), findsOneWidget);
      expect(_row('milk'), findsNothing);
      expect(app.container!.read(tagFilterProvider), {home});
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('a Label narrows the search results, the off-Next group '
      'included', (tester) async {
    try {
      final home = await addToPlanLabel(db, 'home');
      // Two Someday Outcomes: one carries the Label, the other does not.
      await insertAddToPlanOutcome(
          db, id: 'trip', intent: 'maybe', title: 'Plan the trip',
          label: 'home');
      await insertAddToPlanOutcome(
          db, id: 'party', intent: 'maybe', title: 'Plan the party',
          label: 'shop');
      await app.open(tester);

      await tester.enterText(find.byKey(const Key('add_to_plan_search')),
          'plan');
      await tester.pump();
      expect(_row('trip'), findsOneWidget);
      expect(_row('party'), findsOneWidget);

      await selectLabel(tester, home);

      // The search still matches, but the filter narrows the matches.
      expect(_row('trip'), findsOneWidget);
      expect(_row('party'), findsNothing);
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('a waiting-for Outcome is narrowed by a Label too',
      (tester) async {
    try {
      final home = await addToPlanLabel(db, 'home');
      // Both wait on a Person, so neither is on Next: the search finds them.
      await insertAddToPlanOutcome(db, id: 'invoice',
          title: 'Chase the invoice', label: 'home', personBlocked: true);
      await insertAddToPlanOutcome(db, id: 'quote',
          title: 'Chase the quote', label: 'shop', personBlocked: true);
      await app.open(tester);

      await tester.enterText(find.byKey(const Key('add_to_plan_search')),
          'chase');
      await tester.pump();
      expect(_row('invoice'), findsOneWidget);
      expect(_row('quote'), findsOneWidget);

      await selectLabel(tester, home);

      expect(_row('invoice'), findsOneWidget);
      expect(_row('quote'), findsNothing);
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('an energy level narrows the rows', (tester) async {
    try {
      await insertAddToPlanOutcome(db, id: 'light', energyLevel: 'low');
      await insertAddToPlanOutcome(db, id: 'heavy', energyLevel: 'high');
      await insertAddToPlanOutcome(db, id: 'unlabelled');
      await app.open(tester);

      expect(_row('light'), findsOneWidget);
      expect(_row('heavy'), findsOneWidget);
      expect(_row('unlabelled'), findsOneWidget);

      await tester.tap(find.byKey(appTitleBarFilterKey));
      await drainRealAsync(tester);
      await tester.tap(find.byKey(const Key('energy_filter_low')));
      await drainRealAsync(tester);

      expect(_row('light'), findsOneWidget);
      expect(_row('heavy'), findsNothing);
      // An Outcome with no energy matches no level, so it drops out too.
      expect(_row('unlabelled'), findsNothing);
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('a time-estimate ceiling narrows the rows', (tester) async {
    try {
      await insertAddToPlanOutcome(db, id: 'short', timeEstimate: 10);
      await insertAddToPlanOutcome(db, id: 'long', timeEstimate: 60);
      await insertAddToPlanOutcome(db, id: 'unestimated');
      await app.open(tester);

      expect(_row('short'), findsOneWidget);
      expect(_row('long'), findsOneWidget);
      expect(_row('unestimated'), findsOneWidget);

      await tester.tap(find.byKey(appTitleBarFilterKey));
      await drainRealAsync(tester);
      await tester.tap(find.byKey(const Key('time_estimate_filter_30')));
      await drainRealAsync(tester);

      expect(_row('short'), findsOneWidget);
      expect(_row('long'), findsNothing);
      // An Outcome with no estimate is under no ceiling, so it drops out.
      expect(_row('unestimated'), findsNothing);

      // A wider ceiling lets the longer one through.
      await tester.tap(find.byKey(const Key('time_estimate_filter_60')));
      await drainRealAsync(tester);

      expect(_row('short'), findsOneWidget);
      expect(_row('long'), findsOneWidget);
      expect(_row('unestimated'), findsNothing);
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('clearing the filters brings every row back', (tester) async {
    try {
      final home = await addToPlanLabel(db, 'home');
      await insertAddToPlanOutcome(db, id: 'plants', label: 'home');
      await insertAddToPlanOutcome(db, id: 'milk', label: 'shop');
      await app.open(tester);

      await selectLabel(tester, home);
      expect(_row('milk'), findsNothing);

      await tester.tap(find.byKey(const Key('filter_sidebar_clear_all')));
      await drainRealAsync(tester);

      expect(_row('plants'), findsOneWidget);
      expect(_row('milk'), findsOneWidget);
      expect(app.container!.read(tagFilterProvider), isEmpty);
    } finally {
      await app.release(tester);
    }
  });
}
