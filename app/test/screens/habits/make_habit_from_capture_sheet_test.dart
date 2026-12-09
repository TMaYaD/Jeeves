/// Widget tests for the "Make it a Habit" sheet (#1065), on a real in-memory
/// database.
///
/// `habitListProvider` is overridden with a plain stream, as the docs' harness
/// trap prescribes: it is backed by a live Drift `watch()`, whose pending
/// timer keeps a widget test from ever settling. Store reads and writes inside
/// a test body go through `tester.runAsync`, the only thing that lets real
/// async complete under the fake clock.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/daos/habit_dao.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/habit_commitment.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/habits_provider.dart';
import 'package:jeeves/screens/habits/make_habit_from_capture_sheet.dart';

import '../../test_helpers.dart';

const _userId = 'local';

Future<void> _settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late String? popped;

  setUp(() async {
    db = GtdDatabase(NativeDatabase.memory());
    final now = DateTime.now();
    await db.captureDao.insertCapture(
      CapturesCompanion(
        id: const Value('c1'),
        title: const Value('Stretch every morning'),
        notes: const Value('Hips and back'),
        captureSource: const Value('manual'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ),
    );
    popped = null;
  });

  tearDown(() async => db.close());

  /// Pumps a host that opens the sheet and records what it popped.
  Future<void> openSheet(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          clockProvider.overrideWithValue(() => DateTime(2026, 12, 7, 9)),
          habitListProvider.overrideWith(
            (_) => Stream.value(const <HabitWithState>[]),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  popped = await showMakeHabitFromCaptureSheet(
                    context,
                    captureId: 'c1',
                    title: 'Stretch every morning',
                    notes: 'Hips and back',
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    await tester.tap(find.text('open'));
    await _settle(tester);
  }

  String textOf(WidgetTester tester, String key) =>
      tester.widget<TextField>(find.byKey(Key(key))).controller!.text;

  Future<List<Habit>> habits(WidgetTester tester) async =>
      (await tester.runAsync(() => db.select(db.habits).get()))!;

  Future<DateTime?> clarifiedAt(WidgetTester tester) => tester.runAsync<DateTime?>(
    () async => (await db.captureDao.getCapture('c1'))!.clarifiedAt,
  );

  /// The sheet has left the screen.
  ///
  /// A dismissal that does nothing also pops nothing, so the sheet's absence
  /// is what tells a dismissal apart from a sheet that stayed open.
  void expectSheetClosed(WidgetTester tester) {
    expect(find.byType(MakeHabitFromCaptureSheet), findsNothing);
  }

  testWidgets('opens prefilled with the title and notes', (tester) async {
    await openSheet(tester);

    expect(textOf(tester, 'make_habit_title'), 'Stretch every morning');
    expect(textOf(tester, 'make_habit_notes'), 'Hips and back');
  });

  testWidgets('confirm is disabled while the title is blank', (tester) async {
    await openSheet(tester);

    await tester.enterText(find.byKey(const Key('make_habit_title')), '   ');
    await _settle(tester);

    final confirm = tester.widget<FilledButton>(
      find.byKey(const Key('make_habit_confirm')),
    );
    expect(confirm.onPressed, isNull);
  });

  testWidgets(
      'a chosen Repeat and Anchor are written, and the sheet pops the new '
      'Habit id', (tester) async {
    await openSheet(tester);

    // Repeat → chosen weekdays, Monday and Wednesday.
    await tester.tap(find.byKey(const Key('make_habit_row_repeat')));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('repeat_chosen_weekdays')));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('weekday_1')));
    await tester.tap(find.byKey(const Key('weekday_3')));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('habit_sheet_done')));
    await _settle(tester);

    // Anchor → morning.
    await tester.tap(find.byKey(const Key('make_habit_row_anchor')));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('anchor_part_of_day')));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('anchor_part_morning')));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('habit_sheet_done')));
    await _settle(tester);

    await tester.tap(find.byKey(const Key('make_habit_confirm')));
    await _settle(tester);

    expect(popped, isNotNull);
    final written = await habits(tester);
    expect(written, hasLength(1));
    expect(written.single.id, popped);
    expect(written.single.title, 'Stretch every morning');
    expect(written.single.notes, 'Hips and back');
    expect(written.single.anchorKind, HabitAnchorKind.partOfDay.storedValue);
    expect(written.single.anchorPartOfDay, 'morning');
    final commitment = (await tester.runAsync(
      () => db.select(db.habitCommitments).get(),
    ))!;
    expect(
      commitment.single.repeatKind,
      HabitRepeatKind.chosenWeekdays.storedValue,
    );
    expect(commitment.single.chosenWeekdays, '[1,3]');
    expect(await clarifiedAt(tester), isNotNull);
  });

  testWidgets('Cancel writes nothing', (tester) async {
    await openSheet(tester);

    await tester.tap(find.byKey(const Key('make_habit_cancel')));
    await _settle(tester);

    expect(popped, isNull);
    expect(await habits(tester), isEmpty);
    expect(await clarifiedAt(tester), isNull);
    expectSheetClosed(tester);
  });

  testWidgets('a barrier tap writes nothing', (tester) async {
    await openSheet(tester);

    await tester.tapAt(const Offset(10, 10));
    await _settle(tester);

    expect(popped, isNull);
    expect(await habits(tester), isEmpty);
    expect(await clarifiedAt(tester), isNull);
    expectSheetClosed(tester);
  });

  testWidgets('system back writes nothing', (tester) async {
    await openSheet(tester);

    await tester.binding.handlePopRoute();
    await _settle(tester);

    expect(popped, isNull);
    expect(await habits(tester), isEmpty);
    expect(await clarifiedAt(tester), isNull);
    expectSheetClosed(tester);
  });

  testWidgets('a Capture clarified elsewhere pops null with nothing written',
      (tester) async {
    await tester.runAsync(
      () => db.captureDao.stampClarified('c1', at: DateTime.now()),
    );
    await openSheet(tester);

    await tester.tap(find.byKey(const Key('make_habit_confirm')));
    await _settle(tester);

    expect(popped, isNull);
    expect(await habits(tester), isEmpty);
    expectSheetClosed(tester);
  });
}
