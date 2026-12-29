/// Widget tests for [showWaitingForPicker] — the one place a route to Waiting
/// For opens the Person picker (issue #1519).
///
/// The helper only collects: it never writes. These drive it through a caller
/// that keeps the result and performs its own write afterwards, the shape
/// every real callsite has.
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/follow_up_change.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/widgets/person_tag_picker.dart';
import 'package:jeeves/widgets/waiting_for_picker.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';

GtdDatabase _openInMemory() => GtdDatabase(NativeDatabase.memory());

Future<Todo> _insertTodo(GtdDatabase db, {required String id}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: const Value('Task'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  return (await db.todoDao.getTodo(id))!;
}

Future<void> _insertPersonTag(
  GtdDatabase db, {
  required String id,
  required String name,
}) async {
  await db.tagDao.upsertTag(TagsCompanion(
    id: Value(id),
    name: Value(name),
    type: const Value('person'),
    userId: const Value(_userId),
  ));
}

Tag _personTag(String id, String name) => Tag(
      id: id,
      name: name,
      type: 'person',
      userId: _userId,
    );

TimeWindow _timeWindow(String id, String name) => TimeWindow(
      id: id,
      userId: _userId,
      name: name,
      hours: '[{"day":2,"start":"09:00","end":"12:00"}]',
      createdAt: DateTime.utc(2026, 7, 1),
    );

/// What the caller observed when the picker returned.
class _Observed {
  PersonPickerResult? result;
  bool called = false;
}

/// A page that opens the picker and keeps the result — the caller shape.
class _CallerPage extends StatelessWidget {
  const _CallerPage({
    required this.observed,
    this.currentPeople = const [],
    this.currentFollowUpDate,
    this.currentTimeWindows = const {},
    this.outcomeCount = 1,
    this.followUpDatesDiffer = false,
  });

  final _Observed observed;
  final List<Tag> currentPeople;
  final DateTime? currentFollowUpDate;
  final Map<String, TimeWindow> currentTimeWindows;
  final int outcomeCount;
  final bool followUpDatesDiffer;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ElevatedButton(
          onPressed: () async {
            final picked = await showWaitingForPicker(
              context,
              currentPeople: currentPeople,
              currentFollowUpDate: currentFollowUpDate,
              currentTimeWindows: currentTimeWindows,
              outcomeCount: outcomeCount,
              followUpDatesDiffer: followUpDatesDiffer,
            );
            if (!context.mounted) return;
            observed
              ..called = true
              ..result = picked;
          },
          child: const Text('Waiting For'),
        ),
      ),
    );
  }
}

Widget _harness(
  GtdDatabase db, {
  required _Observed observed,
  List<Tag> currentPeople = const [],
  DateTime? currentFollowUpDate,
  bool followUpDatesDiffer = false,
  List<Tag> personTags = const [],
  Map<String, TimeWindow> currentTimeWindows = const {},
  int outcomeCount = 1,
  // The app's clock. Passed by the tests that assert on a day counted from
  // today, so the app and the expectation share one reading.
  DateTime Function()? clock,
}) {
  return ProviderScope(
    overrides: [
      if (clock != null) clockProvider.overrideWithValue(clock),
      databaseProvider.overrideWithValue(db),
      // Single-value stream: drift's StreamQueryStore leaves a pending timer
      // behind on dispose, which fails the test.
      personTagsProvider.overrideWith((ref) => Stream.value(personTags)),
    ],
    child: MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => _CallerPage(
                    observed: observed,
                    currentPeople: currentPeople,
                    currentFollowUpDate: currentFollowUpDate,
                    currentTimeWindows: currentTimeWindows,
                    outcomeCount: outcomeCount,
                    followUpDatesDiffer: followUpDatesDiffer,
                  ),
                ),
              ),
              child: const Text('Open caller'),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Walks from the harness root to an open picker.
