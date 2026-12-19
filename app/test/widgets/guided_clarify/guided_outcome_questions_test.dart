import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/clarify_retention.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify.dart';
import 'package:jeeves/widgets/guided_clarify/guided_filing_question.dart';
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
  setUp(() => db = GtdDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> insertCapture() async {
    final now = DateTime.now();
    await db.captureDao.insertCapture(
      CapturesCompanion(
        id: const Value('c1'),
        title: const Value('buy insurance'),
        notes: const Value('from the broker'),
        captureSource: const Value('manual'),
        userId: const Value('local'),
        createdAt: Value(now),
        updatedAt: Value(now),
      ),
    );
  }

  var completed = 0;
  final routed = <ProcessAction>[];

  Future<ProviderContainer> mount(
    WidgetTester tester, {
    ClarifyRetention? retention,
    bool tapSomethingNeedsDoing = true,
  }) async {
    completed = 0;
    routed.clear();
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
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
              filedDuration: const Duration(seconds: 30),
              onAfterRoute: (a) async => routed.add(a),
              onCaptureCompleted: () async => completed++,
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    if (tapSomethingNeedsDoing) {
      await tester.tap(find.byKey(const Key('guided_s1_something')));
      await tester.pump();
    }
    return container;
  }

  testWidgets('S2 starts empty and Continue waits for an outcome', (
    tester,
  ) async {
    await insertCapture();
    await mount(tester);
    expect(find.text("What's the expected outcome?"), findsOneWidget);
    expect(find.text('Car insurance renewed'), findsOneWidget); // hint
    FilledButton button() =>
        tester.widget(find.byKey(const Key('guided_continue')));
    expect(button().onPressed, isNull);
    await tester.enterText(
      find.byKey(const Key('guided_outcome_field')),
      'Car insurance renewed',
    );
    await tester.pump();
    expect(button().onPressed, isNotNull);
  });

  testWidgets('Add notes opens notes seeded from the Capture', (tester) async {
    await insertCapture();
    await mount(tester);
    await tester.tap(find.byKey(const Key('guided_add_notes')));
    await tester.pump();
    expect(find.text('from the broker'), findsOneWidget);
  });

  testWidgets('S4 quotes the next action, else the outcome', (tester) async {
    await insertCapture();
    await mount(tester);
    await tester.enterText(
      find.byKey(const Key('guided_outcome_field')),
      'Insurance renewed',
    );
    await tester.enterText(
      find.byKey(const Key('guided_next_action_field')),
      'Call the broker',
    );
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    expect(find.text('Who does it?'), findsOneWidget);
    expect(find.text('“Call the broker”'), findsOneWidget);
  });

  testWidgets('S4 quotes the outcome when there is no next action', (
    tester,
  ) async {
    await insertCapture();
    await mount(tester);
    await tester.enterText(
      find.byKey(const Key('guided_outcome_field')),
      'Insurance renewed',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    expect(find.text('“Insurance renewed”'), findsOneWidget);
    // The card now shows the Outcome, not the raw Capture.
    expect(find.text('Outcome'), findsOneWidget);
  });

  testWidgets('Back from S4 keeps what was typed on S2', (tester) async {
    await insertCapture();
    final container = await mount(tester);
    await tester.enterText(
      find.byKey(const Key('guided_outcome_field')),
      'Insurance renewed',
    );
    await tester.enterText(
      find.byKey(const Key('guided_next_action_field')),
      'Call the broker',
    );
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    expect(container.read(guidedQuestionBackProvider).tryGoBack(), isTrue);
    await tester.pump();
    expect(find.text('Insurance renewed'), findsOneWidget);
    expect(find.text('Call the broker'), findsOneWidget);
  });

  testWidgets('Back from S3 keeps what was typed on S2', (tester) async {
    await insertCapture();
    final container = await mount(tester);
    await tester.enterText(
      find.byKey(const Key('guided_outcome_field')),
      'Insurance renewed',
    );
    await tester.tap(find.byKey(const Key('guided_already_have')));
    await _settle(tester);
    expect(find.text('Which Outcome is it about?'), findsOneWidget);
    expect(container.read(guidedQuestionBackProvider).tryGoBack(), isTrue);
    await tester.pump();
    expect(find.text('Insurance renewed'), findsOneWidget);
  });

  testWidgets('An abandoned S3 lookup does not move a returned-to S2', (
    tester,
  ) async {
    await insertCapture();
    final container = await mount(tester);
    await tester.enterText(
      find.byKey(const Key('guided_outcome_field')),
      'Insurance renewed',
    );
    // An open transaction holds the lookup's read until the gate opens.
    final gate = Completer<void>();
    final holder = db.uncapturedTransaction(() => gate.future);
    await tester.runAsync(() => pumpEventQueue());
    await tester.tap(find.byKey(const Key('guided_already_have')));
    await tester.pump();
    // Leave and return while the read is pending: the stack is the same
    // shape as when the lookup began.
    expect(container.read(guidedQuestionBackProvider).tryGoBack(), isTrue);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const Key('guided_s1_something')));
    await tester.pump();
    gate.complete();
    await tester.runAsync(() => holder);
    await _settle(tester);
    expect(find.text('Which Outcome is it about?'), findsNothing);
    expect(find.text("What's the expected outcome?"), findsOneWidget);
    expect(find.text('Insurance renewed'), findsOneWidget);
  });

  testWidgets('S3 shows each match with its next action; Cancel stays on S3', (
    tester,
  ) async {
    await insertCapture();
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Insurance',
      userId: 'local',
    );
    await db.actionDao.setCurrentAction('o1', 'Compare quotes');
    await mount(tester);
    await tester.tap(find.byKey(const Key('guided_already_have')));
    await _settle(tester);
    expect(
      find.text(
        'You review its notes, with this Capture added, before anything is '
        'saved.',
      ),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const Key('outcome_picker_search')),
      'Insur',
    );
    await _settle(tester);
    expect(find.text('Compare quotes'), findsOneWidget);
    await tester.tap(find.byKey(const Key('outcome_match_o1')));
    await _settle(tester);
    // The notes review opened; leaving it without saving writes nothing.
    await tester.pageBack();
    await _settle(tester);
    expect(find.text('Which Outcome is it about?'), findsOneWidget);
    expect(completed, 0);
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
  });

  testWidgets('S3 pick then Save adds the Capture to the Outcome', (
    tester,
  ) async {
    await insertCapture();
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Insurance',
      userId: 'local',
    );
    await mount(tester);
    await tester.tap(find.byKey(const Key('guided_already_have')));
    await _settle(tester);
    await tester.enterText(
      find.byKey(const Key('outcome_picker_search')),
      'Insur',
    );
    await _settle(tester);
    await tester.tap(find.byKey(const Key('outcome_match_o1')));
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await _settle(tester);
    expect(find.text('Added to the Outcome'), findsOneWidget);
    await tester.tap(find.byKey(const Key('guided_filed_screen')));
    await _settle(tester);
    expect(completed, 1);
    expect(await db.captureDao.outcomeIdsForCapture('c1'), ['o1']);
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);
    // The Capture's own text is untouched (ADR-0023).
    expect((await db.captureDao.getCapture('c1'))!.title, 'buy insurance');
  });

  testWidgets('scaffold #1385: S2 offers no Add another outcome link', (
    tester,
  ) async {
    await insertCapture();
    await mount(tester);
    expect(find.text('Add another outcome'), findsNothing);
  });
  testWidgets('review: Back from S2 preserves unsubmitted text', (
    tester,
  ) async {
    await insertCapture();
    final container = await mount(tester);
    await tester.enterText(
      find.byKey(const Key('guided_outcome_field')),
      'Insurance renewed',
    );
    expect(container.read(guidedQuestionBackProvider).tryGoBack(), isTrue);
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_s1_something')));
    await tester.pump();
    final field = tester.widget<TextField>(
      find.byKey(const Key('guided_outcome_field')),
    );
    expect(field.controller!.text, 'Insurance renewed');
  });

  testWidgets('review: Someday then Back to Someone else files Waiting For', (
    tester,
  ) async {
    await insertCapture();
    await db.tagDao.createPersonTag('Sam', 'local');
    final container = await mount(tester);
    await tester.enterText(
      find.byKey(const Key('guided_outcome_field')),
      'Insurance renewed',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_who_me')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_when_later')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_defer_someday')));
    await _settle(tester);
    for (var i = 0; i < 3; i++) {
      expect(container.read(guidedQuestionBackProvider).tryGoBack(), isTrue);
      await tester.pump();
    }
    await tester.tap(find.byKey(const Key('guided_who_someone_else')));
    await _settle(tester);
    await tester.tap(find.text('Sam'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_follow_up_none')));
    await _settle(tester);
    final filing = tester.widget<GuidedFilingQuestion>(
      find.byType(GuidedFilingQuestion),
    );
    expect(filing.toSomeday, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 31));
  });

  testWidgets('review: leaving S2 and remounting keeps unsubmitted text', (
    tester,
  ) async {
    await insertCapture();
    final retention = ClarifyRetention();
    await mount(tester, retention: retention);
    await tester.enterText(
      find.byKey(const Key('guided_outcome_field')),
      'Insurance renewed',
    );
    await tester.enterText(
      find.byKey(const Key('guided_next_action_field')),
      'Call the broker',
    );
    await tester.pumpWidget(const SizedBox());
    await mount(tester, retention: retention, tapSomethingNeedsDoing: false);
    final field = tester.widget<TextField>(
      find.byKey(const Key('guided_outcome_field')),
    );
    expect(field.controller!.text, 'Insurance renewed');
    final next = tester.widget<TextField>(
      find.byKey(const Key('guided_next_action_field')),
    );
    expect(next.controller!.text, 'Call the broker');
  });

  testWidgets('the copy button puts the Capture text into the outcome field', (
    tester,
  ) async {
    await insertCapture();
    await mount(tester);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('guided_outcome_field')))
          .controller!
          .text,
      '',
    );
    await tester.tap(find.byKey(const Key('guided_copy_capture_text')));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('guided_outcome_field')))
          .controller!
          .text,
      'buy insurance',
    );
  });

  testWidgets('every choice row and action button carries an icon', (
    tester,
  ) async {
    await insertCapture();
    await mount(tester, tapSomethingNeedsDoing: false);
    for (final key in [
      'guided_s1_something',
      'guided_s1_done',
      'guided_s1_discard',
    ]) {
      expect(
        find.descendant(of: find.byKey(Key(key)), matching: find.byType(Icon)),
        findsOneWidget,
        reason: key,
      );
    }
    await tester.tap(find.byKey(const Key('guided_s1_something')));
    await _settle(tester);
    for (final key in [
      'guided_already_have',
      'guided_add_notes',
      'guided_copy_capture_text',
      'guided_continue',
    ]) {
      expect(
        find.descendant(of: find.byKey(Key(key)), matching: find.byType(Icon)),
        findsOneWidget,
        reason: key,
      );
    }
  });
}
