import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/database/gtd_database.dart' show Todo;
import 'package:jeeves/providers/focus_session_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/providers/nudge_provider.dart';
import 'package:jeeves/providers/nudge_triggers.dart';
import 'package:jeeves/providers/system_trust_provider.dart';
import 'package:jeeves/providers/vacation_provider.dart';
import 'package:jeeves/widgets/nudge_banner.dart';

class _RecordingNudgeActions extends NudgeActions {
  // Use the super-parameter shorthand to forward the positional Ref to
  // NudgeActions(this._ref). The `use_super_parameters` lint enforces this
  // form; an earlier CodeRabbit review flagged it as unsound, but that
  // claim was incorrect — Dart binds super.ref to the matching positional
  // super parameter by position, and CI proves the form works.
  _RecordingNudgeActions(super.ref, {required this.onDismiss});
  final void Function(RitualId) onDismiss;

  @override
  Future<void> dismiss(RitualId ritual, {DateTime? at}) async =>
      onDismiss(ritual);
}

GoRouter _router() => GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: NudgeBanner()),
        ),
        GoRoute(
          path: '/focus-session-planning',
          builder: (_, _) => const Scaffold(body: Text('planning')),
        ),
        GoRoute(
          path: '/shutdown',
          builder: (_, _) => const Scaffold(body: Text('shutdown')),
        ),
        GoRoute(
          path: '/periodic-review',
          builder: (_, _) => const Scaffold(body: Text('review')),
        ),
      ],
    );

