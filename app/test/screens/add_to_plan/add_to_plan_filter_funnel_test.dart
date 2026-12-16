/// Widget tests for the pinned filter funnel on "Add to Today's Plan"
/// (GitHub issue #1366).
///
/// The screen carries the title bar's pinned filter slot and the filter
/// sidebar that slot opens. The screen is mounted through the real router
/// over a real in-memory store, so the test sees the wiring the screen does
/// and not a hand-built stand-in.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/outcome_filter_provider.dart';
import 'package:jeeves/screens/add_to_plan/add_to_plan_screen.dart';
import 'package:jeeves/screens/focus_screen.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';

import '../../helpers/add_to_plan_harness.dart';
import '../../helpers/settle.dart';
import '../../test_helpers.dart';

/// The funnel's filled and outlined glyphs, as the bar renders them.
final _filterFilled = find.byIcon(Icons.filter_alt);
final _filterOutlined = find.byIcon(Icons.filter_alt_outlined);

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late AddToPlanApp app;

  setUp(() async {
    db = GtdDatabase(NativeDatabase.memory());
    await insertAddToPlanOutcome(db, id: 'a');
    await db.focusSessionDao.openSession(
        userId: addToPlanUserId,
        taskIds: ['a'],
        now: addToPlanSessionStart);
    app = AddToPlanApp(db);
  });

  tearDown(() async => db.close());

  testWidgets('the title bar carries the pinned filter, outlined while no '
      'filter is set', (tester) async {
    try {
      await app.open(tester);

      expect(find.byKey(appTitleBarFilterKey), findsOneWidget);
      expect(find.byTooltip('Filter'), findsOneWidget);
      expect(_filterOutlined, findsOneWidget);
      expect(_filterFilled, findsNothing);
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('the funnel opens the filter sidebar', (tester) async {
    try {
      await app.open(tester);

      expect(find.byKey(const Key('filter_sidebar')), findsNothing);

      await tester.tap(find.byKey(appTitleBarFilterKey));
      await drainRealAsync(tester);

      expect(find.byKey(const Key('filter_sidebar')), findsOneWidget);
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('the funnel is filled while a filter is set, and outlined '
      'again once it is cleared', (tester) async {
    try {
      await app.open(tester);

      await tester.tap(find.byKey(appTitleBarFilterKey));
      await drainRealAsync(tester);

      await tester.tap(find.byKey(const Key('energy_filter_low')));
      await drainRealAsync(tester);

      expect(app.container!.read(energyFilterProvider), contains('low'));
      expect(find.byTooltip('Filter (active)'), findsOneWidget);
      expect(_filterFilled, findsOneWidget);
      expect(_filterOutlined, findsNothing);

      await tester.tap(find.byKey(const Key('filter_sidebar_clear_all')));
      await drainRealAsync(tester);

      expect(app.container!.read(energyFilterProvider), isEmpty);
      expect(find.byTooltip('Filter'), findsOneWidget);
      expect(_filterOutlined, findsOneWidget);
      expect(_filterFilled, findsNothing);
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('system back closes the open sidebar and keeps the screen',
      (tester) async {
    try {
      await app.open(tester);

      await tester.tap(find.byKey(appTitleBarFilterKey));
      await drainRealAsync(tester);
      expect(find.byKey(const Key('filter_sidebar')), findsOneWidget);

      await tester.binding.handlePopRoute();
      await drainRealAsync(tester);

      expect(find.byKey(const Key('filter_sidebar')), findsNothing,
          reason: 'system back closes the open sidebar');
      expect(find.byType(AddToPlanScreen), findsOneWidget,
          reason: 'and the screen stays where it was');
    } finally {
      await app.release(tester);
    }
  });

  testWidgets('the leading back leaves the screen for Now', (tester) async {
    try {
      await app.open(tester);

      // The way out is the shared back glyph, and it says what it does.
      expect(find.byTooltip('Cancel'), findsOneWidget);

      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await drainRealAsync(tester);

      expect(find.byType(AddToPlanScreen), findsNothing);
      expect(find.byType(FocusScreen), findsOneWidget);
    } finally {
      await app.release(tester);
    }
  });
}
