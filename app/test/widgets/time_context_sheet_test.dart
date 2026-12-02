/// The Time context chip and sheet (#238) on the Daily Planning Outcome peek,
/// against the real stores. Pump fixed durations, never `pumpAndSettle` while a
/// stream is open (TESTING.md).
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/outcome_peek_sheet.dart';
import 'package:jeeves/widgets/time_context_sheet.dart';

import '../test_helpers.dart';

const _userId = 'local';

Future<Todo> _seedOutcome(GtdDatabase db, String id,
    {bool withAction = true}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: const Value('Ship the release'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  if (withAction) {
    await seedCurrentAction(db,
        outcomeId: id, text: 'do it', userId: _userId);
  }
  return (await db.todoDao.getTodo(id))!;
}

Widget _harness(GtdDatabase db, Todo todo) => ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => OutcomePeekSheet.show(context, todo),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

Future<void> _settle(WidgetTester tester) async {
  await tester.runAsync(() => pumpEventQueue());
  await tester.pump(const Duration(milliseconds: 400));
  await tester.runAsync(() => pumpEventQueue());
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.runAsync(() => pumpEventQueue());
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> _open(WidgetTester tester) async {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.tap(find.text('open'));
  await _settle(tester);
}

Future<String?> _stored(WidgetTester tester, GtdDatabase db) async {
  final row = await tester.runAsync(() => (db.select(db.actions)
        ..where((a) => a.role.equals('current')))
      .getSingle());
  return row!.timeContext;
}

/// A harness that opens the time sheet directly, so a caller can pass the
/// sheet's own options (issue #1234).
Widget _sheetHarness(GtdDatabase db) => ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  await showTimeContextSheet(
                    context,
                    current: TimeContext.create(days: {2})!,
                    offerClear: false,
                  );
                },
                child: const Text('open sheet'),
              ),
            ),
          ),
        ),
      ),
    );

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  setUp(() => db = GtdDatabase(NativeDatabase.memory()));
  tearDown(() async => db.close());

  testWidgets('setting weekdays saves, then Clear removes, without stamping',
      (tester) async {
    final todo = await _seedOutcome(db, 't1');
    await tester.pumpWidget(_harness(db, todo));
    await _open(tester);

    await tester.tap(find.byKey(const Key('time_context_chip')));
    await _settle(tester);
    expect(find.byKey(const Key('time_context_clear')), findsNothing);
    await tester.tap(find.byKey(const Key('time_context_day_2')));
    await tester.tap(find.byKey(const Key('time_context_day_4')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('time_context_save')));
    await _settle(tester);

    expect(await _stored(tester, db), '{"days":[2,4]}');
    expect(find.text('Tue, Thu'), findsOneWidget);
    final stamped = (await tester.runAsync(() => db.todoDao.getTodo('t1')))!;
    expect(stamped.lastClarifiedAt, todo.lastClarifiedAt);

    await tester.tap(find.byKey(const Key('time_context_chip')));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('time_context_clear')));
    await _settle(tester);
    expect(await _stored(tester, db), isNull);

    await _unmount(tester);
  });

  testWidgets('Save is disabled until something is set', (tester) async {
    final todo = await _seedOutcome(db, 't2');
    await tester.pumpWidget(_harness(db, todo));
    await _open(tester);

    await tester.tap(find.byKey(const Key('time_context_chip')));
    await _settle(tester);
    final save = tester
        .widget<FilledButton>(find.byKey(const Key('time_context_save')));
    expect(save.onPressed, isNull);

    await _unmount(tester);
  });

  testWidgets('an unreadable stored value shows and can be cleared',
      (tester) async {
    final todo = await _seedOutcome(db, 't3');
    await db.customStatement("UPDATE actions SET time_context = 'garbage'");
    await tester.pumpWidget(_harness(db, todo));
    await _open(tester);

    expect(find.text('Unreadable'), findsOneWidget);
    await tester.tap(find.byKey(const Key('time_context_chip')));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('time_context_clear')));
    await _settle(tester);
    expect(await _stored(tester, db), isNull);

    await _unmount(tester);
  });

  testWidgets('an Actionless Outcome shows no chip', (tester) async {
    final todo = await _seedOutcome(db, 't4', withAction: false);
    await tester.pumpWidget(_harness(db, todo));
    await _open(tester);

    expect(find.byKey(const Key('time_context_chip')), findsNothing);

    await _unmount(tester);
  });

  testWidgets(
      'a 23:30–24:00 window opens the end picker, saves and reopens',
      (tester) async {
    final todo = await _seedOutcome(db, 't6');
    await db.customStatement(
        "UPDATE actions SET time_context = "
        "'{\"days\":[1],\"start\":\"23:30\",\"end\":\"24:00\"}'");
    await tester.pumpWidget(_harness(db, todo));
    await _open(tester);

    await tester.tap(find.byKey(const Key('time_context_chip')));
    await _settle(tester);
    // The stored end is 24:00; TimeOfDay only takes hours 0-23, so the picker
    // has to open (at 23:59) rather than throw or show noon.
    await tester.tap(find.byKey(const Key('time_context_end')));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('OK'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('time_context_save')));
    await _settle(tester);

    expect(await _stored(tester, db),
        '{"days":[1],"start":"23:30","end":"23:59"}');

    await tester.tap(find.byKey(const Key('time_context_chip')));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('23:30'), findsWidgets);
    expect(find.text('23:59'), findsWidgets);

    await _unmount(tester);
  });

  testWidgets(
      'a stored From date beyond the one-year limit opens the picker without '
      'asserting, and cancelling keeps the stored value', (tester) async {
    final todo = await _seedOutcome(db, 't7');
    final far = DateTime.now().add(const Duration(days: 800));
    final farIso = '${far.year.toString().padLeft(4, '0')}-'
        '${far.month.toString().padLeft(2, '0')}-'
        '${far.day.toString().padLeft(2, '0')}';
    await db.customStatement(
        "UPDATE actions SET time_context = '{\"from\":\"$farIso\"}'");
    await tester.pumpWidget(_harness(db, todo));
    await _open(tester);

    await tester.tap(find.byKey(const Key('time_context_chip')));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('time_context_from')));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Cancel'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);

    expect(await _stored(tester, db), '{"from":"$farIso"}');

    await _unmount(tester);
  });

  testWidgets('offerClear: false hides Clear even with a current value (#1234)',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_sheetHarness(db));
    await tester.tap(find.text('open sheet'));
    await _settle(tester);

    expect(find.byKey(const Key('time_context_clear')), findsNothing);
    // The rest of the sheet is offered: only the Clear is withheld.
    expect(find.byKey(const Key('time_context_save')), findsOneWidget);

    await _unmount(tester);
  });
}
