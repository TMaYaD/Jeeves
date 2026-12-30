/// Screen tests for the Weekly Review duration-estimate intro (#486).
///
/// The intro is step 0 of the wizard, excluded from the progress count. Its
/// estimate is `2 min × inbox Captures + 30 s × Outcomes` — no flat add —
/// rounded up to the nearest 5 and floored at 5, sourced from the navs the
/// mount preloads via loadAllSnapshots.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/ceremony_sitting_pace.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_settings_provider.dart';
import 'package:jeeves/providers/periodic_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/screens/periodic_review/periodic_review_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';

import '../../helpers/periodic_review_test_helpers.dart';
import '../../helpers/settle.dart';
import '../../test_helpers.dart';
import '../../helpers/clarify_card.dart' show pinAllOnOneScreen;

/// Seeds [count] sittings that each handled 5 Outcomes in 5 seconds, as a
/// device that has already learned the user's pace would have.
Future<void> _seedFastOutcomeSittings(WidgetTester tester, int count) async {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(PeriodicReviewScreen)),
  );
  final prefs = container.read(syncedPreferencesProvider.notifier);
  for (var index = 0; index < count; index++) {
    await prefs.set(
      ceremonySittingPaceKey('sitting-$index'),
      {
        'ceremony': 'weekly_review',
        'completed_at':
            DateTime.utc(2026, 1, 1 + index).toIso8601String(),
        'capture_count': 0,
        'capture_foreground_ms': 0,
        'outcome_count': 5,
        'outcome_foreground_ms': 5 * 5000,
      },
    );
  }
}

/// Seeds [count] sittings that each clarified 5 Captures at 6 minutes each,
/// as a device that has learned a slow pace would have.
Future<void> _seedSlowCaptureSittings(WidgetTester tester, int count) async {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(PeriodicReviewScreen)),
  );
  final prefs = container.read(syncedPreferencesProvider.notifier);
  for (var index = 0; index < count; index++) {
    await prefs.set(
      ceremonySittingPaceKey('sitting-$index'),
      {
        'ceremony': 'weekly_review',
        'completed_at':
            DateTime.utc(2026, 1, 1 + index).toIso8601String(),
        'capture_count': 5,
        'capture_foreground_ms': 5 * 6 * 60 * 1000,
        'outcome_count': 0,
        'outcome_foreground_ms': 0,
      },
    );
  }
}

Future<void> _setSprintMinutes(WidgetTester tester, int minutes) async {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(PeriodicReviewScreen)),
  );
  await container
      .read(focusSettingsProvider.notifier)
      .setSprintDurationMinutes(minutes);
  await _settle(tester);
}

/// Seeds [count] Next Outcomes; at the default cost 2 of them make a minute.
Future<void> _insertNextOutcomes(GtdDatabase db, int count) async {
  for (var index = 0; index < count; index++) {
    await _insertOutcome(db, 'n$index', 'next');
  }
}

bool _isSelected(WidgetTester tester, String label) => tester
    .widget<ClarifyEstimateChip>(
        find.widgetWithText(ClarifyEstimateChip, label))
    .selected;

Future<void> _tapAndSettle(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.runAsync(() async {
    await tester.tap(finder);
    await pumpEventQueue();
  });
  await _settle(tester);
}

Future<void> _insertOutcome(GtdDatabase db, String id, String intent) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Outcome $id'),
        userId: const Value('local'),
        intent: Value(intent),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
}

Future<void> _insertInbox(GtdDatabase db, String id) async {
  final now = DateTime.now();
  await db.captureDao.insertCapture(CapturesCompanion(
    id: Value(id),
    title: Value('Inbox $id'),
    userId: const Value('local'),
    createdAt: Value(now),
    updatedAt: Value(now),
  ));
}

Widget _screen(GtdDatabase db) => ProviderScope(
      overrides: [
        ...pinAllOnOneScreen,
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(StubPeriodicReviewNotificationService()),
      ],
      child: const MaterialApp(home: PeriodicReviewScreen()),
    );

PeriodicReviewState _stateOf(WidgetTester tester) {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(PeriodicReviewScreen)),
  );
  return container.read(periodicReviewProvider);
}

