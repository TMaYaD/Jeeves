/// The clarify card says when a filing did not happen (issue #1418).
///
/// A Folder can be deleted while the picker is open — a sync from another
/// Device does it. The card then says that nothing was filed, and the
/// Outcome keeps the Folder it had, the way Outcome detail and the bulk
/// filing actions already do.
library;

import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/daos/tag_dao.dart' show sublistTagType;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/clarify_mode.dart';
import 'package:jeeves/providers/clarify_mode_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/clarify_card.dart';
import 'package:jeeves/widgets/filing_report.dart';
import 'package:jeeves/widgets/process_to_handlers.dart' show ProcessAction;
import 'package:jeeves/widgets/project_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/sync/collection_codecs.dart' show todoTagsCollection;
import 'package:jeeves/sync/domain_op_capture.dart'
    show RecordingDomainOpCapture;

import '../helpers/clarify_card.dart' show tapClarifyCardButton;
import '../test_helpers.dart';

/// Holds the write a Folder pick fires, so a test can act while it is still
/// in flight.
///
/// The write is held at the insert that carries the new hint: the pick's
/// promise to the user is still open, which is the window the card has to
/// answer from its own draft rather than from the store.
class _HoldHintWrite extends QueryInterceptor {
  /// Set before the pick whose write should be held.
  bool armed = false;

