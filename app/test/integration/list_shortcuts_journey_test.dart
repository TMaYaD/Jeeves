/// Journey: the list-screen keyboard shortcuts over the real app (#1443).
///
/// The real router, the real Inbox and the real Search screen over an in-memory
/// database, with a Linux keyboard: Ctrl+K opens Search, Ctrl+N opens the
/// Capture sheet and what is typed there lands in the Inbox, and `/` in the
/// quick add bar opens no Search.
///
/// Live Drift streams run, so the test pumps bounded frames instead of
/// `pumpAndSettle`.
@TestOn('!browser')
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/screens/inbox/inbox_screen.dart';
import 'package:jeeves/screens/search/search_screen.dart';

import '../helpers/clarify_card.dart' show pinAllOnOneScreen;
import '../test_helpers.dart';

/// Settles the tree and lets real async work finish.
Future<void> _settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Presses [key] with [modifiers] held and lets the result settle. Whether the
/// app took the key is what the press answers.
///
/// The shortcuts must work wherever the focus happens to be, so nothing here
/// moves the focus first.
Future<bool> _press(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  List<LogicalKeyboardKey> modifiers = const [],
}) async {
  for (final modifier in modifiers) {
    await tester.sendKeyDownEvent(modifier);
  }
  final handled = await tester.sendKeyEvent(key);
  for (final modifier in modifiers.reversed) {
    await tester.sendKeyUpEvent(modifier);
  }
  await _settle(tester);
  return handled;
}

Future<void> _pressCtrlK(WidgetTester tester) => _press(
      tester,
      LogicalKeyboardKey.keyK,
      modifiers: const [LogicalKeyboardKey.controlLeft],
    );

Future<void> _pressCtrlN(WidgetTester tester) => _press(
      tester,
      LogicalKeyboardKey.keyN,
      modifiers: const [LogicalKeyboardKey.controlLeft],
    );

/// The quick add bar's field, the Inbox's own text field.
Finder get _quickAddField =>
    find.widgetWithText(TextField, "What's on your mind?");

void main() {
  setUpAll(configureSqliteForTests);

  final linux = TargetPlatformVariant.only(TargetPlatform.linux);

  late GtdDatabase db;
  late ProviderContainer container;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        ...pinAllOnOneScreen,
        databaseProvider.overrideWithValue(db),
      ],
    );
    await container.read(syncedPreferencesProvider.future);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> openInbox(WidgetTester tester) async {
    appRouter.go('/inbox');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: appRouter),
      ),
    );
    await _settle(tester);
    expect(find.byType(InboxScreen), findsOneWidget);
  }

  /// Runs [body] over the open Inbox and takes the app down afterwards, even
  /// when an expectation in it fails: an app left mounted keeps its Drift
  /// streams open, and closing the database under them would hang.
  Future<void> withInbox(
    WidgetTester tester,
    Future<void> Function() body,
  ) async {
    await openInbox(tester);
    try {
      await body();
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => pumpEventQueue());
      container.dispose();
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  /// Every unprocessed Capture in the Inbox, oldest first.
  Future<List<Capture>> inboxCaptures(WidgetTester tester) async {
    final rows = await tester.runAsync(() =>
        (db.select(db.captures)..where((c) => c.clarifiedAt.isNull())).get());
    return rows!;
  }

  testWidgets('Ctrl+K opens Search, and going back returns to the list',
      (tester) async {
    await withInbox(tester, () async {
      await _pressCtrlK(tester);
      expect(find.byType(SearchScreen), findsOneWidget);

      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(find.byType(SearchScreen), findsNothing);
      expect(find.byType(InboxScreen), findsOneWidget);
    });
  }, variant: linux);

  testWidgets('Ctrl+N opens the Capture sheet, and what it captures is in the '
      'Inbox', (tester) async {
    await withInbox(tester, () async {
      await _pressCtrlN(tester);
      expect(find.byKey(const Key('capture_sheet_field')), findsOneWidget);

      await tester.enterText(
          find.byKey(const Key('capture_sheet_field')), 'Buy milk');
      await tester.tap(find.byKey(const Key('capture_sheet_submit')));
      await _settle(tester);

      expect((await inboxCaptures(tester)).map((c) => c.title), ['Buy milk']);
      // The sheet stays open, so the list behind it must not take the key
      // again.
      await _pressCtrlN(tester);
      expect(find.byKey(const Key('capture_sheet_field')), findsOneWidget);

      // Escape closes the sheet, and the list's keys work again over the real
      // router once it has.
      await _press(tester, LogicalKeyboardKey.escape);
      expect(find.byKey(const Key('capture_sheet_field')), findsNothing);

      await _press(tester, LogicalKeyboardKey.slash);
      expect(find.byType(SearchScreen), findsOneWidget);
    });
  }, variant: linux);

  testWidgets("/ in the quick add bar is the bar's, and opens no Search",
      (tester) async {
    await withInbox(tester, () async {
      await tester.tap(_quickAddField);
      await _settle(tester);

      // The framework must let the key through, so the engine can type it into
      // the bar. That is all this test proves: the app does not take the key,
      // and Search stays closed. The test binding does not stand in for the
      // engine's text input, so whether the character lands in the bar is not
      // something a widget test can show.
      expect(await _press(tester, LogicalKeyboardKey.slash), isFalse);
      expect(find.byType(SearchScreen), findsNothing);
    });
  }, variant: linux);

  testWidgets('/ typed outside a text field opens Search', (tester) async {
    await withInbox(tester, () async {
      await _press(tester, LogicalKeyboardKey.slash);

      expect(find.byType(SearchScreen), findsOneWidget);
    });
  }, variant: linux);
}
