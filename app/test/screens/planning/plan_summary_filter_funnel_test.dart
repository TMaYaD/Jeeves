/// Widget tests for the filter funnel on Daily Planning's "Build Today's
/// Plan" step (GitHub issue #1345).
///
/// The step that lists Up Next carries the title bar's pinned filter slot,
/// the filter sidebar that slot opens, and the active-filter strip under its
/// search field. The other steps of the wizard carry neither — the funnel
/// belongs to the one step whose lists the sidebar narrows.
///
/// The wizard is mounted through the real screen, so the test sees the
/// wiring the screen does, not a hand-built stand-in. The plan summary's
/// three lists are stubbed: the test is about the funnel and the strip, not
/// about the rows they list.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/habit_progress_provider.dart';
import 'package:jeeves/providers/outcome_filter_provider.dart';
import 'package:jeeves/providers/place_gate_provider.dart';
import 'package:jeeves/providers/tag_filter_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/providers/time_gate_provider.dart';
import 'package:jeeves/screens/planning/focus_session_planning_screen.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';
import 'package:jeeves/widgets/ceremony/wizard.dart';

import '../../helpers/settle.dart';
import '../../test_helpers.dart';
import '../../helpers/clarify_card.dart' show pinAllOnOneScreen;

/// The planning state stub: the wizard opens on the step the test names.
class _StubPlanningNotifier extends FocusSessionPlanningNotifier {
  _StubPlanningNotifier(this.step);

  final int step;

  @override
  FocusSessionPlanningState build() =>
      FocusSessionPlanningState(currentStep: step);

  @override
  Future<void> loadInboxSnapshot() async {}
}

Tag _tag(String id, String name) => Tag(
      id: id,
      name: name,
      type: 'context',
      userId: 'local',
    );

Widget _harness(
  GtdDatabase db, {
  required int step,
  List<Tag> tags = const [],
}) {
  return ProviderScope(
    overrides: [
      ...pinAllOnOneScreen,
      databaseProvider.overrideWithValue(db),
      // No session open: the wizard is what the test drives.
      activeSessionProvider.overrideWith((ref) => Stream.value(null)),
      focusSessionPlanningProvider
          .overrideWith(() => _StubPlanningNotifier(step)),
      // The intro's estimate counts read the database; the wizard opens on
      // the plan summary, so the counts are stubbed rather than read.
      focusSessionPlanningIntroCountsProvider
          .overrideWith((ref) async => (inboxCount: 0, reviewCount: 0)),
      // The plan summary's three lists: stubbed, so the test is about the
      // funnel and the strip rather than about the rows.
      nextForFocusSessionPlanningProvider
          .overrideWith((ref) => Stream.value(const <Todo>[])),
      focusSessionPlanningSelectedTasksProvider
          .overrideWith((ref) => Stream.value(const <Todo>[])),
      skippedNextForFocusSessionPlanningProvider
          .overrideWith((ref) => Stream.value(const <Todo>[])),
      // The Habits row watches live Drift streams; not what this test is
      // about, so they stay empty rather than leave a stream timer.
      activeHabitProgressProvider.overrideWithValue(const {}),
      habitsForTodayProvider.overrideWithValue(const {}),
      habitStackChainsProvider.overrideWithValue(const []),
      // When each Outcome's time opens, and where it can be done: both read
      // live Drift streams.
      timeGateProvider(TimeGateMode.plannedDay).overrideWithValue((
        notOpenOutcomeIds: const <String>{},
        opensLaterAt: const <String, DateTime>{},
      )),
      currentPlaceNamesProvider.overrideWithValue(const <String, String>{}),
      // The Labels the strip and the sidebar's cloud read.
      contextTagsProvider.overrideWith((ref) => Stream.value(tags)),
      contextTagsWithCountProvider.overrideWith(
        (ref) => Stream.value([
          for (final t in tags) TagWithCount(tag: t, count: 0),
        ]),
      ),
    ],
    child: const MaterialApp(home: FocusSessionPlanningScreen()),
  );
}

/// The screen's providers answer on the real event loop; the ritual's
/// snapshots only land there, so the frame is settled the way the planning
/// screens settle it.
Future<void> _settle(WidgetTester tester) => settleWithRealAsync(tester);

/// Unmounts the screen so the streaming providers behind the step cards
/// dispose — and their drift stream-close timers fire — before the test
/// framework's end-of-test pending-timer invariant check runs.
Future<void> _dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

