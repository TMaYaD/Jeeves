import 'dart:math';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/place_choice.dart';
import 'package:jeeves/models/time_choice.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/widgets/clarify_retention.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify.dart';
import 'package:jeeves/widgets/guided_clarify/guided_clarify_flow.dart';
import 'package:jeeves/widgets/guided_clarify/guided_question_back.dart';
import 'package:jeeves/widgets/guided_clarify/two_minute_lines.dart';
import 'package:jeeves/widgets/process_to_handlers.dart' show ProcessAction;

import '../../test_helpers.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// The estimate option with this label, inside the shared estimate picker.
Finder _estimate(String label) => find.descendant(
  of: find.byType(ClarifyEstimatePicker),
  matching: find.text(label),
);

/// The energy option with this label, inside the shared energy picker.
Finder _energy(String label) => find.descendant(
  of: find.byType(ClarifyEnergyPicker),
  matching: find.text(label),
);

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ClarifyRetention retention;
  late ProviderContainer container;
  late List<ProcessAction> actions;
  setUp(() {
    db = GtdDatabase(NativeDatabase.memory());
    retention = ClarifyRetention();
    actions = <ProcessAction>[];
  });
  tearDown(() => db.close());

  /// Mounts the flow at S5 for a Capture whose Outcome is already answered.
  /// Thursday 17 December 2026, after the default planning time.
  Future<ProviderContainer> mountAtRightNow(
    WidgetTester tester, {
    DateTime? now,
    DateTime Function()? clock,
    String? dayEnergy,
    Random? random,
  }) async {
    final ts = DateTime.now();
    await db.captureDao.insertCapture(
      CapturesCompanion(
        id: const Value('c1'),
        title: const Value('buy insurance'),
        captureSource: const Value('manual'),
        userId: const Value('local'),
        createdAt: Value(ts),
        updatedAt: Value(ts),
      ),
    );
    retention.stashGuided(
      'c1',
      const GuidedClarifyState(
        answers: GuidedClarifyAnswers(
          outcome: 'Insurance renewed',
          nextAction: 'Call the broker',
          who: GuidedWho.me,
        ),
        visited: [
          GuidedQuestion.somethingToDo,
          GuidedQuestion.outcome,
          GuidedQuestion.who,
          GuidedQuestion.rightNow,
        ],
      ),
    );
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    // Disposed after the test, not with the tree: drift's streams leave a
    // timer behind that the framework would otherwise flag.
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(
          clock ?? () => now ?? DateTime(2026, 12, 17, 12),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: GuidedClarify(
              captureId: 'c1',
              retention: retention,
              dayEnergy: dayEnergy,
              random: random,
              onAfterRoute: (action) async => actions.add(action),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    return container;
  }

  /// The question the flow was left on.
  Future<GuidedClarifyState> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    return retention.readGuided('c1')!;
  }

  testWidgets('S5 has the four rows and quotes the step', (tester) async {
    await mountAtRightNow(tester);
    expect(find.text('Can it be done right now?'), findsOneWidget);
    expect(find.text('“Call the broker”'), findsOneWidget);
    for (final key in ['now', 'later', 'time', 'place']) {
      expect(find.byKey(Key('guided_when_$key')), findsOneWidget);
    }
  });

  testWidgets('S5 Yes goes to S9', (tester) async {
    await mountAtRightNow(tester);
    await tester.tap(find.byKey(const Key('guided_when_now')));
    await tester.pump();
    expect(
      find.text('How long will this take, and how much energy will it need?'),
      findsOneWidget,
    );
  });

  testWidgets('S6 rows carry their dates, counted from the planning day', (
    tester,
  ) async {
    await mountAtRightNow(tester);
    await tester.tap(find.byKey(const Key('guided_when_later')));
    await tester.pump();
    expect(find.text('Until when?'), findsOneWidget);
    expect(find.text('It stays out of the way until then.'), findsOneWidget);
    expect(find.byKey(const Key('guided_defer_Tomorrow')), findsOneWidget);
    expect(find.byKey(const Key('guided_defer_This weekend')), findsOneWidget);
    expect(find.byKey(const Key('guided_defer_Next week')), findsOneWidget);
    await tester.tap(find.byKey(const Key('guided_defer_Tomorrow')));
    await tester.pump();
    final state = await leave(tester);
    expect(state.current, GuidedQuestion.estimates);
    expect(state.answers.deferDate, DateTime(2026, 12, 18));
  });

  testWidgets('S6 before the planning time counts from yesterday', (
    tester,
  ) async {
    await mountAtRightNow(tester, now: DateTime(2026, 12, 17, 3));
    await tester.tap(find.byKey(const Key('guided_when_later')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_defer_Tomorrow')));
    await tester.pump();
    expect((await leave(tester)).answers.deferDate, DateTime(2026, 12, 17));
  });

  testWidgets('S6 "Pick a date" offers today, not yesterday', (tester) async {
    // Two in the morning, before the day's planning time: the planning day is
    // still yesterday, but the picker must offer today.
    await mountAtRightNow(tester, now: DateTime(2026, 12, 17, 2));
    await tester.tap(find.byKey(const Key('guided_when_later')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_defer_pick')));
    await tester.pumpAndSettle();
    final dialog =
        tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));
    expect(dialog.firstDate, DateTime(2026, 12, 17));
    expect(dialog.lastDate, DateTime(2027, 12, 17));
    final texts = tester
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data)
        .whereType<String>()
        .toList();
    expect(find.text('Select date'), findsOneWidget,
        reason: 'dialog texts: $texts');
  });

  testWidgets('S6 "Pick a date" counts from the day the picker opens', (
    tester,
  ) async {
    // The screen is built late on 17 December and the picker is opened after
    // midnight: the bounds start on 18 December, not on the day the screen was
    // built.
    var now = DateTime(2026, 12, 17, 23);
    await mountAtRightNow(tester, clock: () => now);
    await tester.tap(find.byKey(const Key('guided_when_later')));
    await tester.pump();
    now = DateTime(2026, 12, 18, 0, 30);
    await tester.tap(find.byKey(const Key('guided_defer_pick')));
    await tester.pumpAndSettle();
    final dialog =
        tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));
    expect(dialog.firstDate, DateTime(2026, 12, 18));
    expect(dialog.lastDate, DateTime(2027, 12, 18));
  });

  testWidgets('S6 Someday skips S9 and files to Someday', (tester) async {
    await mountAtRightNow(tester);
    await tester.tap(find.byKey(const Key('guided_when_later')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_defer_someday')));
    await tester.pump();
    final state = await leave(tester);
    expect(state.current, GuidedQuestion.anythingToAdd);
    expect(state.answers.someday, isTrue);
  });

  testWidgets('scaffold #1384: S6 offers no Later today', (tester) async {
    await mountAtRightNow(tester);
    await tester.tap(find.byKey(const Key('guided_when_later')));
    await tester.pump();
    expect(find.text('Later today'), findsNothing);
    expect(find.text('This evening'), findsNothing);
  });

  testWidgets('S7 lists named windows; a pick goes to S9', (tester) async {
    await db.timeWindowDao.createTimeWindow(
      name: 'Office hours',
      hours: {
        for (var d = 1; d <= 5; d++) d: (startMinute: 540, endMinute: 1020),
      },
      userId: 'local',
    );
    await mountAtRightNow(tester);
    await tester.tap(find.byKey(const Key('guided_when_time')));
    await _settle(tester);
    expect(find.text('When can it be done?'), findsOneWidget);
    expect(find.text('From a date, or other hours'), findsOneWidget);
    await tester.tap(find.text('Office hours'));
    await tester.pump();
    final state = await leave(tester);
    expect(state.current, GuidedQuestion.estimates);
    expect(state.answers.time, isA<TimeWindowDraft>());
  });

  testWidgets('S7 with "It also needs a place" asks the place next', (
    tester,
  ) async {
    await db.timeWindowDao.createTimeWindow(
      name: 'Office hours',
      hours: {
        for (var d = 1; d <= 5; d++) d: (startMinute: 540, endMinute: 1020),
      },
      userId: 'local',
    );
    final placeId = await db.placeDao.createNamedPlace(
      name: 'Broker',
      latitudeDegrees: 52.37,
      longitudeDegrees: 4.89,
      userId: 'local',
    );
    await mountAtRightNow(tester);
    await tester.tap(find.byKey(const Key('guided_when_time')));
    await _settle(tester);
    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('guided_also_needs_place')),
        matching: find.byType(TextButton),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Office hours'));
    await _settle(tester);
    expect(find.text('Where does it have to happen?'), findsOneWidget);
    // The time is answered, so S8 no longer offers the time link.
    expect(find.byKey(const Key('guided_also_needs_time')), findsNothing);
    await tester.tap(find.byKey(Key('guided_place_$placeId')));
    await tester.pump();
    final state = await leave(tester);
    expect(state.current, GuidedQuestion.estimates);
    expect(state.answers.place, isA<NamedPlaceDraft>());
    expect(state.answers.time, isA<TimeWindowDraft>());
  });

  testWidgets('S8 lists named Places; a pick goes to S9', (tester) async {
    final placeId = await db.placeDao.createNamedPlace(
      name: 'Broker',
      latitudeDegrees: 52.37,
      longitudeDegrees: 4.89,
      userId: 'local',
    );
    await mountAtRightNow(tester);
    await tester.tap(find.byKey(const Key('guided_when_place')));
    await _settle(tester);
    expect(find.text('Somewhere new'), findsOneWidget);
    expect(find.byKey(const Key('guided_also_needs_time')), findsOneWidget);
    await tester.tap(find.byKey(Key('guided_place_$placeId')));
    await tester.pump();
    final state = await leave(tester);
    expect(state.current, GuidedQuestion.estimates);
    expect(state.answers.place, NamedPlaceDraft(placeId!, 'Broker'));
  });

  testWidgets('S9 uses the clarify view\'s estimate and energy pickers', (
    tester,
  ) async {
    await mountAtRightNow(tester);
    await tester.tap(find.byKey(const Key('guided_when_now')));
    await tester.pump();
    expect(find.byType(ClarifyEstimatePicker), findsOneWidget);
    expect(find.byType(ClarifyEnergyPicker), findsOneWidget);
    expect(find.byType(ChoiceChip), findsNothing);
  });

  testWidgets('S9 stores the picks; neither is required', (tester) async {
    await mountAtRightNow(tester);
    await tester.tap(find.byKey(const Key('guided_when_now')));
    await tester.pump();
    expect(find.text('TIME IT WILL TAKE'), findsOneWidget);
    expect(find.text('ENERGY IT NEEDS'), findsOneWidget);
    await tester.tap(_estimate('30m'));
    await tester.tap(_energy('Low'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    final state = await leave(tester);
    expect(state.answers.estimateMinutes, 30);
    expect(state.answers.energyLevel, 'low');
  });

  testWidgets(
    'S9 Continue with another estimate goes straight to Anything to add',
    (tester) async {
    await mountAtRightNow(tester);
    await tester.tap(find.byKey(const Key('guided_when_now')));
    await tester.pump();
    await tester.tap(_estimate('10m'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    expect((await leave(tester)).current, GuidedQuestion.anythingToAdd);
  });

  testWidgets(
    'choosing a different S5 branch clears the old branch\'s answers',
    (tester) async {
      await mountAtRightNow(tester);
      await tester.tap(find.byKey(const Key('guided_when_later')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('guided_defer_someday')));
      await tester.pump();
      // Back to S5 through the live handler, then a different branch.
      final goBack = container.read(guidedQuestionBackProvider);
      expect(goBack.tryGoBack(), isTrue);
      await tester.pump();
      expect(goBack.tryGoBack(), isTrue);
      await tester.pump();
      expect(find.text('Can it be done right now?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('guided_when_now')));
      await tester.pump();
      final state = await leave(tester);
      expect(state.answers.when, GuidedWhen.now);
      expect(state.answers.someday, isFalse);
      expect(state.answers.deferDate, isNull);
    },
  );

  testWidgets('S9 Continue offers the two minutes for Me, Yes and 2m',
      (tester) async {
    await mountAtRightNow(tester, random: Random(7));
    await tester.tap(find.byKey(const Key('guided_when_now')));
    await tester.pump();
    await tester.tap(_estimate('2m'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    final line =
        kTwoMinuteOfferLines[Random(7).nextInt(kTwoMinuteOfferLines.length)];
    expect(find.text(line), findsOneWidget);
    expect(
      find.text('Two minutes on the clock for “Call the broker”.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('guided_two_minute_start')), findsOneWidget);
    expect(find.byKey(const Key('guided_two_minute_not_now')), findsOneWidget);
  });

  testWidgets('the offer is skipped when the day is low and the step is high',
      (tester) async {
    await mountAtRightNow(tester, dayEnergy: 'low');
    await tester.tap(find.byKey(const Key('guided_when_now')));
    await tester.pump();
    await tester.tap(_estimate('2m'));
    await tester.tap(_energy('High'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    expect((await leave(tester)).current, GuidedQuestion.anythingToAdd);
  });

  testWidgets('Not now files the Capture as a Next Action', (tester) async {
    await mountAtRightNow(tester);
    await tester.tap(find.byKey(const Key('guided_when_now')));
    await tester.pump();
    await tester.tap(_estimate('2m'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_two_minute_not_now')));
    await tester.pump();
    expect(find.text('Anything to add?'), findsOneWidget);
    await tester.tap(find.byKey(const Key('guided_file_it')));
    await _settle(tester);
    expect(find.text('Filed to Next Action'), findsOneWidget);
    await tester.tap(find.byKey(const Key('guided_filed_screen')));
    await _settle(tester);
    expect(actions, [ProcessAction.next]);
    expect((await db.select(db.todos).get()).single.title, 'Insurance renewed');
  });

  testWidgets('Back from the offer returns to S9 with 2m still chosen',
      (tester) async {
    final container = await mountAtRightNow(tester);
    await tester.tap(find.byKey(const Key('guided_when_now')));
    await tester.pump();
    await tester.tap(_estimate('2m'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    expect(
      container.read(guidedQuestionBackProvider).tryGoBack(),
      isTrue,
    );
    await tester.pump();
    expect(
      find.text('How long will this take, and how much energy will it need?'),
      findsOneWidget,
    );
    final chip = tester.widget<ClarifyEstimateChip>(
      find.ancestor(
        of: _estimate('2m'),
        matching: find.byType(ClarifyEstimateChip),
      ),
    );
    expect(chip.selected, isTrue);
  });

  testWidgets('Start the timer opens the clock for the step', (tester) async {
    await mountAtRightNow(tester);
    await tester.tap(find.byKey(const Key('guided_when_now')));
    await tester.pump();
    await tester.tap(_estimate('2m'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_continue')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('guided_two_minute_start')));
    await tester.pump();
    expect(find.text('“Call the broker”'), findsOneWidget);
    expect(find.byKey(const Key('guided_two_minute_stop')), findsOneWidget);
    expect(find.byKey(const Key('guided_two_minute_done')), findsOneWidget);
  });
}
