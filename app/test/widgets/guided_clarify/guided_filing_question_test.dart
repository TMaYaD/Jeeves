import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  setUpAll(() async {
    configureSqliteForTests();
    // The app's own font. The default test font draws every glyph wider than
    // Manrope does, so a row that fits in it says nothing about a phone.
    final manrope = FontLoader('Manrope')
      ..addFont(rootBundle.load('assets/fonts/Manrope-VariableFont_wght.ttf'));
    await manrope.load();
  });

  late GtdDatabase db;
  late ClarifyRetention retention;
  final routed = <ProcessAction>[];
  setUp(() {
    db = GtdDatabase(NativeDatabase.memory());
    retention = ClarifyRetention();
    routed.clear();
  });
  tearDown(() => db.close());

  /// Mounts S14 at [size] logical pixels, with the OS text size [textScale].
  Future<void> mountAtFiling(
    WidgetTester tester,
    GuidedClarifyAnswers answers, {
    Size size = const Size(900, 1800),
    double textScale = 1.0,
  }) async {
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
    tester.view.physicalSize = size;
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
          // The app's font family, so text measures as it does on a phone.
          theme: ThemeData(fontFamily: 'Manrope'),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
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

  /// Fails unless the Due date row fits the width it was mounted at: the
  /// label on one line, the date button and the × inside the row, and
  /// nothing failing to lay out.
  ///
  /// Measured, not inferred from an exception: a label squeezed to no width
  /// at all lays out without one.
  void expectDueDateRowIntact(WidgetTester tester) {
    final row = tester.getRect(find.byKey(const Key('guided_row_due')));

    final label = tester.renderObject<RenderBox>(find.text('Due date'));
    // The width the label needs on a single line: laid out any narrower, it
    // has been broken over several.
    final oneLineWidth = label.getMaxIntrinsicWidth(double.infinity);
    expect(
      label.size.width,
      greaterThanOrEqualTo(oneLineWidth - 0.5),
      reason: 'the "Due date" label is laid out on one line',
    );

    void expectInside(String what, Finder finder) {
      final rect = tester.getRect(finder);
      expect(
        rect.left >= row.left &&
            rect.top >= row.top &&
            rect.right <= row.right &&
            rect.bottom <= row.bottom,
        isTrue,
        reason: '$what is inside the row: $rect within $row',
      );
    }

    expectInside(
      'the date button',
      find.ancestor(
        of: find.text('Dec 20, 2026'),
        matching: find.byWidgetPredicate((w) => w is OutlinedButton),
      ),
    );
    expectInside('the ×', find.byTooltip('Clear date'));
    expect(tester.takeException(), isNull, reason: 'the row lays out');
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
    await mountAtFiling(tester, next.copyWith(dueDate: DateTime(2026, 12, 20)));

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

  testWidgets('the Due date row keeps its label on a 320dp screen', (
    tester,
  ) async {
    await mountAtFiling(
      tester,
      next.copyWith(dueDate: DateTime(2026, 12, 20)),
      size: const Size(320, 1800),
    );
    expectDueDateRowIntact(tester);
  });

  testWidgets('the Due date row keeps its label on a 360dp screen', (
    tester,
  ) async {
    await mountAtFiling(
      tester,
      next.copyWith(dueDate: DateTime(2026, 12, 20)),
      size: const Size(360, 1800),
    );
    expectDueDateRowIntact(tester);
  });

  testWidgets('the Due date row lays out on a 320dp screen at double text', (
    tester,
  ) async {
    await mountAtFiling(
      tester,
      next.copyWith(dueDate: DateTime(2026, 12, 20)),
      size: const Size(320, 1800),
      textScale: 2.0,
    );
    expectDueDateRowIntact(tester);
  });

  testWidgets('a due date on S14 lands on the Outcome', (tester) async {
    await mountAtFiling(tester, next.copyWith(dueDate: DateTime(2026, 12, 20)));
    expect(find.text('Dec 20, 2026'), findsOneWidget);

    await fileIt(tester, 'Filed to Next Action');
    // Stored as a UTC instant; the due day is the local one.
    final dueDate = (await db.select(db.todos).get()).single.dueDate!.toLocal();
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