Future<void> _openPicker(WidgetTester tester) async {
  await tester.tap(find.text('Open caller'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Waiting For'));
  await tester.pumpAndSettle();
}

/// The confirm button is a [FilledButton] labelled "Done".
Future<void> _tapDone(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(FilledButton, 'Done'));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() => db = _openInMemory());
  tearDown(() async => db.close());

  group('showWaitingForPicker', () {
    testWidgets('Done does nothing until a Person is ticked', (tester) async {
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      final observed = _Observed();

      await tester.pumpWidget(_harness(
        db,
        observed: observed,
        personTags: [_personTag('alice', 'Alice')],
      ));
      await _openPicker(tester);

      // A Person is required: the confirm button is out of reach.
      final done = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Done'));
      expect(done.onPressed, isNull);

      await tester.tap(find.text('Alice'));
      await tester.pumpAndSettle();
      final enabled = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Done'));
      expect(enabled.onPressed, isNotNull);

      await _tapDone(tester);
      expect(observed.called, isTrue);
      expect(observed.result!.people, {'alice'});
    });

    testWidgets('a Person already on the Outcome is pre-ticked', (tester) async {
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      final observed = _Observed();

      await tester.pumpWidget(_harness(
        db,
        observed: observed,
        currentPeople: [_personTag('alice', 'Alice')],
        personTags: [_personTag('alice', 'Alice')],
      ));
      await _openPicker(tester);

      // Pre-ticked, so the confirm button is reachable straight away.
      final done = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Done'));
      expect(done.onPressed, isNotNull);

      await _tapDone(tester);
      expect(observed.result!.people, {'alice'});
    });

    testWidgets('the follow-up row is offered, with the current date on it',
        (tester) async {
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      final observed = _Observed();
      final existing = DateTime(2026, 12, 24);

      await tester.pumpWidget(_harness(
        db,
        observed: observed,
        currentFollowUpDate: existing,
        personTags: [_personTag('alice', 'Alice')],
      ));
      await _openPicker(tester);

      // The row carries the date the Outcome already had, not just any date.
      final row = find.byKey(const Key('follow-up-from'));
      expect(row, findsOneWidget);
      final localizations = MaterialLocalizations.of(tester.element(row));
      expect(
        find.text('Follow up from ${localizations.formatShortMonthDay(existing)}'),
        findsOneWidget,
      );

      // The date the Outcome already carried is left alone, so the result
      // carries no change.
      await tester.tap(find.text('Alice'));
      await tester.pumpAndSettle();
      await _tapDone(tester);
      expect(observed.result!.followUp, isNull);
    });

    testWidgets('a picked date comes back as a follow-up change',
        (tester) async {
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      final observed = _Observed();
      final now = DateTime(2026, 11, 23, 12);

      await tester.pumpWidget(_harness(
        db,
        observed: observed,
        personTags: [_personTag('alice', 'Alice')],
        clock: () => now,
      ));
      await _openPicker(tester);
      await tester.tap(find.text('Alice'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('follow-up-from')));
      await tester.pumpAndSettle();
      // The date picker opens on today; OK keeps it.
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Follow up from '), findsOneWidget);

      await _tapDone(tester);
      final followUp = observed.result!.followUp!;
      expect(followUp, isA<FollowUpChange>());
      expect(followUp.isRemoval, isFalse);
      expect(followUp.date, DateTime(now.year, now.month, now.day));
    });

    testWidgets('cancelling writes nothing', (tester) async {
      await _insertTodo(db, id: 't1');
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      final observed = _Observed();

      await tester.pumpWidget(_harness(
        db,
        observed: observed,
        personTags: [_personTag('alice', 'Alice')],
      ));
      await _openPicker(tester);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(observed.called, isTrue);
      expect(observed.result, isNull);
      await drainRealAsync(tester);
      expect(await db.todoDao.getPersonTagIdsForTodo('t1'), isEmpty);
    });
  });

  group('showWaitingForPicker — a named time window (#1579)', () {
    final line = find.byKey(const Key('follow-up-replaces-time-window'));

    Future<_Observed> open(
      WidgetTester tester, {
      Map<String, TimeWindow> windows = const {},
      int outcomeCount = 1,
    }) async {
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      final observed = _Observed();
      await tester.pumpWidget(_harness(
        db,
        observed: observed,
        personTags: [_personTag('alice', 'Alice')],
        currentTimeWindows: windows,
        outcomeCount: outcomeCount,
      ));
      await _openPicker(tester);
      return observed;
    }

    testWidgets('with no window there is no line', (tester) async {
      await open(tester);

      expect(line, findsNothing);
    });

    testWidgets('one Outcome: the line names the window', (tester) async {
      await open(tester,
          windows: {'t1': _timeWindow('w1', 'Tuesday mornings')});

      expect(
          find.text('Setting a follow-up date replaces the time window '
              '\u201cTuesday mornings\u201d.'),
          findsOneWidget);
    });

    testWidgets('several Outcomes: the line counts the ones with a window',
        (tester) async {
      await open(tester, outcomeCount: 3, windows: {
        't1': _timeWindow('w1', 'Tuesday mornings'),
        't2': _timeWindow('w2', 'Evenings'),
      });

      expect(
          find.text('Setting a follow-up date replaces the time window on 2 '
              'of the selected Outcomes.'),
          findsOneWidget);
    });

    testWidgets('a picked date says which windows the user was told about',
        (tester) async {
      final observed = await open(tester,
          windows: {'t1': _timeWindow('w1', 'Tuesday mornings')});

      await tester.tap(find.text('Alice'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('follow-up-from')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await _tapDone(tester);

      expect(observed.result!.followUp!.replacesTimeWindowIds, {'t1': 'w1'});
    });

    testWidgets('a long window name wraps on a 320 px screen', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await open(tester, windows: {'t1': _timeWindow('w1', 'w' * 100)});

      expect(line, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('showWaitingForPicker over dates that differ', () {
    Future<_Observed> open(WidgetTester tester,
        {DateTime Function()? clock}) async {
      await _insertPersonTag(db, id: 'alice', name: 'Alice');
      final observed = _Observed();
      await tester.pumpWidget(_harness(
        db,
        observed: observed,
        followUpDatesDiffer: true,
        personTags: [_personTag('alice', 'Alice')],
        clock: clock,
      ));
      await _openPicker(tester);
      await tester.tap(find.text('Alice'));
      await tester.pumpAndSettle();
      return observed;
    }

    Future<void> pickToday(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('follow-up-from')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
    }

    testWidgets('the row says so, and left alone changes nothing',
        (tester) async {
      final observed = await open(tester);

      expect(find.text('Follow-up dates differ'), findsOneWidget);
      expect(find.byKey(const Key('follow-up-clear')), findsOneWidget);
      await _tapDone(tester);
      expect(observed.result!.followUp, isNull);
    });

    testWidgets('cancelling the date picker changes nothing', (tester) async {
      final observed = await open(tester);

      await tester.tap(find.byKey(const Key('follow-up-from')));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
          of: find.byType(DatePickerDialog), matching: find.text('Cancel')));
      await tester.pumpAndSettle();

      expect(find.text('Follow-up dates differ'), findsOneWidget);
      await _tapDone(tester);
      expect(observed.result!.followUp, isNull);
    });

    testWidgets('clearing comes back as a removal', (tester) async {
      final observed = await open(tester);

      await tester.tap(find.byKey(const Key('follow-up-clear')));
      await tester.pumpAndSettle();

      expect(find.text('Follow-up dates differ'), findsNothing);
      await _tapDone(tester);
      expect(observed.result!.followUp!.isRemoval, isTrue);
    });

    testWidgets('a picked date comes back as that date', (tester) async {
      final now = DateTime(2026, 11, 23, 12);
      final observed = await open(tester, clock: () => now);

      await pickToday(tester);
      await _tapDone(tester);

      expect(observed.result!.followUp!.date,
          DateTime(now.year, now.month, now.day));
    });

    testWidgets('a picked date then cleared comes back as a removal',
        (tester) async {
      final observed = await open(tester);

      await pickToday(tester);
      await tester.tap(find.byKey(const Key('follow-up-clear')));
      await tester.pumpAndSettle();
      await _tapDone(tester);

      expect(observed.result!.followUp!.isRemoval, isTrue);
    });
  });

  group('followUpDateOf', () {
    test('an Outcome with no current Action has no follow-up date', () {
      expect(followUpDateOf(null), isNull);
    });

    test('an Action without a time context has no follow-up date', () async {
      await _insertTodo(db, id: 'a1');
      await seedCurrentAction(
        db,
        outcomeId: 'a1',
        text: 'Chase',
        userId: _userId,
      );
      final action = await db.actionDao.getCurrentAction('a1');
      expect(followUpDateOf(action), isNull);
    });

    test("an Action's time context carries the follow-up date", () async {
      await _insertTodo(db, id: 'a2');
      await seedCurrentAction(
        db,
        outcomeId: 'a2',
        text: 'Chase',
        userId: _userId,
      );
      final day = DateTime(2026, 12, 24);
      await db.actionDao.setTimeContext(
        'action-a2',
        TimeContext.create(fromDate: day),
      );
      final action = await db.actionDao.getCurrentAction('a2');
      expect(followUpDateOf(action), day);
    });
  });
}
