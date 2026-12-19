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
  setUp(() => db = GtdDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> insertCapture(String id) async {
    final now = DateTime.now();
    await db.captureDao.insertCapture(
      CapturesCompanion(
        id: Value(id),
        title: const Value('buy insurance'),
        notes: const Value('from the broker'),
        captureSource: const Value('manual'),
        userId: const Value('local'),
        createdAt: Value(now),
        updatedAt: Value(now),
      ),
    );
  }

  final actions = <ProcessAction>[];
  var completed = 0;
  final habits = <String>[];
  String? habitToReturn;
  var afterRouteThrows = false;
  Completer<void>? holdAfterRoute;

  Future<ProviderContainer> mount(
    WidgetTester tester, {
    String captureId = 'c1',
    ClarifyRetention? retention,
    Duration filedDuration = const Duration(milliseconds: 30),
  }) async {
    afterRouteThrows = false;
    holdAfterRoute = null;
    actions.clear();
    completed = 0;
    habits.clear();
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
              captureId: captureId,
              retention: retention,
              filedDuration: filedDuration,
              onAfterRoute: (action) async {
                if (afterRouteThrows) throw StateError('host failed');
                await holdAfterRoute?.future;
                actions.add(action);
              },
              onCaptureCompleted: () async => completed++,
              onMakeHabit: ({required title, notes}) async => habitToReturn,
              onHabitMade: (id) async => habits.add(id),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    return container;
  }

  testWidgets('a host failure after the write does not say the Capture is '
      'still in the Inbox', (tester) async {
    await insertCapture('c1');
    await mount(tester);
    afterRouteThrows = true;
    await tester.tap(find.text("It's not worth keeping"));
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 100));
    await _settle(tester);
    expect(find.text('Saved, but finishing up failed.'), findsOneWidget);
    expect(find.textContaining('still in your Inbox'), findsNothing);
  });

  testWidgets('S1 shows the card and the four answers', (tester) async {
    await insertCapture('c1');
    await mount(tester);
    expect(find.text('Is there something to do about this?'), findsOneWidget);
    expect(find.text('buy insurance'), findsOneWidget);
    expect(find.textContaining('Capture ·'), findsOneWidget);
    for (final key in ['something', 'habit', 'done', 'discard']) {
      expect(find.byKey(Key('guided_s1_$key')), findsOneWidget);
    }
  });

  testWidgets("It's not worth keeping discards and reports trash", (
    tester,
  ) async {
    await insertCapture('c1');
    await mount(tester);
    await tester.tap(find.byKey(const Key('guided_s1_discard')));
    await tester.pump();
    expect(find.text('Capture discarded'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
    await _settle(tester);
    expect(actions, [ProcessAction.trash]);
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);
    expect(await db.select(db.todos).get(), isEmpty);
  });

  testWidgets("It's already done files to Done with the Capture's own words", (
    tester,
  ) async {
    await insertCapture('c1');
    await mount(tester, filedDuration: const Duration(seconds: 30));
    await tester.tap(find.byKey(const Key('guided_s1_done')));
    await _settle(tester);
    expect(find.text('Filed as Already done'), findsOneWidget);
    await tester.tap(find.byKey(const Key('guided_filed_screen')));
    await _settle(tester);
    expect(actions, [ProcessAction.done]);
    final outcome = (await db.select(db.todos).get()).single;
    expect(outcome.title, 'buy insurance');
    expect(outcome.doneAt, isNotNull);
  });

  testWidgets('tapping the filed screen calls the hook before the timer', (
    tester,
  ) async {
    await insertCapture('c1');
    await mount(tester, filedDuration: const Duration(seconds: 30));
    await tester.tap(find.byKey(const Key('guided_s1_discard')));
    await _settle(tester);
    expect(actions, isEmpty);
    await tester.tap(find.byKey(const Key('guided_filed_screen')));
    await _settle(tester);
    expect(actions, [ProcessAction.trash]);
  });

  testWidgets('Yes, again and again: an id files "Made a Habit"', (
    tester,
  ) async {
    await insertCapture('c1');
    habitToReturn = 'habit-1';
    await mount(tester, filedDuration: const Duration(seconds: 30));
    await tester.tap(find.byKey(const Key('guided_s1_habit')));
    await _settle(tester);
    expect(find.text('Made a Habit'), findsOneWidget);
    await tester.tap(find.byKey(const Key('guided_filed_screen')));
    await _settle(tester);
    expect(habits, ['habit-1']);
  });

  testWidgets('a cancelled Habit writes nothing and stays on S1', (
    tester,
  ) async {
    await insertCapture('c1');
    habitToReturn = null;
    await mount(tester);
    await tester.tap(find.byKey(const Key('guided_s1_habit')));
    await _settle(tester);
    expect(habits, isEmpty);
    expect(find.text('Is there something to do about this?'), findsOneWidget);
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
  });

  testWidgets('a deleted Capture shows the missing state', (tester) async {
    await mount(tester, captureId: 'gone');
    expect(find.byKey(const Key('clarify_subject_missing')), findsOneWidget);
  });

  testWidgets('Back goes one question and false from the first', (
    tester,
  ) async {
    await insertCapture('c1');
    final container = await mount(tester);
    final back = container.read(guidedQuestionBackProvider);
    expect(back.tryGoBack(), isFalse);
    await tester.tap(find.byKey(const Key('guided_s1_something')));
    await tester.pump();
    expect(back.tryGoBack(), isTrue);
    await tester.pump();
    expect(find.text('Is there something to do about this?'), findsOneWidget);
    expect(back.tryGoBack(), isFalse);
  });

  testWidgets('Back is consumed on the first question while a write is '
      'pending', (tester) async {
    await insertCapture('c1');
    final container = await mount(tester);
    final back = container.read(guidedQuestionBackProvider);
    final release = holdAfterRoute = Completer<void>();
    await tester.tap(find.byKey(const Key('guided_s1_discard')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(back.tryGoBack(), isTrue);
    expect(actions, isEmpty);
    release.complete();
    await _settle(tester);
    expect(actions, [ProcessAction.trash]);
    // Idle S1 Back still falls through to the host.
  });

  testWidgets('leaving partway stashes the question and writes nothing', (
    tester,
  ) async {
    await insertCapture('c1');
    final retention = ClarifyRetention();
    await mount(tester, retention: retention);
    await tester.tap(find.byKey(const Key('guided_s1_something')));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    expect(retention.readGuided('c1')!.current, GuidedQuestion.outcome);
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
    expect(await db.select(db.todos).get(), isEmpty);
  });

  testWidgets('a retained question is restored on remount', (tester) async {
    await insertCapture('c1');
    final retention = ClarifyRetention()
      ..stashGuided(
        'c1',
        const GuidedClarifyState(
          visited: [GuidedQuestion.somethingToDo, GuidedQuestion.outcome],
        ),
      );
    await mount(tester, retention: retention);
    expect(find.text('Is there something to do about this?'), findsNothing);
  });
}
