/// Widget tests for the Daily Planning Ritual footer (#292).
///
/// The footer renders exactly one forward affordance at a time: a secondary
/// **Skip** while the step's item cursor still has items to consume, swapping
/// to a primary **Next step** once the cursor is spent (or the step has no
/// per-item cursor). These tests drive the real [FocusSessionPlanningNotifier]
/// against an in-memory [GtdDatabase] so the snapshot plumbing and step
/// rendering exercise the production path.
///
/// Both DPR and WR now share the same Skip↔Next-step threshold:
/// `!nav.isComplete`. On the last *real* item the footer still shows Skip;
/// Next step appears only once the cursor has moved past the end and the step
/// body shows its completion placeholder.
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/clarify_tally.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/screens/planning/focus_session_planning_screen.dart';

import '../../helpers/settle.dart';
import '../../support/planning_ceremony_test_helpers.dart';
import '../../test_helpers.dart';
import '../../helpers/clarify_card.dart' show pinAllOnOneScreen;

const _skipKey = Key('planning_skip');
const _nextKey = Key('planning_next_step');
const _slotKey = Key('planning_footer_slot');

/// A clarified, actionless task — surfaces in the needs-review snapshot.
Future<void> _insertNeedsReview(GtdDatabase db, String id) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Review $id'),
        userId: const Value('local'),
        createdAt: Value(now),
      ));
}

/// An Inbox item is a Capture with `clarified_at IS NULL` (ADR-0006).
Future<void> _insertInbox(GtdDatabase db, String id) async {
  final now = DateTime.now();
  await db.captureDao.insertCapture(CapturesCompanion(
    id: Value(id),
    title: Value('Inbox item $id'),
    userId: const Value('local'),
    createdAt: Value(now),
    updatedAt: Value(now),
  ));
}

Widget _screen(GtdDatabase db) => ProviderScope(
      overrides: [
        ...pinAllOnOneScreen,databaseProvider.overrideWithValue(db)],
      child: const MaterialApp(home: FocusSessionPlanningScreen()),
    );

FocusSessionPlanningState _stateOf(WidgetTester tester) {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(FocusSessionPlanningScreen)),
  );
  return container.read(focusSessionPlanningProvider);
}

/// The ritual loads its inbox snapshot through a drift watch-stream, which
/// only emits inside the real async zone. Drain that queue (no wall-clock
/// sleep) before settling the frame — see [settleWithRealAsync].
Future<void> _settle(WidgetTester tester) => settleWithRealAsync(tester);

/// Every performance now opens on the duration-estimate intro (#486, step 0).
/// These footer tests exercise the working steps, so cross from the intro into
/// Clarify Inbox (step 1) first.
///
/// Thin wrapper over the shared [advancePastIntro]: this file uses
/// `ProviderScope` (not `UncontrolledProviderScope`), so it has no standing
/// `container` variable at each call site — resolve one the same way
/// [_stateOf] does.
Future<void> _advancePastIntro(WidgetTester tester) => advancePastIntro(
      tester,
      ProviderScope.containerOf(
        tester.element(find.byType(FocusSessionPlanningScreen)),
      ),
    );

/// Unmounts the screen so the streaming providers behind the step cards
/// dispose — and their drift stream-close timers fire — before the test
/// framework's end-of-test pending-timer invariant check runs.
Future<void> _dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

/// The title in the open card's title field.
String _cardTitle(WidgetTester tester) =>
    tester
        .widget<TextField>(find.byKey(const Key('clarify_title')))
        .controller
        ?.text ??
    '';

