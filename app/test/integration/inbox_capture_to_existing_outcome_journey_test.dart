/// Journey: add an Inbox Capture to an existing Outcome as a note (#1191).
///
/// The real app router, the real Inbox clarify screen and a real in-memory
/// database, so the whole gesture is exercised: open the Capture, find the
/// Outcome, look at the editable draft, back out, come back, reword and save.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/clarify_mode.dart';
import 'package:jeeves/providers/clarify_mode_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';

import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

const _userId = 'local';

/// An instant well before anything this journey writes, so the Outcome can
/// never share a timestamp with the link that later claims it.
final _seededAt = DateTime.utc(2026, 1, 1, 9);

Future<void> settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    final now = DateTime.now();
    await db.captureDao.insertCapture(CapturesCompanion(
      id: const Value('c1'),
      title: const Value('Try the cork underlay'),
      notes: const Value('6 mm sheet'),
      userId: const Value(_userId),
      createdAt: Value(now),
      updatedAt: Value(now),
    ));
    await db.todoDao.insertOutcome(
      id: 'o1',
      title: 'Floor the hallway',
      userId: _userId,
      notes: 'Measured: 12 m2',
      now: _seededAt,
    );
    container = ProviderContainer(
      overrides: [
        ...pinAllOnOneScreen,databaseProvider.overrideWithValue(db)],
    );
    await container.read(syncedPreferencesProvider.future);
  });

  tearDown(() async => db.close());

  Future<void> openInbox(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    appRouter.go('/inbox');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: appRouter),
      ),
    );
    await settle(tester);
  }

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => pumpEventQueue());
    container.dispose();
    await tester.pump(const Duration(milliseconds: 10));
  }

  /// Taps the card's destination and searches for an Outcome, leaving the
  /// matches on screen.
  Future<void> searchOutcomes(WidgetTester tester, String query) async {
    await tester.scrollUntilVisible(
      find.text('Add to an existing Outcome'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Add to an existing Outcome'));
    await tester.pump();
    await tester.tap(find.text('Add to an existing Outcome'));
    await settle(tester);

    await tester.enterText(
      find.byKey(const Key('outcome_picker_search')),
      query,
    );
    await settle(tester);
  }

  /// Searches for the Outcome and picks it, so the draft page is on screen.
  Future<void> openDraftFor(WidgetTester tester, String query) async {
    await searchOutcomes(tester, query);
    await tester.tap(find.byKey(const Key('outcome_match_o1')));
    await settle(tester);
  }

  String draftText(WidgetTester tester) => tester
      .widget<TextField>(find.byKey(const Key('capture_note_draft')))
      .controller!
      .text;

  testWidgets('a Capture joins an existing Outcome as an editable note',
      (tester) async {
    await openInbox(tester);
    try {
      await tester.tap(find.text('Try the cork underlay'));
      await settle(tester);

      // --- the draft, and backing out of it --------------------------------
      await openDraftFor(tester, 'hallway');
      expect(draftText(tester),
          'Measured: 12 m2\n\nTry the cork underlay\n6 mm sheet');

      await tester.tap(find.byKey(appTitleBarLeadingKey));
      await settle(tester);

      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);
      expect((await db.todoDao.getTodo('o1'))!.notes, 'Measured: 12 m2');
      expect(await db.captureDao.outcomeIdsForCapture('c1'), isEmpty);

      // --- again, reworded, and saved --------------------------------------
      await openDraftFor(tester, 'hallway');
      await tester.enterText(
        find.byKey(const Key('capture_note_draft')),
        'Measured: 12 m2\n\nCork underlay, 6 mm, from the hardware place',
      );
      await tester.tap(find.text('Save'));
      await settle(tester);

      final outcome = await db.todoDao.getTodo('o1');
      expect(outcome!.notes,
          'Measured: 12 m2\n\nCork underlay, 6 mm, from the hardware place');
      expect(await db.select(db.todos).get(), hasLength(1),
          reason: 'no new Outcome was created');
      final capture = await db.captureDao.getCapture('c1');
      expect(capture!.clarifiedAt, isNotNull);
      expect(capture.title, 'Try the cork underlay',
          reason: "the Capture's own text is never written (ADR-0023)");
      expect(capture.notes, '6 mm sheet');

      // The Capture has left the Inbox.
      expect(find.text('Try the cork underlay'), findsNothing);

      // --- the Outcome shows the note and its provenance -------------------
      appRouter.go('/task/o1');
      await settle(tester);

      expect(find.text('Captured from 1 capture'), findsOneWidget);
      final section = find.byKey(const Key('captured_from_section'));
      await tester.ensureVisible(section);
      await tester.pump();
      await tester.tap(section);
      await settle(tester);
      expect(find.text('Try the cork underlay'), findsWidgets);
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('the picker finds an Outcome whose title differs in case '
      'outside ASCII', (tester) async {
    // Seeded here, not in setUp: the journey above counts every Outcome.
    await db.todoDao.insertOutcome(
      id: 'o2',
      title: 'Über receipts',
      userId: _userId,
      now: _seededAt,
    );
    await openInbox(tester);
    try {
      await tester.tap(find.text('Try the cork underlay'));
      await settle(tester);

      await searchOutcomes(tester, 'über');

      expect(find.byKey(const Key('outcome_match_o2')), findsOneWidget);
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('in the several-Outcomes mode the same result is reachable',
      (tester) async {
    await tester.runAsync(
      () => container
          .read(clarifyModeProvider.notifier)
          .setMode(ClarifyMode.nToM),
    );
    await openInbox(tester);
    try {
      await tester.tap(find.text('Try the cork underlay'));
      await settle(tester);

      await openDraftFor(tester, 'hallway');
      await tester.tap(find.text('Save'));
      await settle(tester);

      // Saving writes the notes and the link; in this mode only the user's
      // own verdict ends the clarify act.
      expect((await db.todoDao.getTodo('o1'))!.notes,
          'Measured: 12 m2\n\nTry the cork underlay\n6 mm sheet');
      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNull);

      await tester.tap(find.text('Done with this Capture'));
      await settle(tester);

      expect((await db.captureDao.getCapture('c1'))!.clarifiedAt, isNotNull);
      expect(await db.select(db.todos).get(), hasLength(1),
          reason: 'no new Outcome was created');
      expect(find.text('Try the cork underlay'), findsNothing,
          reason: 'the Capture has left the Inbox');
    } finally {
      await closeApp(tester);
    }
  });
}
