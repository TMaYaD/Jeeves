/// Journey: clarify an Inbox Capture that is already finished (#1068).
///
/// The real app router and the real Inbox clarify screen over an in-memory
/// database. Live Drift streams run, so the test pumps bounded frames instead
/// of `pumpAndSettle`.
///
/// "Already done" creates an Outcome that is already complete: one Outcome,
/// its Completion recorded, and no Action — there is no next step left to
/// take. The Capture itself is never written: it stays the raw record of what
/// was captured, title, notes and tag hints alike.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/clarify_mode.dart';
import 'package:jeeves/providers/clarify_mode_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/widgets/clarify_card.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';

import '../helpers/clarify_card.dart' show tapClarifyCardButton, pinAllOnOneScreen;
import '../test_helpers.dart';

const _userId = 'local';

/// Settles the tree and lets real async work finish.
///
/// The Inbox and the clarify screen read live drift streams, so
/// `pumpAndSettle` never reaches a quiet frame — a bounded drain is what the
/// other journeys over these very screens use (docs/TESTING.md).
Future<void> _settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The clarify card's own list — the one that scrolls.
Finder _cardScrollable() => find
    .descendant(of: find.byType(ClarifyCard), matching: find.byType(Scrollable))
    .first;

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    final now = DateTime.now();
    await db.captureDao.insertCapture(
      CapturesCompanion(
        id: const Value('c1'),
        title: const Value('Filed the tax return'),
        notes: const Value('Before the deadline'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ),
    );
    // Two tag hints the clarification must carry over.
    final area = await db.tagDao.findOrCreateTag('Home', 'area', _userId);
    final label = await db.tagDao.findOrCreateTag('home', 'context', _userId);
    await db.captureDao.assignTagHint('c1', area, _userId);
    await db.captureDao.assignTagHint('c1', label, _userId);
    container = ProviderContainer(
      overrides: [
        ...pinAllOnOneScreen,databaseProvider.overrideWithValue(db)],
    );
    await container.read(syncedPreferencesProvider.future);
  });

  tearDown(() async {
    await db.close();
  });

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
    await _settle(tester);
  }

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => pumpEventQueue());
    container.dispose();
    await tester.pump(const Duration(milliseconds: 10));
  }

  /// Opens the Capture's clarify screen from the Inbox.
  Future<void> openClarify(WidgetTester tester) async {
    await tester.tap(find.text('Filed the tax return'));
    await _settle(tester);
  }

  /// Scrolls the card's own list until [label] is in view, then taps it.
  ///
  /// [within] narrows the search to one control on the card. The card offers
  /// High, Medium and Low twice — once for Priority, once for energy — so a
  /// test that means one of them has to say which.
  Future<void> tapOnCard(WidgetTester tester, String label, {Finder? within}) async {
    final target = within == null
        ? find.text(label)
        : find.descendant(of: within, matching: find.text(label));
    for (var i = 0; i < 30 && target.evaluate().isEmpty; i++) {
      await tester.drag(_cardScrollable(), const Offset(0, -200));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(target, findsOneWidget,
        reason: 'the $label control never came into view');
    await tester.ensureVisible(target);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(target);
    await tester.pump(const Duration(milliseconds: 50));
  }

  /// Waits for a provider to answer, on the real event loop.
  Future<T> eventually<T>(
    WidgetTester tester,
    ProviderListenable<T> provider,
    bool Function(T) done,
  ) async {
    final sub = container.listen(provider, (_, _) {});
    try {
      for (var i = 0; i < 800; i++) {
        final value = sub.read();
        if (done(value)) return value;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      return sub.read();
    } finally {
      sub.close();
    }
  }

  /// The names of the tags attached to [outcomeId].
  Future<Set<String>> outcomeTagNames(String outcomeId) async {
    final joined = await (db.select(db.todoTags)
          ..where((t) => t.todoId.equals(outcomeId)))
        .get();
    if (joined.isEmpty) return const <String>{};
    final tags = await (db.select(db.tags)
          ..where((t) => t.id.isIn(joined.map((t) => t.tagId))))
        .get();
    return {for (final tag in tags) tag.name};
  }

  /// The Outcome rows in the database, read raw.
  Future<List<Todo>> todos() => db.select(db.todos).get();

  testWidgets('Already done records a finished Capture as a completed Outcome',
      (tester) async {
    await openInbox(tester);
    try {
      await openClarify(tester);

      // The user says what it cost them, even though the work is over.
      await tapOnCard(tester, 'Medium', within: find.byType(ClarifyEnergyPicker));
      await tapOnCard(tester, '4h');

      await tapClarifyCardButton(tester, 'Already done');
      await _settle(tester);

      // One Outcome, and it is already complete.
      final rows = await tester.runAsync(todos);
      final created = rows!;
      expect(created, hasLength(1));
      expect(created.single.doneAt, isNotNull);
      expect(created.single.title, 'Filed the tax return');
      expect(created.single.notes, 'Before the deadline');
      expect(created.single.energyLevel, 'medium');
      expect(created.single.timeEstimate, 240);
      expect(await outcomeTagNames(created.single.id), {'Home', 'home'});

      // No Action: a finished Outcome has no next step to take.
      final actions = await tester.runAsync(() => db.select(db.actions).get());
      expect(actions, isEmpty);

      // It sits on Done and nowhere else.
      final done = await eventually<AsyncValue<List<Todo>>>(
        tester,
        doneProvider,
        (v) => v.hasValue && v.value!.any((t) => t.id == created.single.id),
      );
      expect(done.value!.map((t) => t.id), contains(created.single.id));
      for (final provider in <ProviderListenable<AsyncValue<List<Todo>>>>[
        nextProvider,
        waitingForProvider,
        somedayMaybeProvider,
        trashProvider,
      ]) {
        final other = await eventually<AsyncValue<List<Todo>>>(
          tester,
          provider,
          (v) => v.hasValue,
        );
        expect(other.value!.map((t) => t.id), isNot(contains(created.single.id)),
            reason: 'a completed Outcome is on Done only');
      }

      // The Capture itself is never written: it stays the raw record.
      final capture = await tester.runAsync(() => db.captureDao.getCapture('c1'));
      expect(capture!.clarifiedAt, isNotNull);
      expect(capture.title, 'Filed the tax return');
      expect(capture.notes, 'Before the deadline');
      final hints = await tester.runAsync(
        () => db.captureDao.tagHintsForCapture('c1'),
      );
      expect(hints!.map((t) => t.name), containsAll(['Home', 'home']));

      // And the Inbox no longer shows it.
      expect(find.text('Filed the tax return'), findsNothing);
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('Already done carves a completed Outcome in n-m mode',
      (tester) async {
    await tester.runAsync(
      () => container
          .read(clarifyModeProvider.notifier)
          .setMode(ClarifyMode.nToM),
    );
    await openInbox(tester);
    try {
      await openClarify(tester);

      // Name the Outcome the form is about to carve.
      final field = find.byKey(const Key('outcome_title'));
      await tester.ensureVisible(field);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.enterText(field, 'Filed the tax return');
      await _settle(tester, 4);

      await tapClarifyCardButton(tester, 'Already done');
      await _settle(tester);

      // One carved Outcome, already complete, and no Action.
      final rows = await tester.runAsync(todos);
      expect(rows, hasLength(1));
      final carved = rows!.single;
      expect(carved.doneAt, isNotNull);
      expect(carved.title, 'Filed the tax return');
      expect(await outcomeTagNames(carved.id), {'Home', 'home'});
      final actions = await tester.runAsync(() => db.select(db.actions).get());
      expect(actions, isEmpty);

      // The Capture is still in the Inbox: in n-m only the user's own
      // verdict ends the clarify act.
      final capture =
          await tester.runAsync(() => db.captureDao.getCapture('c1'));
      expect(capture!.clarifiedAt, isNull);

      // The verdict ends it — and keeps the Outcome the Capture yielded.
      await tapClarifyCardButton(tester, 'Done with this Capture');
      await _settle(tester);

      final stamped =
          await tester.runAsync(() => db.captureDao.getCapture('c1'));
      expect(stamped!.clarifiedAt, isNotNull);
      final after = await tester.runAsync(todos);
      expect(after, hasLength(1));
      expect(after!.single.doneAt, isNotNull);
    } finally {
      await closeApp(tester);
    }
  });
}
