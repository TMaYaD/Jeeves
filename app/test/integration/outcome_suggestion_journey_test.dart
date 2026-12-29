/// Journeys: an Outcome title suggested by the phone's built-in model
/// (#1433).
///
/// The real screens over an in-memory store, with the layout setting left at
/// its default and the model replaced by a fake. Live Drift streams run, so
/// the tests pump bounded frames instead of `pumpAndSettle`
/// (docs/TESTING.md).
library;

import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/clarify_layout.dart';
import 'package:jeeves/models/clarify_mode.dart';
import 'package:jeeves/providers/clarify_layout_provider.dart';
import 'package:jeeves/providers/clarify_mode_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart';
import 'package:jeeves/providers/outcome_suggestion_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/services/notification_service.dart';

import '../helpers/clarify_card.dart'
    show FixedClarifyLayout, tapClarifyCardButton;
import '../helpers/fake_on_device_model.dart';
import '../test_helpers.dart';

const _userId = 'local';
const _suggestion = 'Teeth cleaned and checked for the year';

/// The clarify mode a test pins, so the n-m body can be reached through the
/// real router.
class _FixedClarifyMode extends ClarifyModeNotifier {
  _FixedClarifyMode(this.mode);

  final ClarifyMode mode;

  @override
  ClarifyMode build() => mode;
}

