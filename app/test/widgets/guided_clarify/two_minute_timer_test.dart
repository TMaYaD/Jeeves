import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/clarify_retention.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify_flow.dart';
import 'package:jeeves/widgets/guided_clarify/guided_question_back.dart';
import 'package:jeeves/widgets/process_to_handlers.dart' show ProcessAction;

import '../../test_helpers.dart';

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

  /// Mounts the flow on S9, with the answers that earn the two-minute offer.
  Future<ProviderContainer> mountAtEstimates(WidgetTester tester) async {
    final ts = DateTime.now();
    await db.captureDao.insertCapture(
      CapturesCompanion(
        id: const Value('c1'),
        title: const Value('buy insurance'),
        captureSource: const Value('manual'),
        userId: const Value('local'),
        createdAt: Value(ts),
        updatedAt: Value(ts),
      ),
    );
    retention.stashGuided(
      'c1',
      const GuidedClarifyState(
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
      ),
    );
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    // Disposed after the test, not with the tree: drift's streams leave a
    // timer behind that the framework would otherwise flag.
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
            body: GuidedClarify(
              captureId: 'c1',
              retention: retention,
              filedDuration: const Duration(seconds: 5),
              onAfterRoute: (action) async => actions.add(action),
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
}
