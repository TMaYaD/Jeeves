/// The keyboard journey on the real Inbox clarify screen: energy, time
/// estimate and Priority are all set with Tab, Enter and Space alone (#1260).
///
/// The journey runs against a real database and the real `/inbox/:id/clarify`
/// route, so it covers the focus order of the lazily built clarify form, the
/// keys, and the write the clarification makes, together.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/screens/common/gtd_list_screen.dart';
import 'package:jeeves/screens/inbox/inbox_clarify_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/clarify_card.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}

/// The ring a keyboard-focused option paints around itself.
const _ringKey = Key('clarify_option_focus_ring');

/// The option of [picker] labelled [label].
Finder _option(Type picker, String label) => find.ancestor(
  of: find.descendant(of: find.byType(picker), matching: find.text(label)),
  matching: find.byType(GestureDetector),
);

/// Presses Tab until [option] is the focused one, and fails with a clear
/// message rather than looping when the keyboard never gets there.
Future<void> _tabTo(WidgetTester tester, Finder option, String what) async {
  const limit = 40;
  for (var pressed = 0; pressed < limit; pressed++) {
    if (find
        .descendant(of: option, matching: find.byKey(_ringKey))
        .evaluate()
        .isNotEmpty) {
      return;
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await _settle(tester);
  }
  fail('Tab never reached $what in $limit presses');
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await _settle(tester);
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  /// The stored row of the Outcome the clarification created, read raw.
  Future<Todo> storedOutcome(WidgetTester tester, String todoId) async {
    return (await tester.runAsync(
      () => (db.select(db.todos)..where((t) => t.id.equals(todoId))).getSingle(),
    ))!;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    await db.captureDao.insertCapture(CapturesCompanion(
      id: const Value('c1'),
      title: const Value('Buy hinges'),
      userId: const Value('local'),
      createdAt: Value(DateTime.now()),
      updatedAt: Value(DateTime.now()),
    ));
  });
  tearDown(() async => db.close());

  testWidgets('all three effort fields are set by keyboard alone', (
    tester,
  ) async {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => GtdListScreen(provider: nextProvider),
        ),
        GoRoute(
          path: '/inbox/:id/clarify',
          builder: (_, state) =>
              InboxClarifyScreen(captureId: state.pathParameters['id']!),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...pinAllOnOneScreen,
          databaseProvider.overrideWithValue(db),
          notificationServiceProvider.overrideWithValue(StubNotificationService()),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    try {
      await _settle(tester);

      router.push('/inbox/c1/clarify');
      await _settle(tester);

      // Start where a keyboard user starts: in the title field. From here on
      // the journey uses Tab, Enter and Space only — no scroll, no drag.
      await tester.tap(find.byKey(const Key('clarify_title')));
      await _settle(tester);

      // Priority: High, chosen with Enter.
      final priorityHigh = _option(ClarifyPriorityPicker, 'High');
      await _tabTo(tester, priorityHigh, 'the Priority option "High"');
      await _press(tester, LogicalKeyboardKey.enter);

      // Energy: Low, chosen with Space.
      final energyLow = _option(ClarifyEnergyPicker, 'Low');
      await _tabTo(tester, energyLow, 'the energy option "Low"');
      await _press(tester, LogicalKeyboardKey.space);

      // Estimate: 30m, chosen with Enter, cleared with Enter, chosen again.
      final handle = tester.ensureSemantics();
      Finder estimate30Node() => find.descendant(
        of: find.byType(ClarifyEstimatePicker),
        matching: find.bySemanticsLabel('30m'),
      );
      final estimate30 = _option(ClarifyEstimatePicker, '30m');
      await _tabTo(tester, estimate30, 'the estimate option "30m"');
      await _press(tester, LogicalKeyboardKey.enter);
      expect(
        tester.getSemantics(estimate30Node()),
        isSemantics(hasSelectedState: true, isSelected: true),
        reason: 'Enter chooses the focused option',
      );
      expect(
        find.descendant(of: estimate30, matching: find.byKey(_ringKey)),
        findsOneWidget,
        reason: 'the focus stays on the option after Enter',
      );
      await _press(tester, LogicalKeyboardKey.enter); // clears it
      expect(
        tester.getSemantics(estimate30Node()),
        isSemantics(hasSelectedState: true, isSelected: false),
        reason: 'Enter on the chosen option clears it',
      );
      await _press(tester, LogicalKeyboardKey.enter); // chooses it again
      expect(
        tester.getSemantics(estimate30Node()),
        isSemantics(hasSelectedState: true, isSelected: true),
        reason: 'Enter chooses the option again',
      );
      handle.dispose();

      // Route the Capture to Next Action. Scrolling and tapping are fine here.
      // The card's own list is the first scrollable inside it: the text fields
      // carry scrollables of their own, and the title field still holds one
      // after the keyboard left it.
      final cardList = find
          .descendant(
            of: find.byType(ClarifyCard),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('Next Action'),
        200,
        scrollable: cardList,
      );
      await tester.ensureVisible(find.text('Next Action'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('Next Action'));
      await _settle(tester);
      await tester.tap(find.text('Save'));
      await _settle(tester);

      final ids = await tester.runAsync(
        () => db.captureDao.outcomeIdsForCapture('c1'),
      );
      final outcome = await storedOutcome(tester, ids!.single);
      expect(outcome.priority, 1, reason: 'the Priority chosen by keyboard');
      expect(outcome.energyLevel, 'low', reason: 'the energy chosen by keyboard');
      expect(outcome.timeEstimate, 30, reason: 'the estimate chosen by keyboard');
    } finally {
      await tester.pumpWidget(const SizedBox());
      await _settle(tester);
      router.dispose();
    }
  });
}