Future<void> _settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;
  late FakeOnDeviceModel model;
  final now = DateTime(2026, 12, 7, 9);
  var containerDisposed = false;

  void disposeContainer() {
    if (containerDisposed) return;
    containerDisposed = true;
    container.dispose();
  }

  Future<void> seedCapture(String id, String title, {String? notes}) async {
    await db.captureDao.insertCapture(
      CapturesCompanion(
        id: Value(id),
        title: Value(title),
        notes: notes == null ? const Value.absent() : Value(notes),
        captureSource: const Value('manual'),
        userId: const Value(_userId),
        createdAt: Value(now.subtract(const Duration(minutes: 5))),
        updatedAt: Value(now),
      ),
    );
  }

  List<Override> overrides() => [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
        activeSessionProvider.overrideWith((_) => Stream.value(null)),
        onDeviceModelProvider.overrideWithValue(model),
      ];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    model = FakeOnDeviceModel(answer: _suggestion);
    containerDisposed = false;
    container = ProviderContainer(overrides: overrides());
    addTearDown(disposeContainer);
    await container.read(syncedPreferencesProvider.future);
  });

  /// Rebuilds the container with the one-screen card pinned in [mode], so a
  /// journey can reach the 1-1 body and the n-m body through the real router.
  Future<void> pinCard(ClarifyMode mode) async {
    disposeContainer();
    containerDisposed = false;
    container = ProviderContainer(overrides: [
      ...overrides(),
      clarifyLayoutProvider.overrideWith(
        () => FixedClarifyLayout(ClarifyLayout.allOnOneScreen),
      ),
      clarifyModeProvider.overrideWith(() => _FixedClarifyMode(mode)),
    ]);
    await container.read(syncedPreferencesProvider.future);
  }

  tearDown(() async => db.close());

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => pumpEventQueue());
    disposeContainer();
    await tester.pump(const Duration(milliseconds: 10));
  }

  Future<void> openApp(WidgetTester tester, String location) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    appRouter.go(location);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: appRouter),
      ),
    );
    await _settle(tester);
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await _settle(tester, 3);
  }

  Future<void> typeKey(WidgetTester tester, String key, String text) async {
    await tester.enterText(find.byKey(Key(key)), text);
    await tester.pump();
  }

  String fieldText(WidgetTester tester, String key) => tester
      .widget<TextField>(find.byKey(Key(key)))
      .controller!
      .text;

  /// Closes the filed message at once, as a tap would.
  Future<void> dismissFiled(WidgetTester tester) async {
    expect(find.byKey(const Key('guided_filed_screen')), findsOneWidget);
    await tester.tap(find.byKey(const Key('guided_filed_screen')));
    await _settle(tester);
  }

  /// Answers S4–S14 for a Me → now Outcome and files it.
  Future<void> fileIt(WidgetTester tester) async {
    await tapKey(tester, 'guided_continue');
    await tapKey(tester, 'guided_who_me');
    await tapKey(tester, 'guided_when_now');
    await tapKey(tester, 'guided_continue'); // S9
    await tapKey(tester, 'guided_file_it');
    await dismissFiled(tester);
  }

  testWidgets('Use files the suggested Outcome and leaves the Capture alone',
      (tester) async {
    await seedCapture('c1', 'call dentist', notes: 'ask about the crown');
    await openApp(tester, '/inbox/c1/clarify');
    await tapKey(tester, 'guided_s1_something');

    expect(find.byKey(const Key('outcome_suggestion')), findsOneWidget);
    expect(find.text(_suggestion), findsOneWidget);

    await tapKey(tester, 'outcome_suggestion_use');
    expect(fieldText(tester, 'guided_outcome_field'), _suggestion);

    await fileIt(tester);

    final outcome = (await db.select(db.todos).get()).single;
    expect(outcome.title, _suggestion);
    final capture = (await db.captureDao.getCapture('c1'))!;
    expect(capture.title, 'call dentist');
    expect(capture.notes, 'ask about the crown');
    expect(capture.clarifiedAt, isNotNull);

    await closeApp(tester);
  });

  testWidgets('the suggestion writes nothing, and dismiss keeps it that way',
      (tester) async {
    await seedCapture('c1', 'call dentist');
    await openApp(tester, '/inbox/c1/clarify');
    await tapKey(tester, 'guided_s1_something');

    expect(find.byKey(const Key('outcome_suggestion')), findsOneWidget);
    expect(fieldText(tester, 'guided_outcome_field'), '');
    expect(await db.select(db.todos).get(), isEmpty);

    await tapKey(tester, 'outcome_suggestion_dismiss');

    expect(find.byKey(const Key('outcome_suggestion')), findsNothing);
    expect(fieldText(tester, 'guided_outcome_field'), '');
    expect(await db.select(db.todos).get(), isEmpty);

    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.text('Is there something to do about this?'), findsOneWidget);
    await tapKey(tester, 'guided_s1_something');

    expect(find.byKey(const Key('outcome_suggestion')), findsNothing);
    expect(model.prompts, hasLength(1), reason: 'the model is asked once');

    await closeApp(tester);
  });

  testWidgets('what the user typed stays when the suggestion arrives and goes',
      (tester) async {
    await seedCapture('c1', 'call dentist');
    final hold = Completer<void>();
    model.holdAnswer = hold;
    await openApp(tester, '/inbox/c1/clarify');
    await tapKey(tester, 'guided_s1_something');
    await typeKey(tester, 'guided_outcome_field', 'My own words');

    hold.complete();
    await _settle(tester);

    expect(find.byKey(const Key('outcome_suggestion')), findsOneWidget);
    expect(fieldText(tester, 'guided_outcome_field'), 'My own words');

    await tapKey(tester, 'outcome_suggestion_dismiss');

    expect(find.byKey(const Key('outcome_suggestion')), findsNothing);
    expect(fieldText(tester, 'guided_outcome_field'), 'My own words');

    await closeApp(tester);
  });

  testWidgets('a phone without the model shows no row and files as before',
      (tester) async {
    model.ready = false;
    await seedCapture('c1', 'call dentist');
    await openApp(tester, '/inbox/c1/clarify');
    await tapKey(tester, 'guided_s1_something');

    expect(find.byKey(const Key('outcome_suggestion')), findsNothing);
    expect(model.prompts, isEmpty);

    await typeKey(tester, 'guided_outcome_field', 'Teeth cleaned');
    await fileIt(tester);

    final outcome = (await db.select(db.todos).get()).single;
    expect(outcome.title, 'Teeth cleaned');

    await closeApp(tester);
  });

  testWidgets('the one-screen card files the suggested Outcome to Next',
      (tester) async {
    await seedCapture('c1', 'call dentist', notes: 'ask about the crown');
    await pinCard(ClarifyMode.oneToOne);
    await openApp(tester, '/inbox/c1/clarify');

    expect(find.byKey(const Key('outcome_suggestion')), findsOneWidget);
    await tapKey(tester, 'outcome_suggestion_use');
    expect(fieldText(tester, 'clarify_title'), _suggestion);

    await tapClarifyCardButton(tester, 'Next Action');
    await _settle(tester);
    await tester.tap(find.text('Save'));
    await _settle(tester);

    final outcome = (await db.select(db.todos).get()).single;
    expect(outcome.title, _suggestion);
    final capture = (await db.captureDao.getCapture('c1'))!;
    expect(capture.title, 'call dentist');
    expect(capture.notes, 'ask about the crown');
    expect(capture.clarifiedAt, isNotNull);

    await closeApp(tester);
  });

  testWidgets('the n-m card carves the suggested Outcome and keeps the Capture',
      (tester) async {
    await seedCapture('c1', 'call dentist', notes: 'ask about the crown');
    await pinCard(ClarifyMode.nToM);
    await openApp(tester, '/inbox/c1/clarify');

    expect(find.byKey(const Key('outcome_suggestion')), findsOneWidget);
    await tapKey(tester, 'outcome_suggestion_use');
    expect(fieldText(tester, 'outcome_title'), _suggestion);

    await tapClarifyCardButton(tester, 'Next Action');
    await _settle(tester);
    await tester.tap(find.text('Save'));
    await _settle(tester);

    final outcome = (await db.select(db.todos).get()).single;
    expect(outcome.title, _suggestion);
    expect(await db.captureDao.outcomeIdsForCapture('c1'), hasLength(1));
    final capture = (await db.captureDao.getCapture('c1'))!;
    expect(capture.title, 'call dentist');
    expect(capture.notes, 'ask about the crown');
    expect(capture.clarifiedAt, isNull,
        reason: 'n-m leaves the Capture until the user completes it');

    await closeApp(tester);
  });
}
