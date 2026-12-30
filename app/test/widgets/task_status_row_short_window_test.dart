/// Task detail's status menu scrolls in a short window, so every choice can be
/// reached (issue #1657).
library;

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/sync/domain_op_capture.dart';
import 'package:jeeves/widgets/person_tag_picker.dart';
import 'package:jeeves/widgets/task_status_row.dart';

import '../helpers/settle.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// A phone held sideways.
const _shortWindow = Size(800, 400);

/// A Waiting For Outcome, which is offered the most choices.
Future<(Todo, Tag)> _insertWaitingOutcome(GtdDatabase db) async {
  final now = DateTime.now();
  await db
      .into(db.todos)
      .insert(
        TodosCompanion(
          id: const Value('o1'),
          title: const Value('Read a book'),
          intent: const Value('next'),
          userId: const Value(_userId),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
  // One Person only: the picker is a separate sheet, and a long list of People
  // does not fit this window.
  final personId = await db.tagDao.createPersonTag('Alice', _userId);
  final people = await db.tagDao.getTagsByIds({personId});
  await db.todoDao.setPersonTagsForTodo('o1', {personId}, _userId);
  return ((await db.todoDao.getTodo('o1'))!, people.single);
}

Future<void> _openMenu(WidgetTester tester, GtdDatabase db) async {
  tester.view.physicalSize = _shortWindow;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final (todo, alice) = await _insertWaitingOutcome(db);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Scaffold(
          body: TaskStatusRow(todo: todo, tags: [alice]),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('status_pill')));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  setUp(() {
    db = GtdDatabase(
      NativeDatabase.memory(),
      opCapture: RecordingDomainOpCapture(),
    );
  });
  tearDown(() async => db.close());

  testWidgets('the menu lays out without overflow', (tester) async {
    await _openMenu(tester, db);

    expect(tester.takeException(), isNull);
    for (final label in [
      'Next Action',
      'Waiting For ›',
      'Someday',
      'Done',
      'Trash',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
  });

  final results = <String, Future<void> Function(WidgetTester)>{
    'Next Action': (tester) async {
      expect(await db.todoDao.getPersonTagIdsForTodo('o1'), isEmpty);
      expect((await db.todoDao.getTodo('o1'))?.intent, 'next');
    },
    'Waiting For ›': (tester) async {
      expect(find.byType(PersonSelectionBody), findsOneWidget);
    },
    'Someday': (tester) async {
      expect((await db.todoDao.getTodo('o1'))?.intent, 'maybe');
    },
    'Done': (tester) async {
      expect((await db.todoDao.getTodo('o1'))?.doneAt, isNotNull);
    },
    'Trash': (tester) async {
      expect((await db.todoDao.getTodo('o1'))?.intent, 'trash');
    },
  };

  for (final MapEntry(key: label, value: expectResult) in results.entries) {
    testWidgets('$label can be reached and tapped', (tester) async {
      await _openMenu(tester, db);

      final tile = find.text(label);
      // Scrolled by a drag, as a user would: moving the scroll position from
      // code would not prove that the menu can be scrolled.
      if (tile.hitTestable().evaluate().isEmpty) {
        await tester.drag(find.text('Set Status'), const Offset(0, -200));
        await tester.pumpAndSettle();
      }
      expect(tile.hitTestable(), findsOneWidget);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      await drainRealAsync(tester);

      expect(find.text('Set Status'), findsNothing);
      await expectResult(tester);

      if (label == 'Waiting For ›') {
        // Leave the picker, and let its watch on the People wind down.
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        await drainRealAsync(tester);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      }
    });
  }
}
