/// Widget tests for the Weekly Review's summary: the sitting's totals and
/// each step's kept, moved and skipped counts.
///
/// The summary is driven through the real screen and an in-memory database,
/// tapping the real buttons: the counts are what the sitting did, so the
/// only honest way to test them is to do the sitting.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/screens/periodic_review/periodic_review_screen.dart';
import 'package:jeeves/screens/periodic_review/steps/summary_step.dart';

import '../../helpers/settle.dart';
import '../../test_helpers.dart';
import '../../helpers/clarify_card.dart' show pinAllOnOneScreen;

const _userId = 'local';

/// The Person the Waiting For picker offers.
const _personId = 'p-trixy';

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;
  late GoRouter router;

  /// The wall clock the sitting reads. Moved by hand to simulate time
  /// passing; left alone, a sitting lasts no time at all.
  late DateTime now;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    now = DateTime.utc(2026, 6, 29, 9);
    container = ProviderContainer(
      overrides: [
        ...pinAllOnOneScreen,
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
        // A single-value stream: the picker would otherwise subscribe to a
        // live Drift watch, which hangs a widget test (docs/TESTING.md).
        personTagsProvider.overrideWith((ref) => Stream.value(const [
              Tag(
                  id: _personId,
                  name: 'Trixy',
                  type: 'person',
                  userId: _userId),
            ])),
      ],
    );
    await container.read(syncedPreferencesProvider.future);
    router = GoRouter(
      initialLocation: '/periodic-review',
      routes: [
        GoRoute(
          path: '/periodic-review',
          builder: (_, _) => const PeriodicReviewScreen(),
        ),
        GoRoute(
          path: '/inbox',
          builder: (_, _) => const Scaffold(body: Text('Home')),
        ),
      ],
    );
  });

  tearDown(() async {
    router.dispose();
    container.dispose();
    await db.close();
  });

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    await settleWithRealAsync(tester);
  }

  /// Taps a widget by key, letting the real event queue run so a database
  /// write behind the tap lands.
  Future<void> tapKey(WidgetTester tester, Key key) async {
    final finder = find.byKey(key);
    expect(finder, findsOneWidget);
    await tester.ensureVisible(finder);
    // The scroll into view lands on the next frame; the tap must wait for
    // it, or it lands where the widget used to be.
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(finder);
      await pumpEventQueue();
    });
    await settleWithRealAsync(tester);
  }

  /// Taps a widget by its text, letting the real event queue run.
  Future<void> tapText(WidgetTester tester, String text) async {
    final finder = find.text(text);
    expect(finder, findsOneWidget);
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(finder);
      await pumpEventQueue();
    });
    await settleWithRealAsync(tester);
  }

  /// Inserts [count] Outcomes on the list named by [intent].
  Future<void> seedOutcomes(int count, {String intent = 'next'}) async {
    for (var index = 0; index < count; index++) {
      await db.into(db.todos).insert(TodosCompanion(
        id: Value('outcome-$index'),
        title: Value('Outcome $index'),
        userId: const Value(_userId),
        intent: Value(intent),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
    }
  }

  /// Three Daily Plannings that each skip every id in [skipped], which is
  /// what makes an Outcome a Bypassed one.
  Future<void> passOver(Set<String> skipped) async {
    for (var index = 0; index < 3; index++) {
      final sessionId = await db.focusSessionDao.openSession(
        userId: _userId,
        taskIds: [],
        skippedTaskIds: skipped,
        now: now.add(Duration(hours: 2 * index + 1)),
      );
      await db.focusSessionDao.closeSession(
        sessionId: sessionId,
        now: now.add(Duration(hours: 2 * index + 2)),
      );
    }
  }

  /// Starts the sitting by tapping the intro's proceed button.
  Future<void> startReview(WidgetTester tester) =>
      tapKey(tester, const Key('periodic_review_next_step'));

  /// Walks to the Review Next step. Process Inbox and Waiting For hold
  /// nothing, so their footers offer the forward button straight away.
  Future<void> reachNextStep(WidgetTester tester) async {
    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapKey(tester, const Key('periodic_review_next_step'));
  }

  /// Walks to the Review Someday/Maybe step.
  Future<void> reachSomedayStep(WidgetTester tester) async {
    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapKey(tester, const Key('periodic_review_next_step'));
  }

  /// Applies one verdict per Outcome on the step now on screen.
  ///
  /// 'Skip' is the footer's affordance; every other verdict is a button on
  /// the card.
  Future<void> applyVerdicts(
    WidgetTester tester,
    List<String> verdicts,
  ) async {
    for (final verdict in verdicts) {
      if (verdict == 'Skip') {
        await tapKey(tester, const Key('periodic_review_skip'));
      } else {
        await tapText(tester, verdict);
      }
    }
  }

  /// The value shown on the summary row with [key].
  String rowValue(WidgetTester tester, String key) {
    final row = find.byKey(Key(key));
    expect(row, findsOneWidget);
    final texts = tester.widgetList<Text>(
        find.descendant(of: row, matching: find.byType(Text)));
    expect(texts, isNotEmpty);
    return texts.last.data!;
  }

  /// The summary's opening line.
  String sittingLine(WidgetTester tester) => tester
      .widget<Text>(find.byKey(const Key('review_summary_sitting_line')))
      .data!;

  testWidgets('a sitting where every Outcome was kept reads 15 kept',
      (tester) async {
    await seedOutcomes(15);
    await mount(tester);
    await startReview(tester);
    await reachNextStep(tester);
    await applyVerdicts(tester, List.filled(15, 'Still relevant'));
    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapKey(tester, const Key('periodic_review_next_step'));

    expect(
      reviewSummarySittingLines(itemCount: 15, durationLabel: '1m'),
      contains(sittingLine(tester)),
      reason: 'the opening line names the sitting\'s item count and its time',
    );
    expect(rowValue(tester, 'review_summary_next'), '15 kept');
    expect(
      find.byKey(const Key('review_summary_bypassed')),
      findsNothing,
      reason: 'a sitting with no Bypassed Outcome has no Bypassed row',
    );
  });

  testWidgets('a sitting with kept, moved and skipped Outcomes says so',
      (tester) async {
    await seedOutcomes(6);
    await mount(tester);
    await startReview(tester);
    await reachNextStep(tester);
    await applyVerdicts(
      tester,
      ['Still relevant', 'Still relevant', 'Still relevant', 'Done', 'Someday', 'Skip'],
    );
    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapKey(tester, const Key('periodic_review_next_step'));

    expect(rowValue(tester, 'review_summary_next'), '3 kept · 2 moved · 1 skipped');
  });

  testWidgets('an Outcome moved and then kept is back on Next and counts as kept',
      (tester) async {
    await seedOutcomes(1);
    await mount(tester);
    await startReview(tester);
    await reachNextStep(tester);

    // Move it, go back, and keep it: the move is undone.
    await tapText(tester, 'Someday');
    await tapKey(tester, const Key('periodic_review_back'));
    await tapText(tester, 'Still relevant');

    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapKey(tester, const Key('periodic_review_next_step'));

    expect(rowValue(tester, 'review_summary_next'), '1 kept');
    expect((await db.todoDao.getTodo('outcome-0'))?.intent, 'next');
  });

  testWidgets('an Outcome kept and then moved counts as moved',
      (tester) async {
    await seedOutcomes(1);
    await mount(tester);
    await startReview(tester);
    await reachNextStep(tester);

    await tapText(tester, 'Still relevant');
    await tapKey(tester, const Key('periodic_review_back'));
    await tapText(tester, 'Someday');

    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapKey(tester, const Key('periodic_review_next_step'));

    expect(rowValue(tester, 'review_summary_next'), '1 moved');
  });

  testWidgets('an Outcome kept, moved and kept again counts as kept',
      (tester) async {
    await seedOutcomes(1);
    await mount(tester);
    await startReview(tester);
    await reachNextStep(tester);

    await tapText(tester, 'Still relevant');
    await tapKey(tester, const Key('periodic_review_back'));
    await tapText(tester, 'Someday');
    await tapKey(tester, const Key('periodic_review_back'));
    await tapText(tester, 'Still relevant');

    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapKey(tester, const Key('periodic_review_next_step'));

    expect(rowValue(tester, 'review_summary_next'), '1 kept');
  });

  testWidgets('Waiting For on Next, then kept, stays counted as moved',
      (tester) async {
    // Waiting For adds a Person, which Keep does not take off again: the
    // Outcome is on Waiting For, not Next.
    await db.into(db.tags).insert(const TagsCompanion(
          id: Value(_personId),
          name: Value('Trixy'),
          type: Value('person'),
          userId: Value(_userId),
        ));
    await seedOutcomes(1);
    await mount(tester);
    await startReview(tester);
    await reachNextStep(tester);

    await tapText(tester, 'Waiting For');
    await tester.tap(find.widgetWithText(CheckboxListTile, 'Trixy'));
    await tester.pumpAndSettle();
    // The card's Done button has the same label; the picker's confirm is the
    // FilledButton.
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(FilledButton, 'Done'));
      await pumpEventQueue();
    });
    await settleWithRealAsync(tester);
    await tapKey(tester, const Key('periodic_review_back'));
    await tapText(tester, 'Still relevant');

    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapKey(tester, const Key('periodic_review_next_step'));

    expect(rowValue(tester, 'review_summary_next'), '1 moved');
    expect(await db.todoDao.getPersonTagIdsForTodo('outcome-0'), {_personId});
  });

  testWidgets('a session holding Bypassed Outcomes has a row for them',
      (tester) async {
    await seedOutcomes(2);
    await passOver({'outcome-0', 'outcome-1'});
    await mount(tester);
    await startReview(tester);

    // The Bypassed step follows Process Inbox.
    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapText(tester, 'Someday/Maybe');
    await tapText(tester, 'Someday/Maybe');
    // Every Outcome is decided: the footer offers the forward button.
    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapKey(tester, const Key('periodic_review_next_step'));
    await tapKey(tester, const Key('periodic_review_next_step'));

    expect(rowValue(tester, 'review_summary_bypassed'), '2 moved');
  });

  group('the sitting line reads the time taken', () {
    /// Runs a sitting that lasts [elapsed] and returns its opening line.
    Future<String> lineFor(WidgetTester tester, Duration elapsed) async {
      await seedOutcomes(1);
      await mount(tester);
      await startReview(tester);
      now = now.add(elapsed);
      await reachNextStep(tester);
      await applyVerdicts(tester, ['Still relevant']);
      await tapKey(tester, const Key('periodic_review_next_step'));
      await tapKey(tester, const Key('periodic_review_next_step'));
      return sittingLine(tester);
    }

    testWidgets('65 minutes reads 1h 5m', (tester) async {
      expect(
        await lineFor(tester, const Duration(minutes: 65)),
        contains('1h 5m'),
      );
    });

    testWidgets('28 minutes reads 28m', (tester) async {
      expect(
        await lineFor(tester, const Duration(minutes: 28)),
        contains('28m'),
      );
    });

    testWidgets('20 seconds reads 1m', (tester) async {
      expect(
        await lineFor(tester, const Duration(seconds: 20)),
        contains('1m'),
      );
    });
  });

  testWidgets('a three-count row lays out on a narrow screen',
      (tester) async {
    await seedOutcomes(3, intent: 'maybe');
    await mount(tester);
    await startReview(tester);
    await reachSomedayStep(tester);
    // The Someday/Maybe step names its Keep "Keep on Someday".
    await applyVerdicts(tester, ['Keep on Someday', 'Done', 'Skip']);
    await tapKey(tester, const Key('periodic_review_next_step'));

    expect(rowValue(tester, 'review_summary_someday'), '1 kept · 1 moved · 1 skipped');

    // Nothing overflowed on the way here; clear the record so what follows
    // is the summary's alone.
    expect(tester.takeException(), isNull);

    // Now a narrow screen at a large text scale. The summary is the only
    // thing on screen, so any overflow is the summary's.
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(rowValue(tester, 'review_summary_someday'), '1 kept · 1 moved · 1 skipped');
  });
}
