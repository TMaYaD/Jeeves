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
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/providers/tag_filter_provider.dart';
import 'package:jeeves/widgets/active_filter_bar.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';

import '../../helpers/add_to_plan_harness.dart';
import '../../helpers/settle.dart';
import '../../test_helpers.dart';

/// A row on "Add to Today's Plan".
Finder _row(String id) => find.byKey(ValueKey('add_to_plan_row_$id'));

/// The text [text] inside the active-filter strip.
///
/// A Label's chip carries the key `tag_chip_<id>` in the sidebar and in the
/// strip alike, so the strip is named by its widget rather than by a key the
/// two share.
Finder _inStrip(String text) => find.descendant(
      of: find.byType(ActiveFilterBar),
      matching: find.text(text),
    );

/// The tick box of one row.
Finder _rowBox(String id) => find.descendant(
      of: _row(id),
      matching: find.byType(Checkbox),
    );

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
  ///
  /// The sidebar stays open: it covers the screen, so a test that needs to
  /// reach the rows or the button closes it with [closeSidebar].
  Future<void> selectLabel(WidgetTester tester, String tagId) async {
    await tester.tap(find.byKey(appTitleBarFilterKey));
    await drainRealAsync(tester);
    await tester.tap(find.byKey(Key('tag_chip_$tagId')));
    await drainRealAsync(tester);
  }

  /// Closes the filter sidebar, so the rows and the button are reachable.
  Future<void> closeSidebar(WidgetTester tester) async {
    if (find.byKey(const Key('filter_sidebar')).evaluate().isNotEmpty) {
      // The drawer covers the screen while it is open: a tap beside it
      // closes it.
      await tester.tapAt(const Offset(20, 300));
      await drainRealAsync(tester);
    }
  }

  /// The ids the Next list holds, once it has answered.
  ///
  /// The list is read in the real async zone, where its drift watch can run.
  Future<Set<String>> nextIds(WidgetTester tester) async {
    final ids = await tester.runAsync(() async {
      final container = app.container!;
      final subscription = container.listen(nextProvider, (_, _) {});
      try {
        final rows = await container.read(nextProvider.future);
        return {for (final todo in rows) todo.id};
      } finally {
        subscription.close();
      }
    });
    return ids ?? const <String>{};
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

  testWidgets('a Next Outcome outside its time context is narrowed by a Label '
      'too', (tester) async {
    try {
      final home = await addToPlanLabel(db, 'home');
      // Both are on Next, but their current Action's time does not open
      // before the session's day, so the search offers them under
      // "Not in Up Next" instead of on the Next rows.
      await insertAddToPlanOutcome(db, id: 'invoice',
          title: 'Chase the invoice', label: 'home');
      await insertAddToPlanOutcome(db, id: 'quote',
          title: 'Chase the quote', label: 'shop');
      for (final id in ['invoice', 'quote']) {
        final actionId = (await db.actionDao.getCurrentAction(id))!.id;
        await db.actionDao.setTimeContext(
            actionId, TimeContext.create(fromDate: DateTime(2026, 11, 20)));
      }
      await app.open(tester);

      // The search finds both, and they are in the off-Next group.
      await tester.enterText(find.byKey(const Key('add_to_plan_search')),
          'chase');
      await tester.pump();
      expect(find.text('Not in Up Next'), findsOneWidget);
      expect(_row('invoice'), findsOneWidget);
      expect(_row('quote'), findsOneWidget);

      await selectLabel(tester, home);

      // The Label narrows these rows too: they come from the same filtered
      // pool as the Next rows.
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

  testWidgets('two Labels selected show only the Outcome carrying both',
      (tester) async {
    try {
      final home = await addToPlanLabel(db, 'home');
      final shop = await addToPlanLabel(db, 'shop');
      await insertAddToPlanOutcome(db, id: 'both', labels: ['home', 'shop']);
      await insertAddToPlanOutcome(db, id: 'atHome', label: 'home');
      await insertAddToPlanOutcome(db, id: 'atShop', label: 'shop');
      await app.open(tester);

      expect(_row('both'), findsOneWidget);
      expect(_row('atHome'), findsOneWidget);
      expect(_row('atShop'), findsOneWidget);

      await tester.tap(find.byKey(appTitleBarFilterKey));
      await drainRealAsync(tester);
      await tester.tap(find.byKey(Key('tag_chip_$home')));
      await drainRealAsync(tester);
      await tester.tap(find.byKey(Key('tag_chip_$shop')));
      await drainRealAsync(tester);

      // An Outcome must carry every selected Label: only one does.
      expect(_row('both'), findsOneWidget);
      expect(_row('atHome'), findsNothing);
      expect(_row('atShop'), findsNothing);
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('a filter set on Next shows here', (tester) async {
    try {
      final home = await addToPlanLabel(db, 'home');
      await insertAddToPlanOutcome(db, id: 'plants', label: 'home');
      await insertAddToPlanOutcome(db, id: 'milk', label: 'shop');
      // The filter is set before the screen is pushed, the way another
      // screen sets it.
      await app.open(tester, before: (container) {
        container.read(tagFilterProvider.notifier).toggle(home);
      });

      // The funnel says a filter is on, and only the Outcome carrying the
      // Label is listed.
      expect(find.byIcon(Icons.filter_alt), findsOneWidget);
      expect(_row('plants'), findsOneWidget);
      expect(_row('milk'), findsNothing);

      // The strip names the Label, under the search field and above the
      // Select all box: directly above the rows the filter narrows.
      expect(_inStrip('@home'), findsOneWidget);
      final stripTop = tester.getTopLeft(_inStrip('@home')).dy;
      expect(
        stripTop,
        greaterThan(
          tester.getTopLeft(find.byKey(const Key('add_to_plan_search'))).dy,
        ),
        reason: 'the strip sits under the search field',
      );
      expect(
        stripTop,
        lessThan(
          tester
              .getTopLeft(find.byKey(const Key('add_to_plan_select_all')))
              .dy,
        ),
        reason: 'and above the rows it narrows',
      );

      // A tick survives the filter, and Clear all brings the hidden row back
      // without dropping it.
      await tester.tap(_row('plants'));
      await tester.pump();
      expect(_row('milk'), findsNothing);

      await tester.tap(find.byKey(const Key('active_filter_clear_all')));
      await drainRealAsync(tester);

      expect(_row('milk'), findsOneWidget,
          reason: 'the row the filter hid is back');
      expect(tester.widget<Checkbox>(_rowBox('plants')).value, isTrue,
          reason: 'and the tick the filter hid stays');
      expect(find.byKey(const Key('active_filter_clear_all')), findsNothing,
          reason: 'the strip is gone with the filter');
      expect(_inStrip('@home'), findsNothing);
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('a filter set here shows on Next', (tester) async {
    try {
      final home = await addToPlanLabel(db, 'home');
      await insertAddToPlanOutcome(db, id: 'plants', label: 'home');
      await insertAddToPlanOutcome(db, id: 'milk', label: 'shop');
      await app.open(tester);

      await selectLabel(tester, home);

      // The shared state holds the Label...
      expect(app.container!.read(tagFilterProvider), {home});

      // ...and the Next list reads it: only the Outcome carrying the Label
      // is on Next.
      final onNext = await nextIds(tester);
      expect(onNext, contains('plants'));
      expect(onNext, isNot(contains('milk')));
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('a tick a filter hides stays, and counts', (tester) async {
    // Seven hours into the day: an hour is left, so the note is up.
    final late2 = AddToPlanApp(db,
        now: addToPlanSessionStart.add(const Duration(hours: 7)));
    try {
      final home = await addToPlanLabel(db, 'home');
      await insertAddToPlanOutcome(db,
          id: 'a', title: 'Call the bank', label: 'home', timeEstimate: 60);
      await insertAddToPlanOutcome(db,
          id: 'b', title: 'Buy milk', timeEstimate: 30);
      await late2.open(tester);

      // Both Outcomes are ticked.
      await tester.tap(_row('a'));
      await tester.pump();
      await tester.tap(_row('b'));
      await tester.pump();
      expect(find.text('Add 2 anyway'), findsOneWidget);

      // The Label hides the Outcome without it, but the tick stays.
      await selectLabel(tester, home);
      await closeSidebar(tester);
      expect(_row('a'), findsOneWidget);
      expect(_row('b'), findsNothing);

      // The button counts both, and the note totals both: 60 and 30 minutes
      // on top of the Plan's own 10.
      expect(find.text('Add 2 anyway'), findsOneWidget);
      final note = find.byKey(const Key('add_to_plan_warning'));
      expect(note, findsOneWidget);
      expect(
        tester.widget<Text>(note).data,
        contains('Estimates total 1h 40m; 1h remain.'),
      );

      await tester.tap(find.byKey(const Key('add_to_plan_confirm')));
      await drainRealAsync(tester);

      // Both joined the Plan, the hidden one included.
      final tasks = await db.select(db.focusSessionTasks).get();
      expect(tasks.map((t) => t.taskId), containsAll(['a', 'b']));
    } finally {
      await late2.release(tester);
    }
  });
}
