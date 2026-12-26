/// Every routing bar asks for the Sublist when an Outcome goes to Someday
/// (issue #1521), not only the clarify card's.
///
/// The bars are pumped with the same `include` / `except` sets the ceremonies
/// pass, and the re-clarify prompt is opened as a whole, so a surface that
/// stops asking fails here.
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/tag_dao.dart' show sublistTagType;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/widgets/process_to_handlers.dart';
import 'package:jeeves/widgets/reclarify_prompt_sheet.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// A routing bar as one ceremony configures it.
typedef _Bar = ({
  String surface,
  Set<ProcessAction> include,
  Set<ProcessAction> except,
});

const _bars = <_Bar>[
  (
    surface: 'Daily Planning re-clarify',
    include: {ProcessAction.keep},
    except: {},
  ),
  (
    surface: 'Weekly Review Next',
    include: {ProcessAction.keep, ProcessAction.reclarify},
    except: {ProcessAction.next, ProcessAction.nextActionDialog},
  ),
  (
    surface: 'Weekly Review Waiting For',
    include: {ProcessAction.keep, ProcessAction.reclarify},
    except: {ProcessAction.waitingFor},
  ),
];

Future<Todo> _insertOutcome(GtdDatabase db, {required String id}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(
        TodosCompanion(
          id: Value(id),
          title: const Value('Read a book'),
          intent: const Value('next'),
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

Future<void> _insertSublist(
  GtdDatabase db, {
  required String id,
  required String name,
}) async {
  await db.tagDao.upsertTag(
    TagsCompanion(
      id: Value(id),
      name: Value(name),
      type: const Value(sublistTagType),
      userId: const Value(_userId),
    ),
  );
}

Future<String?> _sublistOf(GtdDatabase db, String outcomeId) async {
  final links = await db.tagDao.sublistOfOutcomes({outcomeId});
  return links[outcomeId];
}

Widget _app(GtdDatabase db, Widget body) => ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        personTagsProvider.overrideWith((_) => Stream.value(const <Tag>[])),
      ],
      child: MaterialApp(home: Scaffold(body: body)),
    );

/// Opens the re-clarify prompt for [todo] and records what it resolves to.
Future<List<ProcessAction?>> _openPrompt(
  WidgetTester tester,
  GtdDatabase db,
  Todo todo,
) async {
  final results = <ProcessAction?>[];
  await tester.pumpWidget(
    _app(
      db,
      Builder(
        builder: (context) => Center(
          child: ElevatedButton(
            onPressed: () async {
              results.add(await ReclarifyPromptSheet.show(context, todo));
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return results;
}

Future<void> _deferToSomeday(WidgetTester tester) async {
  await tester.tap(find.text('Defer'));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('defer_chooser_someday')));
  await tester.pumpAndSettle();
  await drainRealAsync(tester);
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  setUp(() => db = GtdDatabase(NativeDatabase.memory()));
  tearDown(() async => db.close());

  testWidgets('the re-clarify prompt files a deferred Outcome in the chosen '
      'Sublist', (tester) async {
    final todo = await _insertOutcome(db, id: 'o1');
    await _insertSublist(db, id: 'sub-books', name: 'Books to read');
    final results = await _openPrompt(tester, db, todo);

    await _deferToSomeday(tester);
    expect(find.text('Move to Sublist'), findsOneWidget);
    await tester.tap(find.text('Books to read'));
    await tester.pumpAndSettle();
    await drainRealAsync(tester);

    expect((await db.todoDao.getTodo('o1'))?.intent, 'maybe');
    expect(await _sublistOf(db, 'o1'), 'sub-books');
    expect(results, [ProcessAction.someday]);
    expect(find.byType(ReclarifyPromptSheet), findsNothing);
  });

  testWidgets('dismissing the chooser from the re-clarify prompt writes '
      'nothing', (tester) async {
    final todo = await _insertOutcome(db, id: 'o1');
    await _insertSublist(db, id: 'sub-books', name: 'Books to read');
    final results = await _openPrompt(tester, db, todo);

    await _deferToSomeday(tester);
    expect(find.text('Move to Sublist'), findsOneWidget);
    // The barrier tap dismisses the chooser only.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await drainRealAsync(tester);

    final row = await db.todoDao.getTodo('o1');
    expect(row?.intent, 'next');
    expect(row?.lastClarifiedAt, isNull);
    expect(await _sublistOf(db, 'o1'), isNull);
    expect(results, isEmpty);
    expect(find.byType(ReclarifyPromptSheet), findsOneWidget);
  });

  for (final bar in _bars) {
    testWidgets('${bar.surface}: Someday asks for the Sublist and reports '
        'someday', (tester) async {
      final todo = await _insertOutcome(db, id: 'o1');
      await _insertSublist(db, id: 'sub-books', name: 'Books to read');
      final routed = <ProcessAction>[];

      await tester.pumpWidget(
        _app(
          db,
          ProcessToHandlers(
            subject: OutcomeSubject(todo),
            include: bar.include,
            except: bar.except,
            onAfterRoute: (action) async => routed.add(action),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Someday'));
      await tester.pumpAndSettle();
      await drainRealAsync(tester);
      expect(find.text('Move to Sublist'), findsOneWidget);
      await tester.tap(find.text('Books to read'));
      await tester.pumpAndSettle();
      await drainRealAsync(tester);

      expect((await db.todoDao.getTodo('o1'))?.intent, 'maybe');
      expect(await _sublistOf(db, 'o1'), 'sub-books');
      expect(routed, [ProcessAction.someday]);
    });
  }

  // A host may rebuild a bar with its next item while a sheet is open over it.
  // The verdict belongs to the item that was tapped.
  group('the bar is given another subject while a sheet is open', () {
    /// Pumps one bar whose subject is whatever [subject] currently holds.
    Future<List<ProcessAction>> pumpReplaceable(
      WidgetTester tester,
      ValueNotifier<ClarifySubject> subject, {
      Set<ProcessAction> include = const {},
    }) async {
      final routed = <ProcessAction>[];
      await tester.pumpWidget(
        _app(
          db,
          ValueListenableBuilder<ClarifySubject>(
            valueListenable: subject,
            builder: (_, value, _) => ProcessToHandlers(
              subject: value,
              include: include,
              onAfterRoute: (action) async => routed.add(action),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return routed;
    }

    Future<void> pickBooks(WidgetTester tester) async {
      await tester.tap(find.text('Books to read'));
      await tester.pumpAndSettle();
      await drainRealAsync(tester);
    }

    Future<void> expectOnlyFirstFiled() async {
      expect((await db.todoDao.getTodo('o1'))?.intent, 'maybe');
      expect(await _sublistOf(db, 'o1'), 'sub-books');
      final other = await db.todoDao.getTodo('o2');
      expect(other?.intent, 'next');
      expect(other?.lastClarifiedAt, isNull);
      expect(await _sublistOf(db, 'o2'), isNull);
    }

    testWidgets('the Sublist chooser files the Outcome that was tapped', (
      tester,
    ) async {
      final first = await _insertOutcome(db, id: 'o1');
      final second = await _insertOutcome(db, id: 'o2');
      await _insertSublist(db, id: 'sub-books', name: 'Books to read');
      final subject = ValueNotifier<ClarifySubject>(OutcomeSubject(first));
      addTearDown(subject.dispose);
      final routed = await pumpReplaceable(tester, subject);

      await tester.tap(find.text('Someday'));
      await tester.pumpAndSettle();
      await drainRealAsync(tester);
      subject.value = OutcomeSubject(second);
      await tester.pumpAndSettle();
      await pickBooks(tester);

      await expectOnlyFirstFiled();
      // Reporting the route would advance the replacement card.
      expect(routed, isEmpty);
    });

    testWidgets('the Defer chooser files the Outcome that was tapped', (
      tester,
    ) async {
      final first = await _insertOutcome(db, id: 'o1');
      final second = await _insertOutcome(db, id: 'o2');
      await _insertSublist(db, id: 'sub-books', name: 'Books to read');
      final subject = ValueNotifier<ClarifySubject>(OutcomeSubject(first));
      addTearDown(subject.dispose);
      final routed = await pumpReplaceable(
        tester,
        subject,
        include: const {ProcessAction.deferUntilTime},
      );

      await tester.tap(find.text('Someday'));
      await tester.pumpAndSettle();
      subject.value = OutcomeSubject(second);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('defer_chooser_someday')));
      await tester.pumpAndSettle();
      await drainRealAsync(tester);
      await pickBooks(tester);

      await expectOnlyFirstFiled();
      expect(routed, isEmpty);
    });

    testWidgets('the Sublist chooser files the tapped Capture as it read at '
        'the tap', (tester) async {
      final first = await _insertCapture(db, id: 'c1', title: 'First');
      final second = await _insertCapture(db, id: 'c2', title: 'Second');
      await _insertSublist(db, id: 'sub-books', name: 'Books to read');
      // A host keeps one set of fields, which follow the item on screen.
      var fieldTitle = first.title;
      CaptureSubject subjectFor(Capture capture) => CaptureSubject(
        capture: capture,
        draft: () => ClarifyDraft(title: fieldTitle),
      );
      final subject = ValueNotifier<ClarifySubject>(subjectFor(first));
      addTearDown(subject.dispose);
      final routed = await pumpReplaceable(tester, subject);

      await tester.tap(find.text('Someday'));
      await tester.pumpAndSettle();
      await drainRealAsync(tester);
      fieldTitle = second.title;
      subject.value = subjectFor(second);
      await tester.pumpAndSettle();
      await pickBooks(tester);

      final filed = await db.select(db.todos).get();
      expect(filed.map((t) => (t.title, t.intent)), [('First', 'maybe')]);
      expect(await _sublistOf(db, filed.single.id), 'sub-books');
      expect((await db.captureDao.getCapture('c1'))?.clarifiedAt, isNotNull);
      expect((await db.captureDao.getCapture('c2'))?.clarifiedAt, isNull);
      expect(routed, isEmpty);
    });
  });
}