  /// Completes when the held write reaches the gate.
  final reached = Completer<void>();
  final _gate = Completer<void>();

  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (armed && !reached.isCompleted && statement.contains('capture_tags')) {
      reached.complete();
      await _gate.future;
    }
    return super.runInsert(executor, statement, args);
  }
}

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
  late _HoldHintWrite hintGate;
  late RecordingDomainOpCapture opCapture;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    hintGate = _HoldHintWrite();
    opCapture = RecordingDomainOpCapture();
    db = GtdDatabase(
      NativeDatabase.memory().interceptWith(hintGate),
      opCapture: opCapture,
    );
  });
  tearDown(() {
    // A held write keeps its transaction open, so the gate opens before the
    // store closes.
    hintGate.release();
    return db.close();
  });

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
  Future<Set<String>> foldersOfOutcome(String outcomeId) async {
    final rows = await db.select(db.todoTags).get();
    return {for (final r in rows.where((r) => r.todoId == outcomeId)) r.tagId};
  }

  /// The Folders the Capture is hinted into.
  Future<Set<String>> hintsOfCapture() async =>
      await db.captureDao.tagHintIdsForCapture('c1');

  /// The Outcome the Capture was clarified into.
  Future<String> outcomeMintedFromCapture() async {
    final ids = await db.captureDao.outcomeIdsCreatedFrom('c1');
    expect(ids, hasLength(1));
    return ids.single;
  }

  /// The Outcomes the Capture was clarified into.
  Future<List<String>> outcomesMintedFromCapture() async =>
      await db.captureDao.outcomeIdsCreatedFrom('c1');

  /// Whether the Capture has reached a verdict.
  Future<bool> captureIsClarified() async =>
      (await db.captureDao.getCapture('c1'))?.clarifiedAt != null;

  /// The Sublist the Outcome is in, if any.
  Future<String?> sublistOfOutcome(String outcomeId) async =>
      (await db.tagDao.sublistOfOutcomes({outcomeId}))[outcomeId];

  /// The destination the Outcome is filed under.
  Future<String?> intentOfOutcome(String outcomeId) async =>
      (await db.todoDao.getTodo(outcomeId))?.intent;

  /// Mounts the clarify card over a real in-memory store.
  ///
  /// [onAfterRoute] is the host's hook, so a test can see whether the card
  /// reported a route.
  Future<void> pumpClarifyCard(
    WidgetTester tester, {
    Future<void> Function(ProcessAction action)? onAfterRoute,
  }) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          clarifyModeProvider.overrideWith(() => _OneToOneClarifyMode()),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ClarifyCard.forOutcome(
              todoId: 'o1',
              onAfterRoute: onAfterRoute,
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
  }

  /// Mounts the clarify card over a Capture, whose Folder is a hint that
  /// seeds the Outcome it is clarified into.
  ///
  /// [height] grows the surface: the routing bar sits below the fields, so a
  /// tall surface keeps it in view and a tap needs no scroll.
  Future<void> pumpCaptureClarifyCard(
    WidgetTester tester, {
    double height = 1400,
  }) async {
    tester.view.physicalSize = Size(420, height);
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

  /// Waits for the held write to reach its gate.
  ///
  /// The write runs on the real event loop, so the test has to turn it: a
  /// pumped frame alone never does (docs/TESTING.md).
  Future<void> waitForHeldWrite(WidgetTester tester) async {
    for (var i = 0; i < 10 && !hintGate.reached.isCompleted; i++) {
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump(const Duration(milliseconds: 20));
    }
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
      expect(await _real(tester, () => foldersOfOutcome('o1')), {'folder-a'});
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
      expect(await _real(tester, () => foldersOfOutcome('o1')), {'folder-a'});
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
      expect(await _real(tester, () => foldersOfOutcome('o1')), {'folder-b'});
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

  testWidgets('a Capture that picks the Folder it already has says nothing',
      (tester) async {
    await insertCapture();
    await insertTag('folder-a', 'project');
    await db.captureDao.assignProjectHint('c1', 'folder-a', 'local');
    await pumpCaptureClarifyCard(tester);
    try {
      await tester.tap(find.byType(ProjectPickerWidget));
      await tester.pumpAndSettle();
      await tester.tap(rowIn('folder-a'));
      await _settle(tester);

      expectNoFilingReport();
      expect(await _real(tester, hintsOfCapture), {'folder-a'});
    } finally {
      await finish(tester);
    }
  });

  testWidgets('a Capture routed while its Folder pick is still in flight is '
      'filed in the picked Folder', (tester) async {
    await insertCapture();
    await insertTag('folder-a', 'project');
    await insertTag('folder-b', 'project');
    await db.captureDao.assignProjectHint('c1', 'folder-a', 'local');
    // A tall surface keeps the routing bar in view, so the route happens with
    // no scrolling in between.
    await pumpCaptureClarifyCard(tester, height: 3000);
    try {
      await tester.tap(find.byType(ProjectPickerWidget));
      await tester.pumpAndSettle();
      // The pick's write is held, so the card is asked to route while the
      // Folder it picked has not landed in the store yet.
      hintGate.armed = true;
      await tester.tap(rowIn('folder-b'));
      // The picker closes. A pumped frame never turns the real event loop,
      // so the write stays in flight.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await waitForHeldWrite(tester);
      expect(hintGate.reached.isCompleted, isTrue,
          reason: 'the pick write is still in flight');

      await tapClarifyCardButton(tester, 'Already done');
      hintGate.release();
      await _settle(tester);

      final outcomeId = await _real(tester, outcomeMintedFromCapture);
      expect(
        await _real(tester, () => foldersOfOutcome(outcomeId)),
        {'folder-b'},
        reason: 'the draft follows the tap, so the route reads the Folder '
            'that was picked',
      );
    } finally {
      hintGate.release();
      await finish(tester);
    }
  });

  testWidgets('a Capture refused a Folder routes in the Folder it had',
      (tester) async {
    await insertCapture();
    await insertTag('folder-a', 'project');
    await insertTag('folder-b', 'project');
    await db.captureDao.assignProjectHint('c1', 'folder-a', 'local');
    await pumpCaptureClarifyCard(tester, height: 3000);
    try {
      await pickAfterDeleting(tester, 'folder-b');

      expect(find.byKey(filingDestinationGoneSnackBarKey), findsOneWidget);

      // The Capture is routed. The Folder that has gone was not filed, so
      // the Outcome it mints carries the Folder the Capture had.
      await tapClarifyCardButton(tester, 'Next Action');
      await _settle(tester);
      await tester.tap(find.text('Save'));
      await _settle(tester);

      final outcomeId = await _real(tester, outcomeMintedFromCapture);
      expect(
        await _real(tester, () => foldersOfOutcome(outcomeId)),
        {'folder-a'},
      );
    } finally {
      await finish(tester);
    }
  });

  testWidgets('a refused Folder leaves the Folder the Capture was filed in',
      (tester) async {
    await insertCapture();
    await insertTag('folder-a', 'project');
    await insertTag('folder-b', 'project');
    await insertTag('folder-c', 'project');
    await db.captureDao.assignProjectHint('c1', 'folder-a', 'local');
    await pumpCaptureClarifyCard(tester, height: 3000);
    try {
      // The Capture is filed under a Folder of its own first, so the Folder
      // the card holds is one the store knows about.
      await tester.tap(find.byType(ProjectPickerWidget));
      await tester.pumpAndSettle();
      await tester.tap(rowIn('folder-c'));
      await _settle(tester);
      expect(await _real(tester, hintsOfCapture), {'folder-c'});

      // A Folder that has gone is then picked, and refused.
      await pickAfterDeleting(tester, 'folder-b');

      expect(find.byKey(filingDestinationGoneSnackBarKey), findsOneWidget);
      expect(await _real(tester, hintsOfCapture), {'folder-c'},
          reason: 'the refused Folder was not filed');

      // The Capture is routed. It keeps the Folder it was filed under: the
      // refused pick does not take the card's Folder away with it.
      await tapClarifyCardButton(tester, 'Next Action');
      await _settle(tester);
      await tester.tap(find.text('Save'));
      await _settle(tester);

      final outcomeId = await _real(tester, outcomeMintedFromCapture);
      expect(
        await _real(tester, () => foldersOfOutcome(outcomeId)),
        {'folder-c'},
        reason: 'the Outcome is filed in the Folder the Capture was in',
      );
    } finally {
      await finish(tester);
    }
  });

  testWidgets('a Capture that clears its Folder while a pick is in flight is '
      'filed in no Folder', (tester) async {
    await insertCapture();
    await insertTag('folder-a', 'project');
    await insertTag('folder-c', 'project');
    await db.captureDao.assignProjectHint('c1', 'folder-a', 'local');
    await pumpCaptureClarifyCard(tester, height: 3000);
    try {
      // A Folder is picked, and its write is held: the card holds the Folder
      // the user picked while the store still holds the one it had.
      await tester.tap(find.byType(ProjectPickerWidget));
      await tester.pumpAndSettle();
      hintGate.armed = true;
      await tester.tap(rowIn('folder-c'));
      await tester.pump();
      await waitForHeldWrite(tester);
      expect(hintGate.reached.isCompleted, isTrue,
          reason: "the pick's write is still in flight");

      // The user clears the Folder before that write lands.
      await tester.tap(find.byType(ProjectPickerWidget));
      await tester.pumpAndSettle();
      await tester.tap(rowIn('Remove folder'));
      await tester.pump();
      // The clear's write waits behind the pick's, so the pick is let go.
      hintGate.release();
      await _settle(tester);

      // The Capture is routed. It has no Folder: the clear took the Folder
      // the user picked away with it, and the one the store had was already
      // gone.
      await tapClarifyCardButton(tester, 'Next Action');
      await _settle(tester);
      await tester.tap(find.text('Save'));
      await _settle(tester);

      final outcomeId = await _real(tester, outcomeMintedFromCapture);
      expect(
        await _real(tester, () => foldersOfOutcome(outcomeId)),
        isEmpty,
        reason: 'the cleared Folder is not filed under',
      );
    } finally {
      hintGate.release();
      await finish(tester);
    }
  });

  testWidgets('an Outcome that picks the Sublist it is already in says nothing '
      'and stays in it', (tester) async {
    await insertOutcome();
    await insertTag('s1', sublistTagType);
    await insertTag('s2', sublistTagType);
    await db.tagDao.setSublistOfOutcome('o1', 'local', 's1');
    await pumpClarifyCard(tester);
    try {
      await tapClarifyCardButton(tester, 'Someday');
      await _settle(tester);
      expect(find.byKey(const Key('sublist_chooser_s1')), findsOneWidget);

      await tester.tap(find.byKey(const Key('sublist_chooser_s1')));
      await _settle(tester);

      expectNoFilingReport();
      expect(await _real(tester, () => intentOfOutcome('o1')), 'maybe');
      expect(await _real(tester, () => sublistOfOutcome('o1')), 's1');
    } finally {
      await finish(tester);
    }
  });

  testWidgets('the default list is never refused', (tester) async {
    await insertOutcome();
    await insertTag('s1', sublistTagType);
    await insertTag('s2', sublistTagType);
    await db.tagDao.setSublistOfOutcome('o1', 'local', 's1');
    await pumpClarifyCard(tester);
    try {
      await tapClarifyCardButton(tester, 'Someday');
      await _settle(tester);

      // The Sublist the Outcome was in is deleted while the chooser is open.
      await _real(tester, () => db.tagDao.deleteTag('s1'));
      await tester.tap(find.byKey(const Key('sublist_chooser_default')));
      await _settle(tester);

      expectNoFilingReport();
      expect(await _real(tester, () => intentOfOutcome('o1')), 'maybe');
      expect(await _real(tester, () => sublistOfOutcome('o1')), isNull);
    } finally {
      await finish(tester);
    }
  });

  testWidgets('a Capture that picks a gone Sublist is refused and mints '
      'nothing', (tester) async {
    await insertCapture();
    await insertTag('s1', sublistTagType);
    await insertTag('s2', sublistTagType);
    await pumpCaptureClarifyCard(tester);
    try {
      await tapClarifyCardButton(tester, 'Someday');
      await _settle(tester);

      // The Sublist the user picks is deleted while the chooser is open.
      await _real(tester, () => db.tagDao.deleteTag('s2'));
      await tester.tap(find.byKey(const Key('sublist_chooser_s2')));
      await _settle(tester);

      expect(find.byKey(filingDestinationGoneSnackBarKey), findsOneWidget);
      expect(await _real(tester, outcomesMintedFromCapture), isEmpty,
          reason: 'no Outcome was minted');
      expect(await _real(tester, captureIsClarified), isFalse,
          reason: 'the Capture is still in the Inbox');
    } finally {
      await finish(tester);
    }
  });

  testWidgets('a Sublist that has gone is reported and the Outcome is left '
      'where it was', (tester) async {
    await insertOutcome();
    await insertTag('s1', sublistTagType);
    await insertTag('s2', sublistTagType);
    await db.tagDao.setSublistOfOutcome('o1', 'local', 's1');
    final routed = <ProcessAction>[];
    await pumpClarifyCard(
      tester,
      onAfterRoute: (action) async => routed.add(action),
    );
    try {
      await tapClarifyCardButton(tester, 'Someday');
      await _settle(tester);

      // The Sublist the user picks is deleted while the chooser is open.
      await _real(tester, () => db.tagDao.deleteTag('s2'));
      await tester.tap(find.byKey(const Key('sublist_chooser_s2')));
      await _settle(tester);

      expect(find.byKey(filingDestinationGoneSnackBarKey), findsOneWidget);
      expect(routed, isEmpty, reason: 'nothing was routed');
      expect(await _real(tester, () => intentOfOutcome('o1')), 'next');
      expect(await _real(tester, () => sublistOfOutcome('o1')), 's1');
    } finally {
      await finish(tester);
    }
  });

  testWidgets('a Folder hint deleted while the card is open is dropped, and '
      'the Outcome is made with no Folder', (tester) async {
    await insertCapture();
    await insertTag('folder-a', 'project');
    await db.captureDao.assignProjectHint('c1', 'folder-a', 'local');
    await pumpCaptureClarifyCard(tester, height: 3000);
    try {
      // The Folder is deleted while the card is open — a sync from another
      // Device does it. The card's draft still names it.
      await _real(tester, () => db.tagDao.deleteTag('folder-a'));

      await tapClarifyCardButton(tester, 'Next Action');
      await _settle(tester);
      await tester.tap(find.text('Save'));
      await _settle(tester);

      final outcomeId = await _real(tester, outcomeMintedFromCapture);
      expect(
        await _real(tester, () => foldersOfOutcome(outcomeId)),
        isEmpty,
        reason: 'the Outcome is made with no Folder',
      );
      expect(
        opCapture
            .forCollection(todoTagsCollection)
            .where((op) => op.fields['tag_id'] == 'folder-a'),
        isEmpty,
        reason: 'no op names the Folder that has gone',
      );
    } finally {
      await finish(tester);
    }
  });

  testWidgets('a live Folder hint still files the new Outcome in it',
      (tester) async {
    await insertCapture();
    await insertTag('folder-a', 'project');
    await db.captureDao.assignProjectHint('c1', 'folder-a', 'local');
    await pumpCaptureClarifyCard(tester, height: 3000);
    try {
      await tapClarifyCardButton(tester, 'Next Action');
      await _settle(tester);
      await tester.tap(find.text('Save'));
      await _settle(tester);

      final outcomeId = await _real(tester, outcomeMintedFromCapture);
      expect(
        await _real(tester, () => foldersOfOutcome(outcomeId)),
        {'folder-a'},
      );
      expect(
        opCapture
            .forCollection(todoTagsCollection)
            .where((op) => op.fields['tag_id'] == 'folder-a'),
        hasLength(1),
        reason: 'the link travels to the peers',
      );
    } finally {
      await finish(tester);
    }
  });
}