ProviderContainer _containerOf(WidgetTester tester) => ProviderScope.containerOf(
      tester.element(find.byType(FocusSessionPlanningScreen)),
    );

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  late GtdDatabase db;

  setUp(() => db = GtdDatabase(NativeDatabase.memory()));
  tearDown(() async => db.close());

  testWidgets(
      'Build Today\'s Plan carries the filter funnel and the sidebar it '
      'opens; the other steps carry neither', (tester) async {
    await tester.pumpWidget(_harness(db, step: 5));
    await _settle(tester);

    // The pinned funnel is on the bar of the step that lists Up Next.
    expect(find.byKey(appTitleBarFilterKey), findsOneWidget);

    final wizard = tester.widget<Wizard>(find.byType(Wizard));
    final filters =
        wizard.steps.map((s) => s.filter != null).toList(growable: false);
    final drawers =
        wizard.steps.map((s) => s.endDrawer != null).toList(growable: false);

    expect(filters[5], isTrue, reason: 'Build Today\'s Plan carries it');
    expect(filters[4], isFalse, reason: 'Time Check carries no funnel');
    expect(filters[3], isFalse, reason: 'Energy Check carries no funnel');
    expect(filters[2], isFalse, reason: 'Review Tasks carries no funnel');
    expect(filters[1], isFalse, reason: 'Clarify Inbox carries no funnel');
    expect(filters[0], isFalse, reason: 'the intro carries no funnel');
    expect(drawers.where((has) => has).length, 1,
        reason: 'only the plan summary step opens the sidebar');
    expect(drawers[5], isTrue);

    await _dispose(tester);
  });

  testWidgets('the funnel is filled while a filter is set', (tester) async {
    await tester.pumpWidget(_harness(db, step: 5));
    await _settle(tester);

    expect(find.byTooltip('Filter'), findsOneWidget);
    expect(find.byTooltip('Filter (active)'), findsNothing);

    _containerOf(tester).read(energyFilterProvider.notifier).toggle('low');
    await _settle(tester);

    expect(find.byTooltip('Filter (active)'), findsOneWidget);

    await _dispose(tester);
  });

  testWidgets('the active-filter strip lists the filter under the search '
      'field', (tester) async {
    await tester.pumpWidget(_harness(
      db,
      step: 5,
      tags: [_tag('home', 'Home')],
    ));
    await _settle(tester);

    // No filter set yet: the strip renders nothing.
    expect(find.text('@Home'), findsNothing);

    _containerOf(tester).read(tagFilterProvider.notifier).toggle('home');
    await _settle(tester);

    expect(find.text('@Home'), findsOneWidget);

    // The strip sits under the search field, not above it.
    final searchTop = tester.getTopLeft(find.text('Search tasks')).dy;
    final stripTop = tester.getTopLeft(find.text('@Home')).dy;
    expect(stripTop, greaterThan(searchTop));

    await _dispose(tester);
  });

  testWidgets('the funnel opens the filter sidebar', (tester) async {
    await tester.pumpWidget(_harness(db, step: 5));
    await _settle(tester);

    expect(find.byKey(const Key('filter_sidebar')), findsNothing);

    await tester.tap(find.byKey(appTitleBarFilterKey));
    await _settle(tester);

    expect(find.byKey(const Key('filter_sidebar')), findsOneWidget);

    await _dispose(tester);
  });

  testWidgets('system back closes the open sidebar and keeps the step',
      (tester) async {
    await tester.pumpWidget(_harness(db, step: 5));
    await _settle(tester);

    await tester.tap(find.byKey(appTitleBarFilterKey));
    await _settle(tester);
    expect(find.byKey(const Key('filter_sidebar')), findsOneWidget);

    await tester.binding.handlePopRoute();
    await _settle(tester);

    expect(find.byKey(const Key('filter_sidebar')), findsNothing,
        reason: 'system back closes the open sidebar');
    expect(
      _containerOf(tester).read(focusSessionPlanningProvider).currentStep,
      5,
      reason: 'and the wizard stays on the step that opened it',
    );

    await _dispose(tester);
  });

  testWidgets('system back with the sidebar closed steps back as before',
      (tester) async {
    await tester.pumpWidget(_harness(db, step: 5));
    await _settle(tester);

    await tester.binding.handlePopRoute();
    await _settle(tester);

    expect(
      _containerOf(tester).read(focusSessionPlanningProvider).currentStep,
      4,
      reason: 'the ceremony\'s own Back still retreats the step',
    );

    await _dispose(tester);
  });
}