/// Deletes the Capture with [id] while the user has it open.
///
/// The row goes straight, so the open card's watch sees it go.
Future<void> _deleteCapture(WidgetTester tester, GtdDatabase db, String id) async {
  await tester.runAsync(() async {
    await (db.delete(db.captures)..where((c) => c.id.equals(id))).go();
  });
  await drainRealAsync(tester);
}

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Daily Planning footer — Skip / Next step', () {
    late GtdDatabase db;

    setUp(() => db = GtdDatabase(NativeDatabase.memory()));
    tearDown(() async {
      await db.close();
    });

    testWidgets('Inbox step with items remaining shows Skip, not Next step',
        (tester) async {
      await _insertInbox(db, 'i1');
      await _insertInbox(db, 'i2');

      await tester.pumpWidget(_screen(db));
      await _settle(tester);
      await _advancePastIntro(tester);

      expect(_stateOf(tester).currentStep, 1);
      expect(find.byKey(_skipKey), findsOneWidget);
      expect(find.byKey(_nextKey), findsNothing);
      expect(
        tester.widget<OutlinedButton>(find.byKey(_skipKey)).onPressed,
        isNotNull,
      );

      await _dispose(tester);
    });

    testWidgets(
        'Inbox step shows Next step once the cursor passes the last item',
        (tester) async {
      await _insertInbox(db, 'only');

      await tester.pumpWidget(_screen(db));
      await _settle(tester);
      await _advancePastIntro(tester);

      // DPR threshold: on the last real item the footer still shows Skip.
      expect(find.byKey(_skipKey), findsOneWidget);

      await tester.tap(find.byKey(_skipKey));
      await drainRealAsync(tester);

      // Cursor is now past the end (isComplete) — footer swaps to Next step.
      expect(_stateOf(tester).inboxNav.isComplete, isTrue);
      expect(find.byKey(_nextKey), findsOneWidget);
      expect(find.byKey(_skipKey), findsNothing);
      expect(find.text('Next step'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byKey(_nextKey)).onPressed,
        isNotNull,
      );

      await _dispose(tester);
    });

    testWidgets('the header subtitle and the last page agree on the tally',
        (tester) async {
      await _insertInbox(db, 'i1');
      await _insertInbox(db, 'i2');

      await tester.pumpWidget(_screen(db));
      await _settle(tester);
      await _advancePastIntro(tester);

      // Skip sets the rest of the inbox aside: one tap, and the walk is over.
      await tester.tap(find.byKey(_skipKey));
      await drainRealAsync(tester);

      // The last page is showing, not a spinner waiting for the counts.
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(_stateOf(tester).inboxNav.isComplete, isTrue);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(FocusSessionPlanningScreen)),
      );
      final tally = container.read(planningInboxTallyProvider).asData!.value!;
      final expected = clarifyTallySubtitle(
        tally,
        snapshotLength: 2,
        onLastPage: true,
      );

      // The step's own header subtitle carries the same counts the last page
      // does — one tally, two surfaces, so they cannot disagree.
      final subtitles = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .whereType<String>()
          .where((d) => d.startsWith('Step 1 of'))
          .toList();
      expect(subtitles, isNotEmpty);
      expect(subtitles.first, endsWith(expected));

      await _dispose(tester);
    });

    testWidgets('Skip on the first of three Captures shows Next step at once',
        (tester) async {
      await _insertInbox(db, 'i1');
      await _insertInbox(db, 'i2');
      await _insertInbox(db, 'i3');

      await tester.pumpWidget(_screen(db));
      await _settle(tester);
      await _advancePastIntro(tester);

      expect(find.byKey(_skipKey), findsOneWidget);

      await tester.tap(find.byKey(_skipKey));
      await drainRealAsync(tester);

      // Skip sets the rest of the inbox aside: the walk is over, so the
      // footer offers Next step rather than another Skip.
      expect(_stateOf(tester).inboxNav.isComplete, isTrue);
      expect(find.byKey(_nextKey), findsOneWidget);
      expect(find.byKey(_skipKey), findsNothing);

      await _dispose(tester);
    });

    testWidgets('Review Tasks keeps its per-item Skip', (tester) async {
      await _insertInbox(db, 'i1');
      await _insertNeedsReview(db, 'r1');
      await _insertNeedsReview(db, 'r2');

      await tester.pumpWidget(_screen(db));
      await _settle(tester);
      await _advancePastIntro(tester);

      // Past the inbox, into Review Tasks.
      await tester.tap(find.byKey(_skipKey));
      await drainRealAsync(tester);
      await tester.tap(find.byKey(_nextKey));
      await drainRealAsync(tester);

      expect(_stateOf(tester).currentStep, 2);
      expect(_stateOf(tester).reviewNav.length, 2);
      expect(find.byKey(_skipKey), findsOneWidget);

      await tester.tap(find.byKey(_skipKey));
      await drainRealAsync(tester);

      // Review Tasks' Skip still advances one item — it does not end the step.
      expect(_stateOf(tester).reviewNav.index, 1);
      expect(_stateOf(tester).reviewNav.isComplete, isFalse);

      await _dispose(tester);
    });

    testWidgets('Clarify Inbox shows a disabled Next step while it is loading',
        (tester) async {
      await _insertInbox(db, 'i1');

      await tester.pumpWidget(_screen(db));
      await _settle(tester);

      // Cross from the intro into Clarify Inbox but pump a single frame only —
      // the inbox snapshot loads through a drift watch-stream that emits in
      // the real async zone, so it has not loaded yet and the footer shows a
      // disabled Next step (the sole loading state).
      final container = ProviderScope.containerOf(
        tester.element(find.byType(FocusSessionPlanningScreen)),
      );
      container.read(focusSessionPlanningProvider.notifier).goToStep(1);
      await tester.pump();

      expect(_stateOf(tester).currentStep, 1);
      expect(_stateOf(tester).inboxNav.isLoaded, isFalse);
      expect(find.byKey(_nextKey), findsOneWidget);
      expect(find.byKey(_skipKey), findsNothing);
      expect(
        tester.widget<FilledButton>(find.byKey(_nextKey)).onPressed,
        isNull,
      );

      await settleAcrossTransition(tester);
      await _dispose(tester);
    });

    testWidgets(
        'a step with no per-item cursor shows an enabled Next step',
        (tester) async {
      // Empty inbox stays on Step 0 — auto-advance off an empty inbox was
      // removed; empty steps now show an inline empty-state and let the user
      // click Next. hasMoreItems=false (length=0) + isLoaded=true → footer
      // shows an enabled Next step.
      await tester.pumpWidget(_screen(db));
      await _settle(tester);
      await _advancePastIntro(tester);

      expect(_stateOf(tester).currentStep, 1);
      expect(find.byKey(_nextKey), findsOneWidget);
      expect(find.byKey(_skipKey), findsNothing);
      expect(
        tester.widget<FilledButton>(find.byKey(_nextKey)).onPressed,
        isNotNull,
      );

      // Navigate directly to the Energy step (Step 3, no per-item cursor)
      // to verify it always shows an enabled Next step, never Skip.
      final container = ProviderScope.containerOf(
        tester.element(find.byType(FocusSessionPlanningScreen)),
      );
      container.read(focusSessionPlanningProvider.notifier).goToStep(3);
      await tester.pumpAndSettle();

      expect(_stateOf(tester).currentStep, 3);
      expect(find.byKey(_nextKey), findsOneWidget);
      expect(find.byKey(_skipKey), findsNothing);
      expect(
        tester.widget<FilledButton>(find.byKey(_nextKey)).onPressed,
        isNotNull,
      );

      // Crossing into the Time step (Step 4, also no per-item cursor) still
      // shows Next step — never Skip.
      await tester.tap(find.byKey(_nextKey));
      await tester.pumpAndSettle();

      expect(_stateOf(tester).currentStep, 4);
      expect(find.byKey(_nextKey), findsOneWidget);
      expect(find.byKey(_skipKey), findsNothing);

      await _dispose(tester);
    });

    testWidgets(
        'Next after Clarify always lands on Review Tasks — an empty '
        'needs-review snapshot renders its empty state instead of '
        'auto-skipping (issue #180, Gap 3)', (tester) async {
      await _insertInbox(db, 'only');

      await tester.pumpWidget(_screen(db));
      await _settle(tester);
      await _advancePastIntro(tester);

      await tester.tap(find.byKey(_skipKey));
      await drainRealAsync(tester);

      // Cross from Clarify Inbox into Review Tasks. Nothing needs review,
      // but the step still renders (CONTEXT.md § Wizard: no auto-skip).
      await tester.tap(find.byKey(_nextKey));
      await _settle(tester);

      expect(_stateOf(tester).currentStep, 2,
          reason: 'the wizard never lands beyond Review Tasks off one tap');
      expect(find.text('Review Tasks'), findsOneWidget);
      expect(find.text('All tasks reviewed!'), findsOneWidget,
          reason: 'the empty snapshot shows the empty-state view');
      expect(
        tester.widget<FilledButton>(find.byKey(_nextKey)).onPressed,
        isNotNull,
        reason: 'the user advances by clicking Next',
      );

      // Clicking Next from the empty state reaches the Energy Check.
      await tester.tap(find.byKey(_nextKey));
      await _settle(tester);
      expect(_stateOf(tester).currentStep, 3);
      expect(find.text('Energy Check'), findsOneWidget);

      await _dispose(tester);
    });

    testWidgets(
        'a Capture deleted mid-sitting offers Continue to the next one, and '
        'the last one ends the walk',
        (tester) async {
      await _insertInbox(db, 'i1');
      await _insertInbox(db, 'i2');

      await tester.pumpWidget(_screen(db));
      await _settle(tester);
      await _advancePastIntro(tester);

      // The snapshot pins the order; read it rather than assume it.
      final items = _stateOf(tester).inboxNav.items!;
      expect(items.length, 2);

      // The Capture on screen is deleted while the user has it open.
      await _deleteCapture(tester, db, items[0]);
      expect(
        find.byKey(const Key('clarify_subject_missing')),
        findsOneWidget,
        reason: 'the Capture on screen is gone from the Inbox',
      );

      await tester.tap(find.byKey(const Key('clarify_missing_continue')));
      await drainRealAsync(tester);

      // One Capture forward, and no routing recorded: Continue is a way on,
      // not a verdict.
      expect(_stateOf(tester).inboxNav.index, 1);
      expect(_stateOf(tester).inboxRoutings, isEmpty);
      expect(_cardTitle(tester), 'Inbox item ${items[1]}');

      // The last Capture, deleted too: Continue carries the walk off the end.
      await _deleteCapture(tester, db, items[1]);
      expect(find.byKey(const Key('clarify_subject_missing')), findsOneWidget);

      await tester.tap(find.byKey(const Key('clarify_missing_continue')));
      await drainRealAsync(tester);

      expect(_stateOf(tester).inboxNav.isComplete, isTrue);
      expect(find.byKey(_nextKey), findsOneWidget);

      await _dispose(tester);
    });

    testWidgets('the footer slot keeps a fixed footprint across the swap',
        (tester) async {
      await _insertInbox(db, 'only');

      await tester.pumpWidget(_screen(db));
      await _settle(tester);
      await _advancePastIntro(tester);

      // Skip is showing.
      final skipSlotSize = tester.getSize(find.byKey(_slotKey));

      await tester.tap(find.byKey(_skipKey));
      await drainRealAsync(tester);

      // Next step is showing — the OutlinedButton ↔ FilledButton swap must not
      // change the slot's size.
      final nextSlotSize = tester.getSize(find.byKey(_slotKey));
      expect(nextSlotSize, skipSlotSize);

      await _dispose(tester);
    });
  });
}
