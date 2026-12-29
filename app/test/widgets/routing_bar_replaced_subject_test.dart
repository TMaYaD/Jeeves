/// A sheet opened from the routing bar writes only to the item it was opened
/// for (issues #1612 and #1613).
///
/// A host may rebuild a bar with its next item while a sheet is open over it.
/// Each test drives one unkeyed bar and replaces its subject mid-sheet; the
/// Sublist chooser's own cases are in
/// `someday_sublist_chooser_surfaces_test.dart`.
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/widgets/clarify_card.dart';
import 'package:jeeves/widgets/next_action_dialog.dart';
import 'package:jeeves/widgets/process_to_handlers.dart';

import '../helpers/clarify_card.dart' show pinAllOnOneScreen;
import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';

const _alice = Tag(id: 'alice', name: 'Alice', type: 'person', userId: _userId);

/// Both Outcomes sit on Someday/Maybe, so a stray route to Next shows.
Future<Todo> _insertOutcome(
  GtdDatabase db, {
  required String id,
  required String title,
}) async {
  final now = DateTime.now();
  await db
      .into(db.todos)
      .insert(
        TodosCompanion(
          id: Value(id),
          title: Value(title),
          intent: const Value('maybe'),
          userId: const Value(_userId),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
  return (await db.todoDao.getTodo(id))!;
}

Future<Capture> _insertCapture(
  GtdDatabase db, {
  required String id,
  required String title,
}) async {
  final now = DateTime.now();
  await db.captureDao.insertCapture(
    CapturesCompanion(
      id: Value(id),
      title: Value(title),
      captureSource: const Value('manual'),
      userId: const Value(_userId),
      createdAt: Value(now),
      updatedAt: Value(now),
    ),
  );
  return (await db.captureDao.getCapture(id))!;
}

Future<void> _insertPerson(
  GtdDatabase db, {
  required String id,
  required String name,
}) async {
  await db.tagDao.upsertTag(
    TagsCompanion(
      id: Value(id),
      name: Value(name),
      type: const Value('person'),
      userId: const Value(_userId),
    ),
  );
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late Todo first;
  late Todo second;

  /// Every action the bar reported through `onAfterRoute`.
  late List<ProcessAction> routed;

  setUp(() async {
    db = GtdDatabase(NativeDatabase.memory());
    routed = [];
    await _insertPerson(db, id: 'alice', name: 'Alice');
    await _insertPerson(db, id: 'bob', name: 'Bob');
    first = await _insertOutcome(db, id: 'o1', title: 'First');
    second = await _insertOutcome(db, id: 'o2', title: 'Second');
    // The replacement has its own current Action and Person to lose.
    await seedCurrentAction(
      db,
      outcomeId: 'o2',
      text: 'Other action',
      userId: _userId,
    );
    await db.tagDao.assignTag('o2', 'bob', _userId);
  });
  tearDown(() async => db.close());

  /// Pumps one bar whose subject is whatever [subject] currently holds.
  Future<ValueNotifier<ClarifySubject>> pumpReplaceable(
    WidgetTester tester,
    ClarifySubject initial, {
    Set<ProcessAction> include = const {},
    Map<ProcessAction, String> labels = const {},
    List<Object> overrides = const [],
    bool titleAsActionOnWaitingFor = false,
    Future<String> Function()? liveTitle,
  }) async {
    final subject = ValueNotifier<ClarifySubject>(initial);
    addTearDown(subject.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          personTagsProvider.overrideWith((_) => Stream.value(const [_alice])),
          ...overrides.cast(),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<ClarifySubject>(
              valueListenable: subject,
              builder: (_, value, _) => ProcessToHandlers(
                subject: value,
                include: include,
                labels: labels,
                titleAsActionOnWaitingFor: titleAsActionOnWaitingFor,
                liveTitle: liveTitle,
                onAfterRoute: (action) async => routed.add(action),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return subject;
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pumpAndSettle();
    await drainRealAsync(tester);
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await settle(tester);
  }

  /// Gives the bar [replacement] while the open sheet stays up.
  Future<void> replace(
    WidgetTester tester,
    ValueNotifier<ClarifySubject> subject,
    ClarifySubject replacement,
  ) async {
    subject.value = replacement;
    await settle(tester);
  }

  Future<void> pickAlice(WidgetTester tester) async {
    await tap(tester, find.text('Alice'));
    await tap(tester, find.widgetWithText(FilledButton, 'Done'));
  }

  /// Types [phrase] in the next Action dialog and saves it.
  Future<void> saveNextAction(WidgetTester tester, String phrase) async {
    await tester.enterText(
      find.descendant(
        of: find.byType(NextActionDialog),
        matching: find.byType(TextField),
      ),
      phrase,
    );
    await tester.pump();
    await tap(tester, find.widgetWithText(FilledButton, 'Save'));
  }

  Future<String?> currentActionOf(String outcomeId) async =>
      (await db.actionDao.getCurrentAction(outcomeId))?.actionText;

  Future<void> expectReplacementUntouched() async {
    final other = await db.todoDao.getTodo('o2');
    expect(other?.intent, 'maybe');
    expect(other?.lastClarifiedAt, isNull);
    expect(await currentActionOf('o2'), 'Other action');
    expect(
      (await db.actionDao.getCurrentAction('o2'))?.timeContext,
      isNull,
    );
    expect(await db.actionDao.getTerminatedActions('o2'), isEmpty);
    expect(await db.todoDao.getPersonTagIdsForTodo('o2'), {'bob'});
    expect(routed, isEmpty, reason: 'a report would advance the replacement');
  }

  /// A bar whose Someday/Maybe button is Defer, on a surface tall enough for
  /// its sheets.
  Future<ValueNotifier<ClarifySubject>> pumpDefer(
    WidgetTester tester,
    ClarifySubject initial,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1600));
    addTearDown(() async => tester.binding.setSurfaceSize(null));
    return pumpReplaceable(
      tester,
      initial,
      include: const {ProcessAction.deferUntilTime},
      labels: const {ProcessAction.someday: 'Defer'},
    );
  }

  /// Unmounts the bar and runs the timers its sheets' Drift streams leave.
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// Picks Thursday in the open time sheet.
  Future<void> pickThursday(WidgetTester tester) async {
    await tap(tester, find.byKey(const Key('time_context_day_4')));
    await tap(tester, find.byKey(const Key('time_context_save')));
  }

  /// A bar offering Re-clarify…, with the providers its page watches for the
  /// first Outcome.
  Future<ValueNotifier<ClarifySubject>> pumpReclarify(
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1600));
    addTearDown(() async => tester.binding.setSurfaceSize(null));
    return pumpReplaceable(
      tester,
      OutcomeSubject(first),
      include: const {ProcessAction.reclarify},
      overrides: [
        ...pinAllOnOneScreen,
        taskDetailTodoProvider('o1').overrideWith((_) => Stream.value(first)),
        ...clarifyHostOverrides(db, 'o1'),
        taskTagsProvider('o1').overrideWith((_) => Stream.value(const <Tag>[])),
        contextTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
        projectTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
      ],
    );
  }

  /// Captures behind one set of host fields, which follow the item on screen.
  Future<({CaptureSubject first, CaptureSubject Function() showSecond})>
  twoCaptures() async {
    final c1 = await _insertCapture(db, id: 'c1', title: 'First capture');
    final c2 = await _insertCapture(db, id: 'c2', title: 'Second capture');
    var fieldTitle = c1.title;
    CaptureSubject subjectFor(Capture capture) => CaptureSubject(
      capture: capture,
      draft: () => ClarifyDraft(title: fieldTitle),
    );
    return (
      first: subjectFor(c1),
      showSecond: () {
        fieldTitle = c2.title;
        return subjectFor(c2);
      },
    );
  }

  Future<Todo> expectOneOutcomeFromFirstCapture() async {
    final filed = (await db.select(db.todos).get())
        .where((t) => t.id != 'o1' && t.id != 'o2')
        .single;
    expect(filed.title, 'First capture');
    expect(filed.intent, 'next');
    expect((await db.captureDao.getCapture('c1'))?.clarifiedAt, isNotNull);
    expect((await db.captureDao.getCapture('c2'))?.clarifiedAt, isNull);
    expect(routed, isEmpty);
    return filed;
  }

  group('Waiting For', () {
    testWidgets('marks the Outcome that was tapped', (tester) async {
      final subject = await pumpReplaceable(tester, OutcomeSubject(first));

      await tap(tester, find.text('Waiting For'));
      await replace(tester, subject, OutcomeSubject(second));
      await pickAlice(tester);

      expect(await db.todoDao.getPersonTagIdsForTodo('o1'), {'alice'});
      expect((await db.todoDao.getTodo('o1'))?.intent, 'next');
      await expectReplacementUntouched();
    });

    testWidgets('takes the tapped Outcome\'s title as the Action', (
      tester,
    ) async {
      var shownTitle = first.title;
      final subject = await pumpReplaceable(
        tester,
        OutcomeSubject(first),
        titleAsActionOnWaitingFor: true,
        liveTitle: () async => shownTitle,
      );

      await tap(tester, find.text('Waiting For'));
      shownTitle = second.title;
      await replace(tester, subject, OutcomeSubject(second));
      await pickAlice(tester);

      expect(await currentActionOf('o1'), 'First');
      await expectReplacementUntouched();
    });

    testWidgets('takes the title read at the tap when the bar is given '
        'another Outcome before the picker opens', (tester) async {
      var shownTitle = first.title;
      final subject = await pumpReplaceable(
        tester,
        OutcomeSubject(first),
        titleAsActionOnWaitingFor: true,
        liveTitle: () async => shownTitle,
      );

      // No pump between the tap and the replacement: the bar is still reading
      // from storage.
      await tester.tap(find.text('Waiting For'));
      shownTitle = second.title;
      await replace(tester, subject, OutcomeSubject(second));
      await pickAlice(tester);

      expect(await currentActionOf('o1'), 'First');
      await expectReplacementUntouched();
    });

    testWidgets('files the tapped Capture as it read at the tap', (
      tester,
    ) async {
      final captures = await twoCaptures();
      final subject = await pumpReplaceable(tester, captures.first);

      await tap(tester, find.text('Waiting For'));
      await replace(tester, subject, captures.showSecond());
      await pickAlice(tester);

      final filed = await expectOneOutcomeFromFirstCapture();
      expect(await db.todoDao.getPersonTagIdsForTodo(filed.id), {'alice'});
    });
  });

  group('Next', () {
    testWidgets('writes a typed Action to the Outcome that was tapped', (
      tester,
    ) async {
      final subject = await pumpReplaceable(tester, OutcomeSubject(first));

      await tap(tester, find.text('Next Action'));
      await replace(tester, subject, OutcomeSubject(second));
      await saveNextAction(tester, 'Call the shop');

      expect(await currentActionOf('o1'), 'Call the shop');
      expect((await db.todoDao.getTodo('o1'))?.intent, 'next');
      await expectReplacementUntouched();
    });

    testWidgets('saved blank takes the tapped Outcome\'s title', (
      tester,
    ) async {
      final subject = await pumpReplaceable(tester, OutcomeSubject(first));

      await tap(tester, find.text('Next Action'));
      await replace(tester, subject, OutcomeSubject(second));
      await tap(tester, find.widgetWithText(FilledButton, 'Save'));

      expect(await currentActionOf('o1'), 'First');
      expect((await db.todoDao.getTodo('o1'))?.intent, 'next');
      await expectReplacementUntouched();
    });

    testWidgets('promotes the tapped Outcome\'s planned Action', (
      tester,
    ) async {
      await seedCurrentAction(
        db,
        outcomeId: 'o1',
        text: 'Old step',
        userId: _userId,
      );
      await seedPlannedAction(
        db,
        outcomeId: 'o1',
        text: 'Planned step',
        userId: _userId,
        id: 'p1',
        position: 0,
      );
      final subject = await pumpReplaceable(
        tester,
        OutcomeSubject(first, currentActionText: 'Old step'),
      );

      await tap(tester, find.text('Next Action'));
      await tap(tester, find.text('Planned step'));
      await replace(tester, subject, OutcomeSubject(second));
      await tap(tester, find.byKey(const Key('plan_replace_confirm')));

      expect(await currentActionOf('o1'), 'Planned step');
      expect(
        (await db.actionDao.getTerminatedActions(
          'o1',
        )).map((t) => t.action.actionText),
        ['Old step'],
      );
      await expectReplacementUntouched();
    });

    testWidgets('files the tapped Capture as it read at the tap', (
      tester,
    ) async {
      final captures = await twoCaptures();
      final subject = await pumpReplaceable(tester, captures.first);

      await tap(tester, find.text('Next Action'));
      await replace(tester, subject, captures.showSecond());
      await saveNextAction(tester, 'Call the shop');

      final filed = await expectOneOutcomeFromFirstCapture();
      expect(await currentActionOf(filed.id), 'Call the shop');
    });

    testWidgets('is reported when the bar is rebuilt with the same Outcome', (
      tester,
    ) async {
      final subject = await pumpReplaceable(tester, OutcomeSubject(first));

      await tap(tester, find.text('Next Action'));
      await replace(
        tester,
        subject,
        OutcomeSubject((await db.todoDao.getTodo('o1'))!),
      );
      await saveNextAction(tester, 'Call the shop');

      expect(await currentActionOf('o1'), 'Call the shop');
      expect(routed, [ProcessAction.nextActionDialog]);
    });
  });

  group('Defer until a time', () {
    testWidgets('times the Action typed for the Outcome that was tapped', (
      tester,
    ) async {
      final subject = await pumpDefer(tester, OutcomeSubject(first));

      await tap(tester, find.text('Defer'));
      await tap(tester, find.byKey(const Key('defer_chooser_time_context')));
      await saveNextAction(tester, 'Call the shop');
      await replace(tester, subject, OutcomeSubject(second));
      await pickThursday(tester);

      final action = await db.actionDao.getCurrentAction('o1');
      expect(action?.actionText, 'Call the shop');
      expect(action?.timeContext, isNotNull);
      await expectReplacementUntouched();
      await unmount(tester);
    });

    testWidgets('promotes over the tapped Outcome\'s current Action', (
      tester,
    ) async {
      await seedCurrentAction(
        db,
        outcomeId: 'o1',
        text: 'Old step',
        userId: _userId,
      );
      await seedPlannedAction(
        db,
        outcomeId: 'o1',
        text: 'Planned step',
        userId: _userId,
        id: 'p1',
        position: 0,
      );
      final subject = await pumpDefer(
        tester,
        OutcomeSubject(first, currentActionText: 'Old step'),
      );

      await tap(tester, find.text('Defer'));
      await tap(tester, find.byKey(const Key('defer_chooser_time_context')));
      await replace(tester, subject, OutcomeSubject(second));
      await tap(tester, find.text('Planned step'));

      expect(find.textContaining('Old step'), findsOneWidget);
      expect(find.textContaining('Other action'), findsNothing);
      await tap(tester, find.byKey(const Key('plan_replace_confirm')));
      await pickThursday(tester);

      final action = await db.actionDao.getCurrentAction('o1');
      expect(action?.actionText, 'Planned step');
      expect(action?.timeContext, isNotNull);
      await expectReplacementUntouched();
      await unmount(tester);
    });
  });

  group('Re-clarify…', () {
    testWidgets('backed out of keeps the Outcome that was tapped', (
      tester,
    ) async {
      final subject = await pumpReclarify(tester);

      await tap(tester, find.text('Re-clarify…'));
      await replace(tester, subject, OutcomeSubject(second));
      await tester.pageBack();
      await settle(tester);

      expect(find.byType(ClarifyCard), findsNothing);
      final kept = await db.todoDao.getTodo('o1');
      expect(kept?.lastClarifiedAt, isNotNull);
      expect(kept?.intent, 'maybe');
      expect(await currentActionOf('o1'), isNull);
      await expectReplacementUntouched();
    });

    testWidgets('gives its verdict to the Outcome that was tapped', (
      tester,
    ) async {
      final subject = await pumpReclarify(tester);

      await tap(tester, find.text('Re-clarify…'));
      await replace(tester, subject, OutcomeSubject(second));
      await tap(tester, find.text('Trash'));

      expect(find.byType(ClarifyCard), findsNothing);
      expect((await db.todoDao.getTodo('o1'))?.intent, 'trash');
      await expectReplacementUntouched();
    });
  });
}
