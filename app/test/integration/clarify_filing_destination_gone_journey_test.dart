/// The clarify card says when a filing did not happen (issue #1418).
///
/// A Folder can be deleted while the picker is open — a sync from another
/// Device does it. The card then says that nothing was filed, and the
/// Outcome keeps the Folder it had, the way Outcome detail and the bulk
/// filing actions already do.
library;

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/clarify_mode.dart';
import 'package:jeeves/providers/clarify_mode_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/clarify_card.dart';
import 'package:jeeves/widgets/filing_report.dart';
import 'package:jeeves/widgets/project_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

/// The clarify card in its one-to-one shape, so the card does not reach for
/// the synced preferences a live watch would keep open.
class _OneToOneClarifyMode extends ClarifyModeNotifier {
  @override
  ClarifyMode build() => ClarifyMode.oneToOne;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}

/// Reads through a real-async turn: a Drift query awaited inside `testWidgets`
/// would otherwise wait on a clock that never ticks (docs/TESTING.md).
Future<T> _real<T>(WidgetTester tester, Future<T> Function() body) async {
  final result = await tester.runAsync(body);
  return result as T;
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  Future<void> insertOutcome() async {
    final now = DateTime.now();
    await db.into(db.todos).insert(TodosCompanion(
          id: const Value('o1'),
          title: const Value('Read a book'),
          userId: const Value('local'),
          intent: const Value('next'),
          createdAt: Value(now),
          updatedAt: Value(now),
        ));
  }

  Future<void> insertTag(String id, String type) async {
    await db.tagDao.upsertTag(TagsCompanion(
      id: Value(id),
      name: Value(id),
      type: Value(type),
      userId: const Value('local'),
    ));
  }

  Future<void> insertCapture() async {
    final now = DateTime.now();
    await db.captureDao.insertCapture(CapturesCompanion(
          id: const Value('c1'),
          title: const Value('Buy milk'),
          userId: const Value('local'),
          createdAt: Value(now),
          updatedAt: Value(now),
        ));
  }

  /// The Folders the Outcome is filed under.
  Future<Set<String>> linksOfOutcome() async {
    final rows = await db.select(db.todoTags).get();
    return {for (final r in rows.where((r) => r.todoId == 'o1')) r.tagId};
  }

  /// The Folders the Capture is hinted into.
  Future<Set<String>> hintsOfCapture() async =>
      await db.captureDao.tagHintIdsForCapture('c1');

  /// Mounts the clarify card over a real in-memory store.
  Future<void> pumpClarifyCard(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          clarifyModeProvider.overrideWith(() => _OneToOneClarifyMode()),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: ClarifyCard.forOutcome(todoId: 'o1'),
          ),
        ),
      ),
    );
    await _settle(tester);
  }

  /// Mounts the clarify card over a Capture, whose Folder is a hint that
  /// seeds the Outcome it is clarified into.
  Future<void> pumpCaptureClarifyCard(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          clarifyModeProvider.overrideWith(() => _OneToOneClarifyMode()),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: ClarifyCard.forCapture(
              captureId: 'c1',
              tagSection: ClarifyTagSection.editablePickers,
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
  }

  Finder rowIn(String name) => find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text(name),
      );

  /// Opens the picker, deletes [goneId] as a sync landing would, then taps
  /// that row in the list the dialog captured on opening.
  Future<void> pickAfterDeleting(WidgetTester tester, String goneId) async {
    await tester.tap(find.byType(ProjectPickerWidget));
    await tester.pumpAndSettle();
    await _real(tester, () => db.tagDao.deleteTag(goneId));
    await tester.tap(rowIn(goneId));
    await _settle(tester);
  }

  void expectNoFilingReport() {
    expect(find.byKey(filingDestinationGoneSnackBarKey), findsNothing);
    expect(find.byKey(filingFailedSnackBarKey), findsNothing);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }

  testWidgets('a Folder that has gone is reported and the Outcome stays put',
      (tester) async {
    await insertOutcome();
    await insertTag('folder-a', 'project');
    await insertTag('folder-b', 'project');
    await db.tagDao.enforceSingleProject('o1', 'local', 'folder-a');
    await pumpClarifyCard(tester);
    try {
      await pickAfterDeleting(tester, 'folder-b');

      expect(find.byKey(filingDestinationGoneSnackBarKey), findsOneWidget);
      expect(find.byKey(filingFailedSnackBarKey), findsNothing);
      expect(await _real(tester, linksOfOutcome), {'folder-a'});
      expect(find.text('folder-a'), findsOneWidget,
          reason: 'the card still reads the Folder the Outcome is in');
    } finally {
      await finish(tester);
    }
  });

  testWidgets('choosing the Folder the Outcome is already in says nothing',
      (tester) async {
    await insertOutcome();
    await insertTag('folder-a', 'project');
    await db.tagDao.enforceSingleProject('o1', 'local', 'folder-a');
    await pumpClarifyCard(tester);
    try {
      await tester.tap(find.byType(ProjectPickerWidget));
      await tester.pumpAndSettle();
      await tester.tap(rowIn('folder-a'));
      await _settle(tester);

      expectNoFilingReport();
      expect(await _real(tester, linksOfOutcome), {'folder-a'});
    } finally {
      await finish(tester);
    }
  });

  testWidgets('filing into a live Folder moves the Outcome and says nothing',
      (tester) async {
    await insertOutcome();
    await insertTag('folder-a', 'project');
    await insertTag('folder-b', 'project');
    await db.tagDao.enforceSingleProject('o1', 'local', 'folder-a');
    await pumpClarifyCard(tester);
    try {
      await tester.tap(find.byType(ProjectPickerWidget));
      await tester.pumpAndSettle();
      await tester.tap(rowIn('folder-b'));
      await _settle(tester);

      expectNoFilingReport();
      expect(await _real(tester, linksOfOutcome), {'folder-b'});
    } finally {
      await finish(tester);
    }
  });

  testWidgets('a Folder that has gone is reported and the Capture keeps its '
      'Folder', (tester) async {
    await insertCapture();
    await insertTag('folder-a', 'project');
    await insertTag('folder-b', 'project');
    await db.captureDao.assignProjectHint('c1', 'folder-a', 'local');
    await pumpCaptureClarifyCard(tester);
    try {
      await pickAfterDeleting(tester, 'folder-b');

      expect(find.byKey(filingDestinationGoneSnackBarKey), findsOneWidget);
      expect(find.byKey(filingFailedSnackBarKey), findsNothing);
      expect(await _real(tester, hintsOfCapture), {'folder-a'});
      expect(find.text('folder-a'), findsOneWidget,
          reason: 'the card still reads the Folder the Capture is in');
    } finally {
      await finish(tester);
    }
  });

  testWidgets('hinting a Capture into a live Folder moves the hint and says '
      'nothing', (tester) async {
    await insertCapture();
    await insertTag('folder-a', 'project');
    await insertTag('folder-b', 'project');
    await db.captureDao.assignProjectHint('c1', 'folder-a', 'local');
    await pumpCaptureClarifyCard(tester);
    try {
      await tester.tap(find.byType(ProjectPickerWidget));
      await tester.pumpAndSettle();
      await tester.tap(rowIn('folder-b'));
      await _settle(tester);

      expectNoFilingReport();
      expect(await _real(tester, hintsOfCapture), {'folder-b'});
    } finally {
      await finish(tester);
    }
  });
}