Future<void> _settle(WidgetTester tester) => settleWithRealAsync(tester);

Future<void> _dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Weekly Review intro (#486)', () {
    late GtdDatabase db;
    setUp(() => db = GtdDatabase(NativeDatabase.memory()));
    tearDown(() async => db.close());

    testWidgets('opens on the intro with the neutral "Before we begin" title '
        'and no Skip', (tester) async {
      await _insertInbox(db, 'i1');
      await tester.pumpWidget(_screen(db));
      await _settle(tester);

      expect(_stateOf(tester).currentStep,
          PeriodicReviewNotifier.kStepIntro);
      expect(find.text('Before we begin'), findsOneWidget);
      expect(find.byKey(const Key('periodic_review_skip')), findsNothing);
      // Progress narration is suppressed on the intro (not a numbered step).
      expect(find.textContaining('Step 1 of 4'), findsNothing);

      await _dispose(tester);
    });

    testWidgets('estimate reflects what each item asks, no flat, '
        'rounded up to 5', (tester) async {
      // 3 inbox Captures, all other lists empty → raw 3×2 = 6 → rounds up to 10.
      await _insertInbox(db, 'i1');
      await _insertInbox(db, 'i2');
      await _insertInbox(db, 'i3');

      await tester.pumpWidget(_screen(db));
      await _settle(tester);

      expect(find.textContaining('about 10m'), findsOneWidget);

      await _dispose(tester);
    });

    testWidgets('the estimate uses the learned cost per Outcome',
        (tester) async {
      // 120 Outcomes at the default 30 seconds make an hour; at the learned
      // 5 seconds they make 10 minutes.
      for (var index = 0; index < 60; index++) {
        await _insertOutcome(db, 'n$index', 'next');
        await _insertOutcome(db, 'm$index', 'maybe');
      }

      await tester.pumpWidget(_screen(db));
      await _settle(tester);

      expect(find.textContaining('about 1h'), findsOneWidget);
      expect(find.text('20m'), findsOneWidget);

      await _seedFastOutcomeSittings(tester, 5);
      await _settle(tester);

      expect(find.textContaining('about 10m'), findsOneWidget);
      // The whole review now takes 10 minutes, so no session length is worth
      // offering: the offers follow the learned total.
      expect(find.text('20m'), findsNothing);

      await _dispose(tester);
    });

    testWidgets('offers 1, 2 and 3 Sprint lengths at the default Sprint',
        (tester) async {
      await _insertNextOutcomes(db, 240);
      await tester.pumpWidget(_screen(db));
      await _settle(tester);

      expect(find.text('20m'), findsOneWidget);
      expect(find.text('40m'), findsOneWidget);
      expect(find.text('1h'), findsOneWidget);
      expect(find.text('Everything (2h)'), findsOneWidget);
      expect(_isSelected(tester, 'Everything (2h)'), isTrue);

      await _dispose(tester);
    });

    testWidgets('the session lengths follow the Sprint length from Settings',
        (tester) async {
      await _insertNextOutcomes(db, 240);
      await tester.pumpWidget(_screen(db));
      await _settle(tester);
      await _setSprintMinutes(tester, 25);

      expect(find.text('25m'), findsOneWidget);
      expect(find.text('50m'), findsOneWidget);
      expect(find.text('1h 15m'), findsOneWidget);
      expect(find.text('20m'), findsNothing);

      await _dispose(tester);
    });

    testWidgets('a length not shorter than the full estimate is hidden',
        (tester) async {
      await _insertNextOutcomes(db, 120);
      await tester.pumpWidget(_screen(db));
      await _settle(tester);

      expect(find.text('20m'), findsOneWidget);
      expect(find.text('40m'), findsOneWidget);
      expect(find.widgetWithText(ClarifyEstimateChip, '1h'), findsNothing);

      await _dispose(tester);
    });

    testWidgets('the chosen number of Sprints survives a change of Sprint '
        'length', (tester) async {
      await _insertNextOutcomes(db, 240);
      await tester.pumpWidget(_screen(db));
      await _settle(tester);
      await _tapAndSettle(tester, find.text('40m'));
      expect(_isSelected(tester, '40m'), isTrue);

      await _setSprintMinutes(tester, 25);

      expect(_isSelected(tester, '50m'), isTrue);
      expect(_isSelected(tester, 'Everything (2h)'), isFalse);

      await _dispose(tester);
    });

    testWidgets('a chosen length that is no longer offered starts Everything',
        (tester) async {
      await _insertNextOutcomes(db, 240);
      await tester.pumpWidget(_screen(db));
      await _settle(tester);
      await _tapAndSettle(tester, find.text('1h'));
      await _setSprintMinutes(tester, 30);
      // At the learned 5 seconds the whole review takes 20 minutes.
      await _seedFastOutcomeSittings(tester, 5);
      await _settle(tester);
      expect(find.byType(ClarifyEstimateChip), findsNothing);

      await _tapAndSettle(
          tester, find.byKey(const Key('periodic_review_next_step')));

      expect(_stateOf(tester).isFinalSession, isTrue);

      await _dispose(tester);
    });

    testWidgets('a length too short for one Capture is hidden, and a chosen '
        'one starts Everything', (tester) async {
      for (var index = 0; index < 3; index++) {
        await _insertInbox(db, 'i$index');
      }
      await tester.pumpWidget(_screen(db));
      await _settle(tester);
      await _setSprintMinutes(tester, 5);
      // At the default 2 minutes per Capture a 5-minute session holds two.
      await _tapAndSettle(tester, find.text('5m'));
      await _seedSlowCaptureSittings(tester, 5);
      await _settle(tester);

      expect(find.text('5m'), findsNothing);
      expect(find.text('10m'), findsOneWidget);
      expect(find.text('15m'), findsOneWidget);
      expect(_isSelected(tester, 'Everything (20m)'), isTrue);

      await _tapAndSettle(
          tester, find.byKey(const Key('periodic_review_next_step')));

      expect(_stateOf(tester).isFinalSession, isTrue);

      await _dispose(tester);
    });

    testWidgets('no length is offered when none holds the only Capture',
        (tester) async {
      await _insertInbox(db, 'i1');
      await tester.pumpWidget(_screen(db));
      await _settle(tester);
      await _setSprintMinutes(tester, 5);
      await _seedSlowCaptureSittings(tester, 5);
      await _settle(tester);

      expect(find.byType(ClarifyEstimateChip), findsNothing);

      await _tapAndSettle(
          tester, find.byKey(const Key('periodic_review_next_step')));

      expect(_stateOf(tester).isFinalSession, isTrue);

      await _dispose(tester);
    });

    testWidgets('a slow Capture pace hides no length from a review without '
        'Captures', (tester) async {
      await _insertNextOutcomes(db, 60);
      await tester.pumpWidget(_screen(db));
      await _settle(tester);
      await _setSprintMinutes(tester, 5);
      await _seedSlowCaptureSittings(tester, 5);
      await _settle(tester);

      expect(find.text('5m'), findsOneWidget);
      expect(find.text('10m'), findsOneWidget);
      expect(find.text('15m'), findsOneWidget);

      await _dispose(tester);
    });

    testWidgets('all-zero shows the light-day floor "about 5m", '
        'never "0"', (tester) async {
      await tester.pumpWidget(_screen(db));
      await _settle(tester);

      expect(find.textContaining('about 5m'), findsOneWidget);
      expect(find.textContaining('minutes'), findsNothing);

      await _dispose(tester);
    });

    testWidgets('proceeding from the intro lands on Process Inbox (Step 1 of 4)',
        (tester) async {
      await _insertInbox(db, 'i1');
      await tester.pumpWidget(_screen(db));
      await _settle(tester);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(PeriodicReviewScreen)),
      );
      await container
          .read(periodicReviewProvider.notifier)
          .advanceStep();
      await tester.pumpAndSettle();

      expect(_stateOf(tester).currentStep,
          PeriodicReviewNotifier.kStepInbox);
      expect(find.text('Process Inbox'), findsOneWidget);
      expect(find.textContaining('Step 1 of 4'), findsOneWidget);

      await _dispose(tester);
    });
  });
}
