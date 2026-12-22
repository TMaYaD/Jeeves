import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/widgets/clarify_shared_widgets.dart';
import 'package:jeeves/widgets/meta_chip.dart'
    show formatDueDateLabel, formatMinutesLabel;
import 'package:jeeves/widgets/timeboxed_glyph.dart';

void main() {
  testWidgets('estimate picker selects and clears the same option', (
    tester,
  ) async {
    int? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ClarifyEstimatePicker(
              selectedMinutes: selected,
              onSelect: (minutes) => setState(() => selected = minutes),
            ),
          ),
        ),
      ),
    );
    expect(
      find.byType(ClarifyEstimateChip),
      findsNWidgets(kEstimateOptionsMinutes.length),
    );
    await tester.tap(find.text('30m'));
    await tester.pumpAndSettle();
    expect(selected, 30);
    await tester.tap(find.text('30m'));
    await tester.pumpAndSettle();
    expect(selected, isNull);
    await tester.tap(find.text('2h'));
    await tester.pumpAndSettle();
    expect(selected, 120);
  });

  testWidgets('the estimate picker offers 2m to 8h', (tester) async {
    int? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ClarifyEstimatePicker(
              selectedMinutes: selected,
              onSelect: (minutes) => setState(() => selected = minutes),
            ),
          ),
        ),
      ),
    );

    const labels = ['2m', '10m', '30m', '1h', '2h', '4h', '8h'];
    for (final label in labels) {
      expect(find.text(label), findsOneWidget, reason: '$label is offered');
    }
    // The fine-grained options are gone.
    expect(find.text('15m'), findsNothing);
    expect(find.text('45m'), findsNothing);
    expect(find.text('1h 30m'), findsNothing);

    // In order, left to right.
    var previousLeft = -1.0;
    for (final label in labels) {
      final left = tester.getTopLeft(find.text(label)).dx;
      expect(left, greaterThan(previousLeft), reason: '$label comes after');
      previousLeft = left;
    }

    await tester.tap(find.text('8h'));
    await tester.pumpAndSettle();
    expect(selected, 480);
  });

  testWidgets('the seven estimate options share one row at 320dp', (
    tester,
  ) async {
    const labels = ['2m', '10m', '30m', '1h', '2h', '4h', '8h'];

    for (final scale in [1.0, 2.0]) {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              // The picker sits in a column, as it does on every real
              // surface, so the chips are laid out at their own height rather
              // than stretched to the height of the screen.
              child: Column(
                children: [
                  ClarifyEstimatePicker(
                    selectedMinutes: null,
                    onSelect: (_) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      double? top;
      var left = -1.0;
      double? height;
      for (final label in labels) {
        final rect = tester.getRect(
          find.widgetWithText(ClarifyEstimateChip, label),
        );
        if (top != null) {
          expect(rect.top, top,
              reason: '$label shares the row of the options before it '
                  'at $scale× text');
        }
        expect(rect.left, greaterThan(left),
            reason: '$label comes after the option before it at $scale× text');
        if (height != null) {
          expect(rect.height, height,
              reason: '$label is as tall as the option before it at '
                  '$scale× text');
        }
        top = rect.top;
        left = rect.left;
        height = rect.height;
      }
      expect(height, isNotNull, reason: 'the chips were measured');
      expect(height!, lessThan(80),
          reason: 'the chips are laid out at their own height, not stretched '
              'to the height of the screen, at $scale× text');
      for (final label in labels) {
        final chip = tester.getRect(
          find.widgetWithText(ClarifyEstimateChip, label),
        );
        final text = tester.getRect(find.text(label));
        expect(text.center.dy, closeTo(chip.center.dy, 0.5),
            reason: '$label sits in the middle of its chip at $scale× text');
      }
      expect(
        tester.getRect(find.widgetWithText(ClarifyEstimateChip, '8h')).right,
        lessThanOrEqualTo(304),
        reason: 'the row stays inside the 16dp margins at $scale× text',
      );
      expect(tester.takeException(), isNull,
          reason: 'the seven options overflow at $scale× text');
    }
  });

  testWidgets('an estimate that is not a preset shows as the chosen one', (
    tester,
  ) async {
    int? selected = 45;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ClarifyEstimatePicker(
              selectedMinutes: selected,
              onSelect: (minutes) => setState(() => selected = minutes),
            ),
          ),
        ),
      ),
    );

    // The seven presets and the stored estimate.
    expect(find.byType(ClarifyEstimateChip), findsNWidgets(8));

    // The stored estimate sits among the presets, in order.
    final chip = find.widgetWithText(ClarifyEstimateChip, '45m');
    expect(chip, findsOneWidget);
    expect(
      tester.getRect(chip).left,
      greaterThan(
        tester.getRect(find.widgetWithText(ClarifyEstimateChip, '30m')).right,
      ),
      reason: '45m comes after 30m',
    );
    expect(
      tester.getRect(chip).right,
      lessThan(
        tester.getRect(find.widgetWithText(ClarifyEstimateChip, '1h')).left,
      ),
      reason: '45m comes before 1h',
    );

    // It is the only chosen chip, so the estimate reads as set.
    final chosen = tester
        .widgetList<ClarifyEstimateChip>(find.byType(ClarifyEstimateChip))
        .where((chip) => chip.selected)
        .map((chip) => chip.label);
    expect(chosen, ['45m']);
  });

  testWidgets('the stored estimate is cleared by a tap and replaced by a '
      'preset', (tester) async {
    int? selected = 45;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ClarifyEstimatePicker(
              selectedMinutes: selected,
              onSelect: (minutes) => setState(() => selected = minutes),
            ),
          ),
        ),
      ),
    );

    // Tapping the chosen estimate clears it, as tapping any chosen option
    // does, and the extra chip goes with the value.
    await tester.tap(find.text('45m'));
    await tester.pumpAndSettle();
    expect(selected, isNull, reason: 'tapping the chosen estimate clears it');
    expect(
      find.byType(ClarifyEstimateChip),
      findsNWidgets(7),
      reason: 'the extra chip goes with the value',
    );

    // A preset replaces it, and there is no extra chip any more.
    await tester.tap(find.text('30m'));
    await tester.pumpAndSettle();
    expect(selected, 30);
    expect(find.byType(ClarifyEstimateChip), findsNWidgets(7));
  });

  testWidgets('an estimate off the ladder shows as the chosen one too', (
    tester,
  ) async {
    int? selected = 25;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ClarifyEstimatePicker(
              selectedMinutes: selected,
              onSelect: (minutes) => setState(() => selected = minutes),
            ),
          ),
        ),
      ),
    );

    final chip = find.widgetWithText(ClarifyEstimateChip, '25m');
    expect(chip, findsOneWidget);
    expect(
      tester.getRect(chip).left,
      greaterThan(
        tester.getRect(find.widgetWithText(ClarifyEstimateChip, '10m')).right,
      ),
      reason: '25m comes after 10m',
    );
    expect(
      tester.getRect(chip).right,
      lessThan(
        tester.getRect(find.widgetWithText(ClarifyEstimateChip, '30m')).left,
      ),
      reason: '25m comes before 30m',
    );
    final chosen = tester
        .widgetList<ClarifyEstimateChip>(find.byType(ClarifyEstimateChip))
        .where((chip) => chip.selected)
        .map((chip) => chip.label);
    expect(chosen, ['25m']);
  });

  testWidgets('a preset estimate draws no extra chip', (tester) async {
    int? selected = 60;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ClarifyEstimatePicker(
              selectedMinutes: selected,
              onSelect: (minutes) => setState(() => selected = minutes),
            ),
          ),
        ),
      ),
    );

    expect(find.byType(ClarifyEstimateChip), findsNWidgets(7));
  });

  testWidgets('the eight estimate options share one row at 320dp', (
    tester,
  ) async {
    const labels = ['2m', '10m', '30m', '1h', '2h', '4h', '8h', '9h 30m'];

    for (final scale in [1.0, 2.0]) {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              // The picker sits in a column, as it does on every real
              // surface, so the chips are laid out at their own height rather
              // than stretched to the height of the screen.
              child: Column(
                children: [
                  ClarifyEstimatePicker(
                    selectedMinutes: 570,
                    onSelect: (_) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      double? top;
      var left = -1.0;
      double? height;
      for (final label in labels) {
        final rect = tester.getRect(
          find.widgetWithText(ClarifyEstimateChip, label),
        );
        if (top != null) {
          expect(rect.top, top,
              reason: '$label shares the row of the options before it '
                  'at $scale× text');
        }
        expect(rect.left, greaterThan(left),
            reason: '$label comes after the option before it at $scale× text');
        if (height != null) {
          expect(rect.height, height,
              reason: '$label is as tall as the option before it at '
                  '$scale× text');
        }
        top = rect.top;
        left = rect.left;
        height = rect.height;
      }
      expect(height, isNotNull, reason: 'the chips were measured');
      expect(height!, lessThan(80),
          reason: 'the chips are laid out at their own height, not stretched '
              'to the height of the screen, at $scale× text');
      for (final label in labels) {
        final chip = tester.getRect(
          find.widgetWithText(ClarifyEstimateChip, label),
        );
        final text = tester.getRect(find.text(label));
        expect(text.center.dy, closeTo(chip.center.dy, 0.5),
            reason: '$label sits in the middle of its chip at $scale× text');
      }
      expect(
        tester
            .getRect(find.widgetWithText(ClarifyEstimateChip, '9h 30m'))
            .right,
        lessThanOrEqualTo(304),
        reason: 'the row stays inside the 16dp margins at $scale× text',
      );
      expect(tester.takeException(), isNull,
          reason: 'the eight options overflow at $scale× text');
    }
  });

  testWidgets('a Timeboxed estimate is marked on its chip', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ClarifyEstimatePicker(
            selectedMinutes: 45,
            timeboxed: true,
            onSelect: (_) {},
          ),
        ),
      ),
    );

    // One mark, and it is on the chosen chip.
    expect(find.byType(TimeboxedGlyph), findsOneWidget);
    expect(
      find.descendant(
        of: find.widgetWithText(ClarifyEstimateChip, '45m'),
        matching: find.byType(TimeboxedGlyph),
      ),
      findsOneWidget,
    );

    // A reader is told that the estimate is a limit.
    final semantics = tester.getSemantics(
      find.bySemanticsLabel('45m, Timeboxed'),
    );
    expect(semantics.label, '45m, Timeboxed');
    handle.dispose();
  });

  testWidgets('no estimate means no Timeboxed mark', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ClarifyEstimatePicker(
            selectedMinutes: null,
            timeboxed: true,
            onSelect: (_) {},
          ),
        ),
      ),
    );

    expect(find.byType(TimeboxedGlyph), findsNothing);
  });

  testWidgets('an estimate that is not a limit carries no Timeboxed mark', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ClarifyEstimatePicker(
            selectedMinutes: 30,
            timeboxed: false,
            onSelect: (_) {},
          ),
        ),
      ),
    );

    expect(find.byType(TimeboxedGlyph), findsNothing);
  });

  testWidgets('the eight estimate options share one row at 320dp when one is '
      'a limit', (tester) async {
    const labels = ['2m', '10m', '30m', '1h', '2h', '4h', '8h', '9h 30m'];

    for (final scale in [1.0, 2.0]) {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                children: [
                  ClarifyEstimatePicker(
                    selectedMinutes: 570,
                    timeboxed: true,
                    onSelect: (_) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      double? top;
      var left = -1.0;
      double? height;
      for (final label in labels) {
        final rect = tester.getRect(
          find.widgetWithText(ClarifyEstimateChip, label),
        );
        if (top != null) {
          expect(rect.top, top,
              reason: '$label shares the row of the options before it '
                  'at $scale× text');
        }
        expect(rect.left, greaterThan(left),
            reason: '$label comes after the option before it at $scale× text');
        if (height != null) {
          expect(rect.height, height,
              reason: '$label is as tall as the option before it at '
                  '$scale× text');
        }
        top = rect.top;
        left = rect.left;
        height = rect.height;
      }
      expect(height, isNotNull, reason: 'the chips were measured');
      expect(
        find.byType(TimeboxedGlyph),
        findsOneWidget,
        reason: 'the chosen estimate carries the mark',
      );
      expect(tester.takeException(), isNull,
          reason: 'the eight options overflow at $scale× text');
    }
  });

  testWidgets('priority picker selects and clears the same option', (
    tester,
  ) async {
    OutcomePriority? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ClarifyPriorityPicker(
              selected: selected,
              onSelect: (level) => setState(() => selected = level),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('High'));
    await tester.pumpAndSettle();
    expect(selected, OutcomePriority.high);
    await tester.tap(find.text('High'));
    await tester.pumpAndSettle();
    expect(selected, isNull);
    await tester.tap(find.text('Low'));
    await tester.pumpAndSettle();
    expect(selected, OutcomePriority.low);
  });

  testWidgets('the priority picker names itself and its state for a reader', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ClarifyPriorityPicker(
            selected: OutcomePriority.medium,
            onSelect: (_) {},
          ),
        ),
      ),
    );

    expect(find.bySemanticsLabel('Priority: High'), findsOneWidget);
    expect(find.bySemanticsLabel('Priority: Medium'), findsOneWidget);
    expect(find.bySemanticsLabel('Priority: Low'), findsOneWidget);
    expect(
      tester
          .widget<Semantics>(find.bySemanticsLabel('Priority: Medium'))
          .properties
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<Semantics>(find.bySemanticsLabel('Priority: High'))
          .properties
          .selected,
      isFalse,
    );
  });

  group('keyboard', () {
    /// The ring a focused option paints around itself.
    const ringKey = Key('clarify_option_focus_ring');
    Finder ring() => find.byKey(ringKey);

    /// The option that owns [label]: the gesture its text sits inside, which
    /// is also what carries the ring.
    Finder option(String label) => find.ancestor(
      of: find.text(label),
      matching: find.byType(GestureDetector),
    );

    /// The labels of every option a picker offers, in order.
    final energyLabels = ['Low', 'Medium', 'High'];
    final priorityLabels = [
      for (final level in OutcomePriority.values) level.label,
    ];
    final estimateLabels = [
      for (final minutes in kEstimateOptionsMinutes) formatMinutesLabel(minutes),
    ];

    /// Pumps [picker] under a focusable anchor that takes the focus on the
    /// first frame, so the first Tab reaches the picker's first option.
    Future<void> pump(WidgetTester tester, Widget picker) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                const Focus(
                  autofocus: true,
                  child: SizedBox(width: 8, height: 8),
                ),
                picker,
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        FocusManager.instance.primaryFocus,
        isNotNull,
        reason: 'the anchor holds the focus',
      );
    }

    Future<void> tab(WidgetTester tester) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
    }

    Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    /// The pickers under test, each with the option it starts on and the
    /// option the keyboard has to reach first.
    final pickers = <String, Widget Function()>{
      'energy': () => ClarifyEnergyPicker(selected: null, onSelect: (_) {}),
      'priority': () =>
          ClarifyPriorityPicker(selected: null, onSelect: (_) {}),
      'estimate': () =>
          ClarifyEstimatePicker(selectedMinutes: null, onSelect: (_) {}),
    };
    final labels = <String, List<String>>{
      'energy': energyLabels,
      'priority': priorityLabels,
      'estimate': estimateLabels,
    };

    for (final name in pickers.keys) {
      testWidgets('$name: Enter and Space choose and clear the focused option', (
        tester,
      ) async {
        String? chosen;
        Object? chosenValue;
        await pump(
          tester,
          StatefulBuilder(
            builder: (context, setState) => switch (name) {
              'energy' => ClarifyEnergyPicker(
                selected: chosen,
                onSelect: (value) => setState(() => chosen = value),
              ),
              'priority' => ClarifyPriorityPicker(
                selected: chosenValue as OutcomePriority?,
                onSelect: (value) => setState(() => chosenValue = value),
              ),
              _ => ClarifyEstimatePicker(
                selectedMinutes: chosenValue as int?,
                onSelect: (value) => setState(() => chosenValue = value),
              ),
            },
          ),
        );

        final first = labels[name]!.first;
        await tab(tester);
        expect(
          find.descendant(of: option(first), matching: ring()),
          findsOneWidget,
          reason: 'the first Tab stops on the first option and marks it',
        );

        // Enter chooses, and Enter again on the chosen option clears it.
        await press(tester, LogicalKeyboardKey.enter);
        expect(chosen ?? chosenValue, isNotNull, reason: 'Enter chooses');
        expect(
          find.descendant(of: option(first), matching: ring()),
          findsOneWidget,
          reason: 'the focus stays on the option after Enter',
        );
        await press(tester, LogicalKeyboardKey.enter);
        expect(chosen ?? chosenValue, isNull, reason: 'Enter clears');

        // Space does the same.
        await press(tester, LogicalKeyboardKey.space);
        expect(chosen ?? chosenValue, isNotNull, reason: 'Space chooses');
        await press(tester, LogicalKeyboardKey.space);
        expect(chosen ?? chosenValue, isNull, reason: 'Space clears');
        expect(
          find.descendant(of: option(first), matching: ring()),
          findsOneWidget,
          reason: 'the focus stays on the option throughout',
        );
      });

      testWidgets('$name: Tab visits every option in order, marking each', (
        tester,
      ) async {
        await pump(tester, pickers[name]!());

        for (final label in labels[name]!) {
          await tab(tester);
          expect(ring(), findsOneWidget, reason: 'exactly one option is marked');
          expect(
            find.descendant(of: option(label), matching: ring()),
            findsOneWidget,
            reason: 'the marked option is the one Tab just reached: $label',
          );
        }
      });
    }

    testWidgets('a tap chooses an option, shows no ring and keeps the focus', (
      tester,
    ) async {
      final fieldFocus = FocusNode(debugLabel: 'field');
      String? chosen;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                TextField(focusNode: fieldFocus),
                StatefulBuilder(
                  builder: (context, setState) => ClarifyEnergyPicker(
                    selected: chosen,
                    onSelect: (value) => setState(() => chosen = value),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      fieldFocus.requestFocus();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Medium'));
      await tester.pumpAndSettle();

      expect(chosen, 'medium');
      expect(ring(), findsNothing, reason: 'a tap never marks an option');
      expect(
        fieldFocus.hasFocus,
        isTrue,
        reason: 'a tap leaves the focus where it was',
      );

      // Unmount before disposing the node, which is still attached here.
      await tester.pumpWidget(const SizedBox());
      fieldFocus.dispose();
    });

    testWidgets('a focused, chosen Priority option is one semantics node', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pump(
        tester,
        ClarifyPriorityPicker(selected: OutcomePriority.medium, onSelect: (_) {}),
      );
      await tab(tester); // High
      await tab(tester); // Medium

      expect(
        tester.getSemantics(find.bySemanticsLabel('Priority: Medium')),
        isSemantics(
          label: 'Priority: Medium',
          isButton: true,
          hasSelectedState: true,
          isSelected: true,
          isFocusable: true,
          isFocused: true,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('the web Enter intent chooses the focused option', (
      tester,
    ) async {
      String? chosen;
      await pump(
        tester,
        StatefulBuilder(
          builder: (context, setState) => ClarifyEnergyPicker(
            selected: chosen,
            onSelect: (value) => setState(() => chosen = value),
          ),
        ),
      );
      await tab(tester);

      // The web maps Enter to ButtonActivateIntent, which a headless test
      // cannot press, so the intent is invoked directly.
      Actions.invoke(
        tester.element(find.text('Low')),
        const ButtonActivateIntent(),
      );
      await tester.pumpAndSettle();
      expect(chosen, 'low');
    });

    testWidgets('estimate: the focus stays on the estimate when the extra '
        'chip goes', (tester) async {
      int? chosen = 45;
      await pump(
        tester,
        StatefulBuilder(
          builder: (context, setState) => ClarifyEstimatePicker(
            selectedMinutes: chosen,
            onSelect: (value) => setState(() => chosen = value),
          ),
        ),
      );

      // Tab to the 1h option: 2m, 10m, 30m, 45m, 1h.
      for (final label in ['2m', '10m', '30m', '45m', '1h']) {
        await tab(tester);
        expect(
          find.descendant(of: option(label), matching: ring()),
          findsOneWidget,
          reason: 'Tab reaches $label',
        );
      }

      // Enter chooses 1h. The stored 45m is one of the presets now, so the
      // extra chip that held it goes.
      await press(tester, LogicalKeyboardKey.enter);
      expect(chosen, 60, reason: 'Enter chooses the focused estimate');

      // The focus stays on the 1h option, which moved along the row when
      // the extra chip left it.
      expect(
        find.descendant(of: option('1h'), matching: ring()),
        findsOneWidget,
        reason: 'the focus stays on the same estimate',
      );

      // Enter again clears the estimate it just chose, rather than choosing
      // the estimate that took the extra chip's place.
      await press(tester, LogicalKeyboardKey.enter);
      expect(chosen, isNull, reason: 'Enter clears the focused estimate');
    });
  });

  // The DUE DATE row of the clarify surfaces. One widget, so the card and
  // the New Outcome form cannot drift apart again: the date reads the same
  // way on both, and only the host's own picker differs.
  group('the due-date field', () {
    testWidgets('with no date it offers to set one', (tester) async {
      int picks = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ClarifyDueDateField(
              dueDate: null,
              onPick: () => picks++,
              onClear: () {},
            ),
          ),
        ),
      );

      expect(find.text('Set date'), findsOneWidget);
      expect(find.byTooltip('Clear date'), findsNothing,
          reason: 'there is nothing to clear while no date is set');

      await tester.tap(find.text('Set date'));
      await tester.pumpAndSettle();
      expect(picks, 1, reason: 'the host opens its own picker');
    });

    testWidgets('with a date it reads in the shared format and clears it',
        (tester) async {
      int clears = 0;
      final dueDate = DateTime(2026, 11, 9);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ClarifyDueDateField(
              dueDate: dueDate,
              onPick: () {},
              onClear: () => clears++,
            ),
          ),
        ),
      );

      expect(find.text(formatDueDateLabel(dueDate)), findsOneWidget);
      expect(find.text('Nov 9, 2026'), findsOneWidget);
      expect(find.text('2026-11-09'), findsNothing,
          reason: 'the hand-made ISO date is gone');

      await tester.tap(find.byTooltip('Clear date'));
      await tester.pumpAndSettle();
      expect(clears, 1);
    });

    testWidgets('a locked field does nothing', (tester) async {
      int picks = 0;
      int clears = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ClarifyDueDateField(
              dueDate: DateTime(2026, 11, 9),
              onPick: () => picks++,
              onClear: () => clears++,
              enabled: false,
            ),
          ),
        ),
      );

      await tester.tap(find.text('Nov 9, 2026'), warnIfMissed: false);
      await tester.tap(find.byTooltip('Clear date'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(picks, 0, reason: 'a locked field opens no picker');
      expect(clears, 0, reason: 'a locked field clears nothing');
    });
  });
}
