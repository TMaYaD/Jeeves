/// Widget tests for [ClarifyStep] — the shared "Clarify Inbox" step body
/// used by both the Daily Planning Ritual and the Weekly Review.
///
/// These tests exercise the loading and completion branches of [ClarifyStep]
/// without needing a real database or Riverpod provider — the per-item branch
/// is covered by [ClarifyCard]'s own test suite. The test harness uses a
/// no-op provider scope so the widget can render without crashing, verifying:
///
/// 1. The loading branch (spinner) is shown while [nav] is not loaded.
/// 2. The empty-Inbox line is shown once [nav.isEmpty], and the last page
///    reports the snapshot's tally once [nav.isComplete].
/// 3. [onLoad] is called once on the first frame when the snapshot is not yet
///    loaded.
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/clarify_tally.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/utils/snapshot_nav.dart';
import 'package:jeeves/widgets/ceremony/clarify_step.dart';
import 'package:jeeves/widgets/clarify_retention.dart';
import 'package:jeeves/widgets/process_to_handlers.dart';

import '../../helpers/settle.dart';
import '../../test_helpers.dart';
import '../../helpers/clarify_card.dart' show pinAllOnOneScreen;

/// Minimal provider scope so the widget tree can build without crashing
/// on providers that ClarifyCard might read inside ProviderScope.
Widget _wrap(Widget child) => ProviderScope(
      child: MaterialApp(home: Scaffold(body: child)),
    );