void main() {
  group('NudgeBanner', () {
    testWidgets('renders nothing when the queue is empty', (tester) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          inboxTooFullProvider.overrideWith((ref) => false),
          // No Outcome in Focus: the live Sprint timer would reach a real store.
          liveFocusOutcomeIdProvider.overrideWith((ref) => null),
          // Daily Planning's and Evening Shutdown's Unfinished Trigger reads the
          // live session stream, which hangs a widget test (docs/TESTING.md);
          // its own behaviour is covered in unfinished_ceremony_*_test.dart.
          unfinishedCeremonyTriggerProvider
              .overrideWith((ref, r) => TriggerState.idle),
          nudgeQueueProvider.overrideWith((ref) => const <RitualId>[]),
          nudgeBannerEnabledProvider.overrideWith((ref, r) => true),
        ],
        child: MaterialApp.router(routerConfig: _router()),
      ));
      await tester.pump();
      expect(find.byKey(const Key('planning_banner_visible')), findsNothing);
      expect(find.byKey(const Key('shutdown_banner_visible')), findsNothing);
      expect(
        find.byKey(const Key('periodic_review_banner_visible')),
        findsNothing,
      );
    });

    testWidgets('renders the queue head when its banner is enabled',
        (tester) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          inboxTooFullProvider.overrideWith((ref) => false),
          // No Outcome in Focus: the live Sprint timer would reach a real store.
          liveFocusOutcomeIdProvider.overrideWith((ref) => null),
          // Daily Planning's and Evening Shutdown's Unfinished Trigger reads the
          // live session stream, which hangs a widget test (docs/TESTING.md);
          // its own behaviour is covered in unfinished_ceremony_*_test.dart.
          unfinishedCeremonyTriggerProvider
              .overrideWith((ref, r) => TriggerState.idle),
          nudgeQueueProvider.overrideWith(
            (ref) => const [RitualId.dailyPlanning, RitualId.eveningShutdown],
          ),
          nudgeBannerEnabledProvider.overrideWith((ref, r) => true),
        ],
        child: MaterialApp.router(routerConfig: _router()),
      ));
      await tester.pump();
      expect(find.byKey(const Key('planning_banner_visible')), findsOneWidget);
      expect(find.byKey(const Key('shutdown_banner_visible')), findsNothing);
    });

    testWidgets(
        'skips the head and renders the next visible Ritual whose banner is enabled',
        (tester) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          inboxTooFullProvider.overrideWith((ref) => false),
          // No Outcome in Focus: the live Sprint timer would reach a real store.
          liveFocusOutcomeIdProvider.overrideWith((ref) => null),
          // Daily Planning's and Evening Shutdown's Unfinished Trigger reads the
          // live session stream, which hangs a widget test (docs/TESTING.md);
          // its own behaviour is covered in unfinished_ceremony_*_test.dart.
          unfinishedCeremonyTriggerProvider
              .overrideWith((ref, r) => TriggerState.idle),
          nudgeQueueProvider.overrideWith(
            (ref) => const [RitualId.weeklyReview, RitualId.dailyPlanning],
          ),
          nudgeBannerEnabledProvider.overrideWith(
            (ref, r) => r != RitualId.weeklyReview,
          ),
        ],
        child: MaterialApp.router(routerConfig: _router()),
      ));
      await tester.pump();
      expect(
        find.byKey(const Key('periodic_review_banner_visible')),
        findsNothing,
      );
      expect(find.byKey(const Key('planning_banner_visible')), findsOneWidget);
    });

    testWidgets('a horizontal swipe calls NudgeActions.dismiss with the right Ritual',
        (tester) async {
      RitualId? dismissed;
      await tester.pumpWidget(ProviderScope(
        overrides: [
          inboxTooFullProvider.overrideWith((ref) => false),
          // No Outcome in Focus: the live Sprint timer would reach a real store.
          liveFocusOutcomeIdProvider.overrideWith((ref) => null),
          // Daily Planning's and Evening Shutdown's Unfinished Trigger reads the
          // live session stream, which hangs a widget test (docs/TESTING.md);
          // its own behaviour is covered in unfinished_ceremony_*_test.dart.
          unfinishedCeremonyTriggerProvider
              .overrideWith((ref, r) => TriggerState.idle),
          nudgeQueueProvider
              .overrideWith((ref) => const [RitualId.eveningShutdown]),
          nudgeBannerEnabledProvider.overrideWith((ref, r) => true),
          nudgeActionsProvider.overrideWith(
            (ref) => _RecordingNudgeActions(
              ref,
              onDismiss: (r) => dismissed = r,
            ),
          ),
        ],
        child: MaterialApp.router(routerConfig: _router()),
      ));
      await tester.pump();
      await tester.drag(
          find.byKey(const Key('shutdown_banner_visible')), const Offset(-200, 0));
      // The banner's pulse animation `repeat(reverse: true)` runs forever, so
      // `pumpAndSettle` never returns. One frame is enough to flush the drag.
      await tester.pump();
      expect(dismissed, RitualId.eveningShutdown);
    });

    testWidgets('Escape on the focused button dismisses without opening',
        (tester) async {
      RitualId? dismissed;
      await tester.pumpWidget(ProviderScope(
        overrides: [
          inboxTooFullProvider.overrideWith((ref) => false),
          // No Outcome in Focus: the live Sprint timer would reach a real store.
          liveFocusOutcomeIdProvider.overrideWith((ref) => null),
          // Daily Planning's and Evening Shutdown's Unfinished Trigger reads the
          // live session stream, which hangs a widget test (docs/TESTING.md);
          // its own behaviour is covered in unfinished_ceremony_*_test.dart.
          unfinishedCeremonyTriggerProvider
              .overrideWith((ref, r) => TriggerState.idle),
          nudgeQueueProvider
              .overrideWith((ref) => const [RitualId.dailyPlanning]),
          nudgeBannerEnabledProvider.overrideWith((ref, r) => true),
          nudgeActionsProvider.overrideWith(
            (ref) => _RecordingNudgeActions(
              ref,
              onDismiss: (r) => dismissed = r,
            ),
          ),
        ],
        child: MaterialApp.router(routerConfig: _router()),
      ));
      await tester.pump();
      // Tab moves focus onto the Banner's button.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(dismissed, RitualId.dailyPlanning);
      expect(find.text('planning'), findsNothing);
    });

    testWidgets('a short drag does not dismiss', (tester) async {
      RitualId? dismissed;
      await tester.pumpWidget(ProviderScope(
        overrides: [
          inboxTooFullProvider.overrideWith((ref) => false),
          // No Outcome in Focus: the live Sprint timer would reach a real store.
          liveFocusOutcomeIdProvider.overrideWith((ref) => null),
          // Daily Planning's and Evening Shutdown's Unfinished Trigger reads the
          // live session stream, which hangs a widget test (docs/TESTING.md);
          // its own behaviour is covered in unfinished_ceremony_*_test.dart.
          unfinishedCeremonyTriggerProvider
              .overrideWith((ref, r) => TriggerState.idle),
          nudgeQueueProvider
              .overrideWith((ref) => const [RitualId.dailyPlanning]),
          nudgeBannerEnabledProvider.overrideWith((ref, r) => true),
          nudgeActionsProvider.overrideWith(
            (ref) => _RecordingNudgeActions(
              ref,
              onDismiss: (r) => dismissed = r,
            ),
          ),
        ],
        child: MaterialApp.router(routerConfig: _router()),
      ));
      await tester.pump();
      await tester.drag(
          find.byKey(const Key('planning_banner_visible')), const Offset(20, 0));
      await tester.pump();
      expect(dismissed, isNull);
    });

    for (final ritual in RitualId.values) {
      testWidgets('${ritual.name} Banner has no ✕ and a 2px button',
          (tester) async {
        await tester.pumpWidget(ProviderScope(
          overrides: [
            inboxTooFullProvider.overrideWith((ref) => false),
            // No Outcome in Focus: the live Sprint timer would reach a real store.
            liveFocusOutcomeIdProvider.overrideWith((ref) => null),
          // Daily Planning's and Evening Shutdown's Unfinished Trigger reads the
          // live session stream, which hangs a widget test (docs/TESTING.md);
          // its own behaviour is covered in unfinished_ceremony_*_test.dart.
          unfinishedCeremonyTriggerProvider
              .overrideWith((ref, r) => TriggerState.idle),
            nudgeQueueProvider.overrideWith((ref) => [ritual]),
            nudgeBannerEnabledProvider.overrideWith((ref, r) => true),
            weeklyReviewDaysLateProvider.overrideWith((ref) => 0),
            unfinishedReviewTriggerProvider
                .overrideWith((ref) => TriggerState.idle),
          ],
          child: MaterialApp.router(routerConfig: _router()),
        ));
        await tester.pump();
        expect(find.byIcon(Icons.close), findsNothing);
        final button = tester
            .widgetList<Material>(find.descendant(
                of: find.byType(NudgeBanner), matching: find.byType(Material)))
            .where((m) => m.borderRadius == BorderRadius.circular(2));
        expect(button, hasLength(1));
      });
    }
  });

  group('Weekly Review copy', () {
    Future<void> pumpWeeklyReview(
      WidgetTester tester, {
      required int? daysLate,
      bool unfinished = false,
    }) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          inboxTooFullProvider.overrideWith((ref) => false),
          // No Outcome in Focus: the live Sprint timer would reach a real store.
          liveFocusOutcomeIdProvider.overrideWith((ref) => null),
          // Daily Planning's and Evening Shutdown's Unfinished Trigger reads the
          // live session stream, which hangs a widget test (docs/TESTING.md);
          // its own behaviour is covered in unfinished_ceremony_*_test.dart.
          unfinishedCeremonyTriggerProvider
              .overrideWith((ref, r) => TriggerState.idle),
            nudgeQueueProvider.overrideWith((ref) => const [RitualId.weeklyReview]),
          nudgeBannerEnabledProvider.overrideWith((ref, r) => true),
          weeklyReviewDaysLateProvider.overrideWith((ref) => daysLate),
          unfinishedReviewTriggerProvider.overrideWith((ref) => unfinished
              ? TriggerState(isFiring: true, firingSince: DateTime(2026, 5, 20))
              : TriggerState.idle),
        ],
        child: MaterialApp.router(routerConfig: _router()),
      ));
      await tester.pump();
    }

    test('first line carries the days late: words to nine, digits from ten', () {
      expect(weeklyReviewFirstLine(0), 'The Weekly Review is due, sir.');
      expect(weeklyReviewFirstLine(1), 'The Weekly Review, sir. A day late.');
      expect(
          weeklyReviewFirstLine(3), 'The Weekly Review, sir. Three days late.');
      expect(
          weeklyReviewFirstLine(5, seed: 1), 'Five days past the review, sir.');
      expect(weeklyReviewFirstLine(7, seed: 2), 'A week without a review, sir.');
      expect(
          weeklyReviewFirstLine(9), 'The Weekly Review, sir. Nine days late.');
      expect(weeklyReviewFirstLine(10), 'The Weekly Review, sir. 10 days late.');
      expect(weeklyReviewFirstLine(12, seed: 1),
          '12 days without a review, sir. I kept count.');
    });

    testWidgets('a due review shows the days late and a Bertie button',
        (tester) async {
      await pumpWeeklyReview(tester, daysLate: 3);
      expect(
          find.textContaining(RegExp(r'^(The Weekly Review, sir\. Three days late\.|Three days past the review, sir\.)$')),
          findsOneWidget);
      expect(find.text('Start Weekly Review'), findsNothing);
      expect(
          find.textContaining(RegExp(r'^(Right ho|Very good|At once|Indeed|Quite)')),
          findsOneWidget);
    });

    testWidgets('an unfinished review uses the continue wording',
        (tester) async {
      await pumpWeeklyReview(tester, daysLate: null, unfinished: true);
      expect(find.textContaining(_unfinishedFirstLine), findsOneWidget);
      expect(find.textContaining(_unfinishedButton), findsOneWidget);
    });

    testWidgets('unfinished wins over days late', (tester) async {
      await pumpWeeklyReview(tester, daysLate: 12, unfinished: true);
      expect(find.textContaining(_unfinishedFirstLine), findsOneWidget);
      expect(find.textContaining('12 days'), findsNothing);
    });

    testWidgets('only the content-state Trigger firing is not "late"',
        (tester) async {
      await pumpWeeklyReview(tester, daysLate: null);
      expect(find.textContaining('late.'), findsNothing);
      expect(find.textContaining('Unfinished'), findsNothing);
    });

    testWidgets('content-state Trigger shows one approved pair',
        (tester) async {
      await pumpWeeklyReview(tester, daysLate: null);
      final shownPairCount = kWeeklyReviewContentStateLinePair.where((pair) {
        return find.text(pair.$1).evaluate().isNotEmpty &&
            find.text(pair.$2).evaluate().isNotEmpty;
      }).length;
      expect(shownPairCount, 1);
      expect(kWeeklyReviewContentStateLinePair.length, 3);
    });
  });

  group('live Focus', () {
    Future<void> pump(WidgetTester tester) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          liveFocusOutcomeIdProvider.overrideWith((ref) => 'f1'),
          taskDetailTodoProvider.overrideWith(
            (ref, id) => Stream.value(Todo(
              id: id,
              title: 'Write the report',
              userId: 'local',
              createdAt: DateTime(2030),
              intent: 'next',
            )),
          ),
          // Everything it outranks is due.
          inboxTooFullProvider.overrideWith((ref) => true),
          unprocessedCaptureCountProvider.overrideWith((ref) => 51),
          nudgeQueueProvider
              .overrideWith((ref) => const [RitualId.weeklyReview]),
          nudgeBannerEnabledProvider.overrideWith((ref, r) => true),
          weeklyReviewDaysLateProvider.overrideWith((ref) => 3),
          unfinishedReviewTriggerProvider
              .overrideWith((ref) => TriggerState.idle),
        ],
        child: MaterialApp.router(routerConfig: _router()),
      ));
      await tester.pump();
      await tester.pump();
    }

    final banner = find.byKey(const Key('live_focus_banner_visible'));

    testWidgets('sits ahead of Inbox too full and the Weekly Review',
        (tester) async {
      await pump(tester);
      expect(banner, findsOneWidget);
      expect(find.byKey(const Key('inbox_too_full_banner_visible')),
          findsNothing);
      expect(find.byKey(const Key('periodic_review_banner_visible')),
          findsNothing);
    });

    testWidgets('names the Outcome in Focus and has no ✕', (tester) async {
      await pump(tester);
      expect(find.text('Still in Focus, sir.'), findsOneWidget);
      expect(find.text('Write the report'), findsOneWidget);
      expect(find.text('Back to it  →'), findsOneWidget);
      expect(find.byIcon(Icons.close), findsNothing);
    });

    testWidgets('a swipe does not dismiss it', (tester) async {
      await pump(tester);
      await tester.drag(banner, const Offset(-300, 0));
      await tester.pump();
      expect(banner, findsOneWidget);
    });
  });

  group('Inbox too full', () {
    Future<void> pump(WidgetTester tester, {int count = 51}) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          inboxTooFullProvider.overrideWith((ref) => count > 50),
          // No Vacation: this group is about the Banner's order, not its
          // silence.
          onVacationProvider.overrideWith((ref) => false),
          // No Outcome in Focus: the live Sprint timer would reach a real store.
          liveFocusOutcomeIdProvider.overrideWith((ref) => null),
          unprocessedCaptureCountProvider.overrideWith((ref) => count),
          nudgeQueueProvider
              .overrideWith((ref) => const [RitualId.weeklyReview]),
          nudgeBannerEnabledProvider.overrideWith((ref, r) => true),
          weeklyReviewDaysLateProvider.overrideWith((ref) => 3),
          unfinishedReviewTriggerProvider
              .overrideWith((ref) => TriggerState.idle),
        ],
        child: MaterialApp.router(routerConfig: _router()),
      ));
      await tester.pump();
    }

    final banner = find.byKey(const Key('inbox_too_full_banner_visible'));

    testWidgets('sits ahead of a due Weekly Review', (tester) async {
      await pump(tester);
      expect(banner, findsOneWidget);
      expect(find.byKey(const Key('periodic_review_banner_visible')),
          findsNothing);
    });

    testWidgets('states the Capture count and never names the limit', (tester) async {
      await pump(tester, count: 73);
      final text = tester
          .widgetList<Text>(find.descendant(
              of: banner, matching: find.byType(Text)))
          .map((t) => t.data)
          .join(' ');
      expect(text, contains('73'));
      expect(text, isNot(contains('50')));
    });

    testWidgets('is untinted: white, no ✕, no pulse', (tester) async {
      await pump(tester);
      expect(find.byIcon(Icons.close), findsNothing);
      final decorated = tester.widget<Container>(find
          .descendant(of: banner, matching: find.byType(Container))
          .first);
      expect((decorated.decoration as BoxDecoration).color, Colors.white);
      // Nothing animates, so the frame settles.
      await tester.pumpAndSettle();
    });

    testWidgets('a swipe does nothing', (tester) async {
      await pump(tester);
      await tester.drag(banner, const Offset(-300, 0));
      await tester.pump();
      expect(banner, findsOneWidget);
    });

    testWidgets('is gone at 50 Captures, and the Weekly Review shows',
        (tester) async {
      await pump(tester, count: 50);
      expect(banner, findsNothing);
      expect(find.byKey(const Key('periodic_review_banner_visible')),
          findsOneWidget);
    });
  });
}

final _unfinishedFirstLine = RegExp(
    r'^(The Weekly Review, sir\. Unfinished\.|We left the review half done, sir\.|Half a review, sir\.)$');
final _unfinishedButton = RegExp(r'^(Push on|Carry on|On we go)');
