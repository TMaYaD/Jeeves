import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/clarify_retention.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify_flow.dart';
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
  final routed = <ProcessAction>[];
  setUp(() {
    db = GtdDatabase(NativeDatabase.memory());
    retention = ClarifyRetention();
    routed.clear();
  });
  tearDown(() => db.close());

  Future<void> mountAtFiling(
    WidgetTester tester,
    GuidedClarifyAnswers answers,
  ) async {
    final ts = DateTime.now();
    await db.captureDao.insertCapture(
      CapturesCompanion(
        id: const Value('c1'),
        title: const Value('buy insurance'),
        notes: const Value('from the broker'),
        captureSource: const Value('manual'),
        userId: const Value('local'),
        createdAt: Value(ts),
        updatedAt: Value(ts),
      ),
    );
    retention.stashGuided(
      'c1',
      GuidedClarifyState(
        answers: answers,
        visited: const [
          GuidedQuestion.somethingToDo,
          GuidedQuestion.outcome,
          GuidedQuestion.who,
          GuidedQuestion.anythingToAdd,
        ],
      ),
    );
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 17, 12)),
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
              filedDuration: const Duration(seconds: 30),
              onAfterRoute: (a) async => routed.add(a),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
  }

  Future<void> fileIt(WidgetTester tester, String message) async {
    await tester.tap(find.byKey(const Key('guided_file_it')));
    await _settle(tester);
    expect(find.text(message), findsOneWidget);
    await tester.tap(find.byKey(const Key('guided_filed_screen')));
    await _settle(tester);
  }

  const next = GuidedClarifyAnswers(
    outcome: 'Insurance renewed',
    nextAction: 'Call the broker',
    who: GuidedWho.me,
    when: GuidedWhen.now,
    estimateMinutes: 30,
  );

  testWidgets('S14 offers the optional rows, each empty', (tester) async {
    await mountAtFiling(tester, next);
    expect(find.text('Anything to add?'), findsOneWidget);
    expect(find.text('All optional.'), findsOneWidget);
    for (final key in ['priority', 'due', 'folder_labels']) {
      expect(find.byKey(Key('guided_row_$key')), findsOneWidget);
    }
    expect(find.text('Add'), findsNWidgets(2));
    expect(find.text('Set date'), findsOneWidget);
    expect(find.byKey(const Key('guided_row_sublist')), findsNothing);
  });

  testWidgets('a due date picked on S14 can be cleared before filing', (
    tester,
  ) async {
    await mountAtFiling(
      tester,
      next.copyWith(dueDate: DateTime(2026, 12, 20)),
    );

    expect(
      find.descendant(
        of: find.byKey(const Key('guided_row_due')),
        matching: find.byType(ClarifyDueDateField),
      ),
      findsOneWidget,
      reason: 'the row uses the shared due-date field',
    );
    expect(find.text('Dec 20, 2026'), findsOneWidget);

    await tester.tap(find.byTooltip('Clear date'));
    await _settle(tester);

    expect(find.text('Set date'), findsOneWidget);
    expect(find.text('Dec 20, 2026'), findsNothing);
    expect(find.byTooltip('Clear date'), findsNothing);

    await fileIt(tester, 'Filed to Next Action');
    expect(
      (await db.select(db.todos).get()).single.dueDate,
      isNull,
      reason: 'the Outcome is filed with no due date',
    );
  });

  testWidgets('a due date on S14 lands on the Outcome', (tester) async {
    await mountAtFiling(
      tester,
      next.copyWith(dueDate: DateTime(2026, 12, 20)),
    );
    expect(find.text('Dec 20, 2026'), findsOneWidget);

    await fileIt(tester, 'Filed to Next Action');
    final dueDate = (await db.select(db.todos).get()).single.dueDate!;
    expect(dueDate.year, 2026);
    expect(dueDate.month, 12);
    expect(dueDate.day, 20);
  });

  testWidgets('File it on Next files the Outcome and its Action', (
    tester,
  ) async {
    await mountAtFiling(tester, next);
    await fileIt(tester, 'Filed to Next Action');
    expect(routed, [ProcessAction.next]);
    final outcome = (await db.select(db.todos).get()).single;
    expect(outcome.title, 'Insurance renewed');
    expect(outcome.intent, 'next');
    final action = await db.actionDao.getCurrentAction(outcome.id);
    expect(action!.actionText, 'Call the broker');
    expect(action.timeEstimate, 30);
    final capture = (await db.captureDao.getCapture('c1'))!;
    expect(capture.clarifiedAt, isNotNull);
    expect(capture.title, 'buy insurance');
    expect(capture.notes, 'from the broker');
  });

  testWidgets('File it for someone else files to Waiting For', (tester) async {
    final sam = await db.tagDao.createPersonTag('Sam', 'local');
    await mountAtFiling(
      tester,
      GuidedClarifyAnswers(
        outcome: 'Quote received',
        who: GuidedWho.someoneElse,
        personTagIds: [sam],
        followUpAnswered: true,
        followUpDate: DateTime(2026, 12, 20),
      ),
    );
    await fileIt(tester, 'Filed to Waiting For');
    expect(routed, [ProcessAction.waitingFor]);
    final outcome = (await db.select(db.todos).get()).single;
    final tags = await db.select(db.todoTags).get();
    expect(tags.map((t) => t.tagId), [sam]);
    expect(outcome.title, 'Quote received');
  });

  testWidgets('File it on Someday files to Someday/Maybe', (tester) async {
    await mountAtFiling(
      tester,
      const GuidedClarifyAnswers(
        outcome: 'Learn the cello',
        who: GuidedWho.me,
        when: GuidedWhen.later,
        someday: true,
      ),
    );
    await fileIt(tester, 'Filed to Someday');
    expect(routed, [ProcessAction.someday]);
    expect((await db.select(db.todos).get()).single.intent, 'maybe');
  });

  testWidgets('a Sublist row appears on Someday when a Sublist exists', (
    tester,
  ) async {
    await db.tagDao.upsertTag(
      const TagsCompanion(
        id: Value('sub1'),
        name: Value('Books'),
        type: Value('sublist'),
        userId: Value('local'),
      ),
    );
    await mountAtFiling(
      tester,
      const GuidedClarifyAnswers(
        outcome: 'Learn the cello',
        who: GuidedWho.me,
        when: GuidedWhen.later,
        someday: true,
      ),
    );
    expect(find.byKey(const Key('guided_row_sublist')), findsOneWidget);
  });

  testWidgets('Priority picked on S14 lands on the Outcome', (tester) async {
    await mountAtFiling(tester, next);
    await tester.tap(find.byKey(const Key('guided_row_priority')));
    await _settle(tester);
    await tester.tap(find.text(OutcomePriority.high.label).last);
    await _settle(tester);
    expect(find.text('High'), findsWidgets);
    await fileIt(tester, 'Filed to Next Action');
    expect(
      (await db.select(db.todos).get()).single.priority,
      OutcomePriority.high.storedRank,
    );
  });

  testWidgets('leaving S14 without filing writes nothing', (tester) async {
    await mountAtFiling(tester, next);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    expect(await db.select(db.todos).get(), isEmpty);
    expect(await db.select(db.actions).get(), isEmpty);
    expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
    expect(routed, isEmpty);
  });

  testWidgets('a Capture deleted before File it shows the missing state', (
    tester,
  ) async {
    await mountAtFiling(tester, next);
    await (db.delete(db.captures)..where((c) => c.id.equals('c1'))).go();
    await _settle(tester);
    expect(find.byKey(const Key('clarify_subject_missing')), findsOneWidget);
    expect(routed, isEmpty);
  });
}