void main() {
  setUpAll(configureSqliteForTests);

  group('ClarifyStep — loading branch', () {
    testWidgets('shows CircularProgressIndicator while nav is not loaded',
        (tester) async {
      await tester.pumpWidget(_wrap(ClarifyStep(
        nav: const SnapshotNav<String>(),
        routings: const {},
        onAfterRoute: (_) async {},
        onAdvance: () async {},
      )));
      // pump (not pumpAndSettle) — the default spinner is animated, so
      // pumpAndSettle would time out waiting for it to stop.
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Inbox is clear'), findsNothing);
    });

    testWidgets('calls onLoad once on the first unloaded frame', (tester) async {
      var loadCalls = 0;
      await tester.pumpWidget(_wrap(ClarifyStep(
        nav: const SnapshotNav<String>(),
        routings: const {},
        onAfterRoute: (_) async {},
        onAdvance: () async {},
        onLoad: () => loadCalls++,
      )));
      await tester.pump();

      expect(loadCalls, 1);
    });
  });

  group('ClarifyStep — completion branch', () {
    testWidgets('shows the empty-Inbox line when nav.isEmpty',
        (tester) async {
      final emptyNav = SnapshotNav<String>(items: [], index: 0);
      await tester.pumpWidget(_wrap(ClarifyStep(
        nav: emptyNav,
        routings: const {},
        onAfterRoute: (_) async {},
        onAdvance: () async {},
      )));
      await tester.pumpAndSettle();

      // Both ceremonies show the same empty-Inbox frame. The line stands
      // alone — there is nothing to count when the snapshot held no Captures.
      expect(find.text('Inbox is clear'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('a walked snapshot reports the tally and leaves no remaining '
        'line when nothing was set aside', (tester) async {
      final completeNav =
          SnapshotNav<String>(items: ['id1', 'id2', 'id3'], index: 3);
      await tester.pumpWidget(_wrap(ClarifyStep(
        nav: completeNav,
        routings: const {},
        onAfterRoute: (_) async {},
        onAdvance: () async {},
        tally: const ClarifyTally(clarifiedCount: 3, skippedCount: 0),
      )));
      await tester.pumpAndSettle();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        find.byKey(const Key('clarify_last_page_remaining')),
        findsNothing,
        reason: 'nothing was set aside, so there is nothing to reassure about',
      );
    });

    testWidgets('a walked snapshot reassures about the Captures set aside',
        (tester) async {
      final completeNav =
          SnapshotNav<String>(items: ['id1', 'id2', 'id3'], index: 3);
      await tester.pumpWidget(_wrap(ClarifyStep(
        nav: completeNav,
        routings: const {},
        onAfterRoute: (_) async {},
        onAdvance: () async {},
        tally: const ClarifyTally(clarifiedCount: 2, skippedCount: 1),
      )));
      await tester.pumpAndSettle();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        find.byKey(const Key('clarify_last_page_remaining')),
        findsOneWidget,
      );
    });

    testWidgets('a walked snapshot waits for the tally rather than guessing '
        'one', (tester) async {
      final completeNav = SnapshotNav<String>(items: ['id1'], index: 1);
      await tester.pumpWidget(_wrap(ClarifyStep(
        nav: completeNav,
        routings: const {},
        onAfterRoute: (_) async {},
        onAdvance: () async {},
      )));
      // pump (not pumpAndSettle) — the spinner is animated.
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('a tally that could not be read says so instead of spinning',
        (tester) async {
      final completeNav = SnapshotNav<String>(items: ['id1'], index: 1);
      await tester.pumpWidget(_wrap(ClarifyStep(
        nav: completeNav,
        routings: const {},
        onAfterRoute: (_) async {},
        onAdvance: () async {},
        tally: const ClarifyTally.unavailable(),
      )));
      await tester.pumpAndSettle();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      final unavailableLine =
          clarifyLastPageCopyLines(const ClarifyTally.unavailable()).single;
      expect(find.text(unavailableLine), findsOneWidget);
      expect(
        find.byKey(const Key('clarify_last_page_remaining')),
        findsNothing,
        reason: 'there is no count to reassure about',
      );
    });
  });

  // The wizard hosts the step body in a page view that does not scroll, so
  // the last page has to cope with the space it is given: too little and the
  // reassurance line would be clipped, too much and the copy must still sit
  // in the middle of the page rather than be crammed against the top.
  group('ClarifyStep — the last page fits the page it is given', () {
    testWidgets('the copy stays readable on a page too short for it',
        (tester) async {
      final completeNav =
          SnapshotNav<String>(items: ['id1', 'id2', 'id3'], index: 3);
      await tester.pumpWidget(_wrap(SizedBox(
        height: 100,
        child: ClarifyStep(
          nav: completeNav,
          routings: const {},
          onAfterRoute: (_) async {},
          onAdvance: () async {},
          tally: const ClarifyTally(clarifiedCount: 2, skippedCount: 1),
        ),
      )));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull,
          reason: 'the last page must not overflow the page it is given');
      expect(
        find.byKey(const Key('clarify_last_page_remaining')),
        findsOneWidget,
        reason: 'the reassurance line must survive a short page',
      );
    });

    testWidgets('the copy keeps to the middle of a roomy page', (tester) async {
      final completeNav =
          SnapshotNav<String>(items: ['id1', 'id2', 'id3'], index: 3);
      await tester.pumpWidget(_wrap(ClarifyStep(
        nav: completeNav,
        routings: const {},
        onAfterRoute: (_) async {},
        onAdvance: () async {},
        tally: const ClarifyTally(clarifiedCount: 2, skippedCount: 1),
      )));
      await tester.pumpAndSettle();

      // The default test page is 600 tall. A page that scrolls but packs its
      // copy against the top would put the reassurance line near the header
      // instead of in the middle of the page.
      expect(
        tester.getTopLeft(find.byKey(const Key('clarify_last_page_remaining')))
            .dy,
        greaterThan(150),
      );
    });
  });

  group('ClarifyStep — the last page copy', () {
    test('a seeded draw is stable', () {
      const tally = ClarifyTally(clarifiedCount: 2, skippedCount: 1);
      final first = clarifyLastPageLine(tally, clarifyLastPageDraw(seed: 7));
      final second = clarifyLastPageLine(tally, clarifyLastPageDraw(seed: 7));

      expect(first, second);
      expect(first, contains('2'));
      expect(first, contains('1'));
    });

    test('the remaining line is null when nothing was set aside', () {
      const tally = ClarifyTally(clarifiedCount: 3, skippedCount: 0);
      expect(clarifyLastPageRemainingLine(tally, 1), isNull);
    });

    test('the remaining line names the Captures that wait', () {
      const tally = ClarifyTally(clarifiedCount: 2, skippedCount: 3);
      final line = clarifyLastPageRemainingLine(tally, 1);
      expect(line, isNotNull);
      expect(line, contains('3'));
    });

    // A single Capture is the everyday case for Daily Planning, so every
    // wording of a count of one has to read in the singular. The pools are
    // walked whole, not sampled: a plural that hides in one entry of one pool
    // is still copy the user reads.
    group('a count of one reads in the singular', () {
      final oneClarified = <ClarifyTally>[
        const ClarifyTally(clarifiedCount: 1, skippedCount: 0),
        const ClarifyTally(clarifiedCount: 1, skippedCount: 1),
        const ClarifyTally(clarifiedCount: 1, skippedCount: 3),
      ];

      final oneSetAside = <ClarifyTally>[
        const ClarifyTally(clarifiedCount: 0, skippedCount: 1),
        const ClarifyTally(clarifiedCount: 1, skippedCount: 1),
        const ClarifyTally(clarifiedCount: 3, skippedCount: 1),
      ];

      test('no opening line calls one Capture a plural', () {
        for (final tally in oneClarified) {
          for (final line in clarifyLastPageCopyLines(tally)) {
            expect(line, isNot(contains('1 Captures')), reason: line);
            // The only noun an opening line can carry is the clarified
            // count's, so a plural word there would be that count.
            expect(line, isNot(contains('Captures')), reason: line);
          }
        }
      });

      test('no reassurance line calls one Capture a plural', () {
        for (final tally in oneSetAside) {
          for (final line in clarifyLastPageRemainingCopyLines(tally)) {
            expect(line, isNot(contains('1 Captures')), reason: line);
            // The reassurance line's only noun is the set-aside count's.
            expect(line, isNot(contains('Captures')), reason: line);
            expect(line, contains('Capture'), reason: line);
          }
        }
      });
    });

    test('a sitting whose Captures are all gone claims no count', () {
      final lines = clarifyLastPageCopyLines(
          const ClarifyTally(clarifiedCount: 0, skippedCount: 0));
      expect(lines, isNotEmpty);
      for (final line in lines) {
        expect(line, isNot(contains('0 Captures')), reason: line);
        expect(line, isNot(contains('clarified')), reason: line);
      }
    });

    test('a sitting that clarified nothing says so, rather than counting '
        'zero Captures', () {
      // Skip on the first Capture: nothing clarified, everything set aside.
      final lines = clarifyLastPageCopyLines(
          const ClarifyTally(clarifiedCount: 0, skippedCount: 3));
      expect(lines, isNotEmpty);
      for (final line in lines) {
        expect(line, isNot(contains('0 Captures')), reason: line);
        expect(line, contains('3'), reason: line);
      }
    });

    test('the all-done lines do not claim the Inbox is empty', () {
      final lines = clarifyLastPageCopyLines(
          const ClarifyTally(clarifiedCount: 3, skippedCount: 0));
      expect(lines, isNotEmpty);
      for (final line in lines) {
        expect(line, isNot(contains('stands empty')), reason: line);
        expect(line, isNot(contains('Inbox is clear')), reason: line);
        expect(line, isNot(contains('Nothing waits')), reason: line);
      }
    });

    test('the last page says so when the count could not be read', () {
      final lines =
          clarifyLastPageCopyLines(const ClarifyTally.unavailable());
      expect(lines, hasLength(1));
      expect(
        clarifyLastPageRemainingCopyLines(const ClarifyTally.unavailable()),
        isEmpty,
      );
    });
  });

  // The cursor-retreat path, which no card-level test reaches: ClarifyStep
  // keys each ClarifyCard by Capture id, so stepping back to the previous item
  // builds a *different* card and disposes the one that held the typing. A
  // retention store that looked healthy in every card test could still be dead
  // here.
  group('ClarifyStep \u2014 retention across the item cursor', () {
    late GtdDatabase db;

    setUp(() async {
      db = GtdDatabase(NativeDatabase.memory());
      for (final (id, title) in [('c1', 'Buy milk'), ('c2', 'Call Bob')]) {
        await db.captureDao.insertCapture(CapturesCompanion(
          id: Value(id),
          title: Value(title),
          captureSource: const Value('manual'),
          userId: const Value('local'),
          createdAt: Value(DateTime.now()),
          updatedAt: Value(DateTime.now()),
        ));
      }
    });
    tearDown(() async => db.close());

    /// The step at [index] of a two-item inbox snapshot.
    ///
    /// Every provider the inner card reads is fed a single-value stream:
    /// a real drift `watch()` leaves a pending timer behind and hangs
    /// `pumpAndSettle` (docs/TESTING.md).
    Widget stepAt(
      int index,
      ClarifyRetention retention, {
      Future<void> Function(ProcessAction)? onAfterRoute,
    }) =>
        ProviderScope(
          overrides: [
            ...pinAllOnOneScreen,
            databaseProvider.overrideWithValue(db),
            for (final id in ['c1', 'c2'])
              captureProvider(id).overrideWith(
                (_) => Stream.fromFuture(db.captureDao.getCapture(id)),
              ),
            for (final id in ['c1', 'c2'])
              captureTagHintsProvider(id)
                  .overrideWith((_) => Stream.value(const <Tag>[])),
            personTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
            contextTagsProvider
                .overrideWith((_) => Stream.value(const <Tag>[])),
            projectTagsProvider
                .overrideWith((_) => Stream.value(const <Tag>[])),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ClarifyStep(
                nav: SnapshotNav<String>(items: const ['c1', 'c2'],
                    index: index),
                routings: const {},
                onAfterRoute: onAfterRoute ?? (_) async {},
                onAdvance: () async {},
                retention: retention,
              ),
            ),
          ),
        );

    Future<void> pumpFrames(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    String titleText(WidgetTester tester) =>
        tester
            .widget<TextField>(find.byKey(const Key('clarify_title')))
            .controller
            ?.text ??
        '';

    testWidgets('typing on the first item survives advancing and retreating',
        (tester) async {
      final retention = ClarifyRetention();

      await tester.pumpWidget(stepAt(0, retention));
      await pumpFrames(tester);
      expect(titleText(tester), 'Buy milk');

      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Buy oat milk');
      await tester.pump();

      // Advance: a new ValueKey, so the first card is disposed outright.
      await tester.pumpWidget(stepAt(1, retention));
      await pumpFrames(tester);
      expect(titleText(tester), 'Call Bob',
          reason: 'the second item must render its own Capture, or the '
              'retreat below proves nothing');

      await tester.pumpWidget(stepAt(0, retention));
      await pumpFrames(tester);

      expect(titleText(tester), 'Buy oat milk');
      await drainRealAsync(tester);
      // …and the Capture itself is still untouched (ADR-0023).
      expect((await db.captureDao.getCapture('c1'))!.title, 'Buy milk');
    });

    testWidgets('each item keeps its own draft', (tester) async {
      final retention = ClarifyRetention();

      await tester.pumpWidget(stepAt(0, retention));
      await pumpFrames(tester);
      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Buy oat milk');
      await tester.pump();

      await tester.pumpWidget(stepAt(1, retention));
      await pumpFrames(tester);
      await tester.enterText(
          find.byKey(const Key('clarify_title')), 'Call Bob back');
      await tester.pump();

      await tester.pumpWidget(stepAt(0, retention));
      await pumpFrames(tester);
      expect(titleText(tester), 'Buy oat milk');

      await tester.pumpWidget(stepAt(1, retention));
      await pumpFrames(tester);
      expect(titleText(tester), 'Call Bob back');
    });

    testWidgets('the card offers Make it a Habit (#1065)', (tester) async {
      await tester.pumpWidget(stepAt(0, ClarifyRetention()));
      await pumpFrames(tester);

      for (var i = 0; i < 15 &&
          find.text('Make it a Habit').evaluate().isEmpty; i++) {
        await tester.drag(
            find.byType(Scrollable).first, const Offset(0, -200));
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(find.text('Make it a Habit'), findsOneWidget);
    });

    // The host half of #689. `InboxClarificationStep` records a routing and
    // advances the cursor from this hook, so what the hook says has to be
    // true of the database: before the dialog reached a Capture surface,
    // a route that wrote nothing would still have advanced the ceremony and
    // recorded `nextAction` for an item left sitting in the Inbox.
    group('the dialog-mediated route reaches the host exactly once', () {
      Future<void> tapInCard(WidgetTester tester, String label) async {
        for (var i = 0; i < 15 && find.text(label).evaluate().isEmpty; i++) {
          await tester.drag(
              find.byType(Scrollable).first, const Offset(0, -200));
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.text(label), findsOneWidget);
        await tester.ensureVisible(find.text(label));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.text(label));
        await tester.pump(const Duration(milliseconds: 50));
      }

      testWidgets('Save advances the cursor over a Capture that really left',
          (tester) async {
        final fired = <ProcessAction>[];
        await tester.pumpWidget(stepAt(0, ClarifyRetention(),
            onAfterRoute: (a) async => fired.add(a)));
        await pumpFrames(tester);

        await tapInCard(tester, 'Next Action');
        await pumpFrames(tester);
        await tapInCard(tester, 'Save');
        await pumpFrames(tester);

        // The routing write has to land before the hook fires, so the hook is
        // only counted once the real event queue has drained.
        await drainRealAsync(tester);
        // One hook, carrying the modifier — which `toRoutingKind()` collapses
        // onto `nextAction`, the destination that actually landed.
        expect(fired, [ProcessAction.nextActionDialog]);
        expect(fired.single.toRoutingKind(), RoutingKind.nextAction);
        // …and the row the record describes exists.
        final outcomeIds = await db.captureDao.outcomeIdsForCapture('c1');
        expect(outcomeIds, hasLength(1));
        expect((await db.todoDao.getTodo(outcomeIds.single))?.intent, 'next');
        expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);
      });

      testWidgets('Cancel neither advances nor records', (tester) async {
        final fired = <ProcessAction>[];
        await tester.pumpWidget(stepAt(0, ClarifyRetention(),
            onAfterRoute: (a) async => fired.add(a)));
        await pumpFrames(tester);

        await tapInCard(tester, 'Next Action');
        await pumpFrames(tester);
        await tapInCard(tester, 'Cancel');
        await pumpFrames(tester);

        await drainRealAsync(tester);
        expect(fired, isEmpty,
            reason: 'cancel leaves the item unresolved, so the '
                'ceremony must stay on it');
        expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);
        expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
      });
    });
  });
}
