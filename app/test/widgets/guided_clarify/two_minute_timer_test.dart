import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/action_draft.dart';
import 'package:jeeves/models/follow_up_change.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/models/sublist_choice.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/services/clarification_service.dart';
import 'package:jeeves/widgets/clarify_retention.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify_flow.dart';
import 'package:jeeves/widgets/guided_clarify/guided_host_footer.dart';
import 'package:jeeves/widgets/guided_clarify/guided_question_back.dart';
import 'package:jeeves/widgets/guided_clarify/guided_two_minute_timer.dart';
import 'package:jeeves/widgets/process_to_handlers.dart' show ProcessAction;

import '../../test_helpers.dart';

/// The answers that earn the two-minute offer, sitting on S9.
const _offerState = GuidedClarifyState(
  answers: GuidedClarifyAnswers(
    outcome: 'Insurance renewed',
    nextAction: 'Call the broker',
    who: GuidedWho.me,
    when: GuidedWhen.now,
    estimateMinutes: 2,
    energyLevel: 'low',
  ),
  visited: [
    GuidedQuestion.somethingToDo,
    GuidedQuestion.outcome,
    GuidedQuestion.who,
    GuidedQuestion.rightNow,
    GuidedQuestion.estimates,
  ],
);

/// The same answers, asking for more energy than the day has, with the
/// offer on show.
const _costlyOfferState = GuidedClarifyState(
  answers: GuidedClarifyAnswers(
    outcome: 'Insurance renewed',
    nextAction: 'Call the broker',
    who: GuidedWho.me,
    when: GuidedWhen.now,
    estimateMinutes: 2,
    energyLevel: 'high',
  ),
  visited: [
    GuidedQuestion.somethingToDo,
    GuidedQuestion.outcome,
    GuidedQuestion.who,
    GuidedQuestion.rightNow,
    GuidedQuestion.estimates,
    GuidedQuestion.twoMinuteOffer,
  ],
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ClarifyRetention retention;
  late DateTime now;
  late List<ProcessAction> actions;

  setUp(() {
    db = GtdDatabase(NativeDatabase.memory());
    retention = ClarifyRetention();
    now = DateTime(2026, 12, 17, 12);
    actions = <ProcessAction>[];
  });
  tearDown(() => db.close());

  /// A Capture in the store.
  Future<void> seedCapture(String id, String title) async {
    final ts = DateTime.now();
    await db.captureDao.insertCapture(
      CapturesCompanion(
        id: Value(id),
        title: Value(title),
        captureSource: const Value('manual'),
        userId: const Value('local'),
        createdAt: Value(ts),
        updatedAt: Value(ts),
      ),
    );
  }

  /// A host with the guided flow above its footer, as the three footed hosts
  /// have it: the flow and the footer are siblings, so a flow that mounts
  /// cannot notify the footer while the tree is being built.
  ///
  /// The Capture is swapped through [captureId], as a host moves to the next
  /// Capture.
  Future<ProviderContainer> mountHost(
    WidgetTester tester,
    ValueNotifier<String> captureId,
  ) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: ValueListenableBuilder<String>(
                    valueListenable: captureId,
                    builder: (context, id, _) => GuidedClarify(
                      key: ValueKey(id),
                      captureId: id,
                      retention: retention,
                      filedDuration: const Duration(seconds: 5),
                      onAfterRoute: (action) async => actions.add(action),
                    ),
                  ),
                ),
                const SizedBox(
                  height: 60,
                  child: GuidedHostFooter(child: Text('HOST FOOTER')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    return container;
  }

  /// Mounts the flow on S9, with the answers that earn the two-minute offer.
  Future<ProviderContainer> mountAtEstimates(
    WidgetTester tester, {
    String? dayEnergy,
    GuidedClarifyState? state,
    ClarificationService? service,
  }) async {
    await seedCapture('c1', 'buy insurance');
    retention.stashGuided('c1', state ?? _offerState);
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    // Disposed after the test, not with the tree: drift's streams leave a
    // timer behind that the framework would otherwise flag.
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
        if (service != null)
          clarificationServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: GuidedClarify(
              captureId: 'c1',
              retention: retention,
              filedDuration: const Duration(seconds: 5),
              onAfterRoute: (action) async => actions.add(action),
              dayEnergy: dayEnergy,
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    return container;
  }

  /// S9 Continue, then the offer's "Start the timer".
  Future<void> startTimer(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_two_minute_start')));
    await tester.pump();
  }

  testWidgets('the clock starts at two minutes and counts down',
      (tester) async {
    await mountAtEstimates(tester);
    await startTimer(tester);
    expect(find.text('“Call the broker”'), findsOneWidget);
    expect(find.text('02:00'), findsOneWidget);
    now = now.add(const Duration(seconds: 30));
    await tester.pump(const Duration(seconds: 30));
    expect(find.text('01:30'), findsOneWidget);
  });

  testWidgets('the extra minute replaces the quoted step', (tester) async {
    await mountAtEstimates(tester);
    await startTimer(tester);
    now = now.add(const Duration(seconds: 120));
    await tester.pump(const Duration(seconds: 120));
    expect(
      find.text('Two minutes are up. One more to finish.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('guided_two_minute_step')), findsNothing);
    expect(find.text('00:00'), findsOneWidget);
  });

  testWidgets('the time up shows its line and the clock stops',
      (tester) async {
    await mountAtEstimates(tester);
    await startTimer(tester);
    now = now.add(const Duration(seconds: 180));
    await tester.pump(const Duration(seconds: 180));
    expect(find.byKey(const Key('guided_two_minute_time_up')), findsOneWidget);
    expect(find.text('01:00'), findsOneWidget);
    // The quoted step comes back for the time up.
    expect(find.byKey(const Key('guided_two_minute_step')), findsOneWidget);
    // Another minute changes nothing: the clock has stopped.
    now = now.add(const Duration(minutes: 2));
    await tester.pump(const Duration(minutes: 2));
    expect(find.text('01:00'), findsOneWidget);
  });

  testWidgets('the time-up line is announced', (tester) async {
    final handle = tester.ensureSemantics();
    await mountAtEstimates(tester);
    await startTimer(tester);
    now = now.add(const Duration(seconds: 180));
    await tester.pump(const Duration(seconds: 180));
    final node = tester.getSemantics(
      find.byKey(const Key('guided_two_minute_time_up')),
    );
    expect(node.flagsCollection.isLiveRegion, isTrue);
    handle.dispose();
  });

  testWidgets('a clock that jumped ahead reads time up straight away',
      (tester) async {
    await mountAtEstimates(tester);
    await startTimer(tester);
    now = now.add(const Duration(minutes: 5));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const Key('guided_two_minute_time_up')), findsOneWidget);
    expect(find.text('01:00'), findsOneWidget);
  });

  testWidgets('Done files the Capture as Already done and records nothing',
      (tester) async {
    await mountAtEstimates(tester);
    await startTimer(tester);
    await tester.tap(find.byKey(const Key('guided_two_minute_done')));
    await _settle(tester);
    expect(find.text('Filed as Already done'), findsOneWidget);
    await tester.tap(find.byKey(const Key('guided_filed_screen')));
    await _settle(tester);
    expect(actions, [ProcessAction.done]);
    final outcome = (await db.select(db.todos).get()).single;
    expect(outcome.title, 'Insurance renewed');
    expect(outcome.doneAt, isNotNull);
    expect(outcome.timeEstimate, 2);
    expect(outcome.energyLevel, 'low');
    expect(await db.select(db.timeLogs).get(), isEmpty);
    expect(await db.select(db.sprints).get(), isEmpty);
  });

  testWidgets('Stop files the Capture as a Next Action and records nothing',
      (tester) async {
    await mountAtEstimates(tester);
    await startTimer(tester);
    await tester.tap(find.byKey(const Key('guided_two_minute_stop')));
    await tester.pump();
    expect(find.text('Anything to add?'), findsOneWidget);
    await tester.tap(find.byKey(const Key('guided_file_it')));
    await _settle(tester);
    expect(find.text('Filed to Next Action'), findsOneWidget);
    await tester.tap(find.byKey(const Key('guided_filed_screen')));
    await _settle(tester);
    expect(actions, [ProcessAction.next]);
    expect((await db.select(db.todos).get()).single.doneAt, isNull);
    expect(await db.select(db.timeLogs).get(), isEmpty);
    expect(await db.select(db.sprints).get(), isEmpty);
  });

  testWidgets('Back returns to the offer and the footer comes back',
      (tester) async {
    final container = await mountAtEstimates(tester);
    await startTimer(tester);
    final back = container.read(guidedQuestionBackProvider);
    expect(back.hostFooterHidden.value, isTrue);
    expect(back.tryGoBack(), isTrue);
    await tester.pump();
    expect(find.byKey(const Key('guided_two_minute_start')), findsOneWidget);
    expect(back.hostFooterHidden.value, isFalse);
  });

  testWidgets('leaving mid-timer brings the footer back', (tester) async {
    final container = await mountAtEstimates(tester);
    await startTimer(tester);
    final back = container.read(guidedQuestionBackProvider);
    expect(back.hostFooterHidden.value, isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(back.hostFooterHidden.value, isFalse);
  });

  testWidgets('the next Capture brings the host footer back', (tester) async {
    await seedCapture('c1', 'buy insurance');
    await seedCapture('c2', 'call the vet');
    retention.stashGuided('c1', _offerState);
    final captureId = ValueNotifier<String>('c1');
    addTearDown(captureId.dispose);
    await mountHost(tester, captureId);

    // The timer runs, so the host's footer steps aside.
    await startTimer(tester);
    expect(find.text('HOST FOOTER'), findsNothing);

    // The next Capture's flow mounts while the finished one is still on the
    // timer. It brings the footer back, and it does not tell the footer
    // while the tree is being built.
    captureId.value = 'c2';
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    expect(tester.takeException(), isNull);
    expect(find.text('HOST FOOTER'), findsOneWidget);

    // The tree comes down with the test, as it does elsewhere.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 10));
  });

  testWidgets('a remount onto the running timer keeps the footer hidden',
      (tester) async {
    await seedCapture('c1', 'buy insurance');
    await seedCapture('c2', 'call the vet');
    retention.stashGuided('c1', _offerState);
    final captureId = ValueNotifier<String>('c1');
    addTearDown(captureId.dispose);
    await mountHost(tester, captureId);

    await startTimer(tester);
    expect(find.text('HOST FOOTER'), findsNothing);

    // Another Capture takes the host. The first one's clock keeps running.
    captureId.value = 'c2';
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    expect(find.text('HOST FOOTER'), findsOneWidget);

    // The first Capture comes back. The clock survived the remount, so the
    // footer steps aside again, and nothing is told to the footer while the
    // tree is being built.
    captureId.value = 'c1';
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    expect(tester.takeException(), isNull);
    expect(find.text('HOST FOOTER'), findsNothing);
    expect(find.byKey(const Key('guided_two_minute_done')), findsOneWidget);

    // The tree comes down with the test, as it does elsewhere.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 10));
  });

  testWidgets('Stop does nothing while the Done write runs',
      (tester) async {
    final container = await mountAtEstimates(
      tester,
      service: _StuckService(db),
    );
    await startTimer(tester);
    final back = container.read(guidedQuestionBackProvider);
    expect(back.hostFooterHidden.value, isTrue);

    // The Done write starts. The Stop button is still on screen: the tree
    // has not been rebuilt yet, so it is still live.
    await tester.tap(find.byKey(const Key('guided_two_minute_done')));
    await tester.tap(find.byKey(const Key('guided_two_minute_stop')));

    // The write is in flight, so the flow stays on the timer.
    expect(back.hostFooterHidden.value, isTrue);
    await tester.pump();
    expect(find.byKey(const Key('guided_two_minute_done')), findsOneWidget);
    expect(find.text('Anything to add?'), findsNothing);
  });

  testWidgets('the recovery screen brings the footer back', (tester) async {
    await seedCapture('c1', 'buy insurance');
    retention.stashGuided('c1', _offerState);
    final captureId = ValueNotifier<String>('c1');
    addTearDown(captureId.dispose);
    await mountHost(tester, captureId);
    await startTimer(tester);
    expect(find.text('HOST FOOTER'), findsNothing);

    // The Capture goes away while the timer is open.
    await (db.delete(db.captures)..where((c) => c.id.equals('c1'))).go();
    await _settle(tester);

    expect(find.byKey(const Key('clarify_subject_missing')), findsOneWidget);
    expect(find.text('HOST FOOTER'), findsOneWidget);
  });

  testWidgets('a restored offer whose energy no longer fits is not offered',
      (tester) async {
    await mountAtEstimates(
      tester,
      dayEnergy: 'low',
      state: _costlyOfferState,
    );

    // The day has not the energy for the offer, so it is not made again.
    expect(find.byKey(const Key('guided_two_minute_start')), findsNothing);
    expect(find.text('Anything to add?'), findsOneWidget);
  });

  testWidgets('the timer holds its buttons while the Done write runs',
      (tester) async {
    final container = ProviderContainer(
      overrides: [clockProvider.overrideWithValue(() => now)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: GuidedTwoMinuteTimer(
              step: 'Call the broker',
              startedAtUtc: now,
              timeUpLine: 'That is two minutes.',
              busy: true,
              onStop: () {},
              onDone: () {},
            ),
          ),
        ),
      ),
    );
    expect(
      tester.widget<OutlinedButton>(
        find.byKey(const Key('guided_two_minute_stop')),
      ).onPressed,
      isNull,
    );
    expect(
      tester.widget<FilledButton>(
        find.byKey(const Key('guided_two_minute_done')),
      ).onPressed,
      isNull,
    );
  });
}

/// A write path that never lands, so a test can hold a write in flight and
/// act while it is running.
class _StuckService extends DaoClarificationService {
  _StuckService(super.db);

  @override
  Future<String> clarifyCaptureToOutcome(
    String captureId, {
    required RoutingKind to,
    required String userId,
    required String title,
    String? notes,
    DateTime? dueDate,
    OutcomePriority? priority,
    ActionDraft? action,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    Set<String> tagIds = const {},
    SublistChoice? sublist,
    String? outcomeId,
    DateTime? now,
  }) => Completer<String>().future;
}
