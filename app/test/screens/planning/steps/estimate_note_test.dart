// bundle: alone — a dismissal the phone refused is remembered for the life of the process.
/// The Estimate note's own behaviour: its copy, its colours, its swipe and
/// its semantics (issue #1361).
///
/// The note is pumped as its presentational view, so these tests need no
/// store: the read and the dismissal live in [EstimateNote] and are covered
/// by the journey test.
library;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:jeeves/models/estimate_accuracy.dart';
import 'package:jeeves/models/estimate_note.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/estimate_note_provider.dart';
import 'package:jeeves/screens/planning/steps/estimate_note.dart';

import '../../../helpers/fake_preferences_store.dart';

/// A week that ran 30 % over its estimates: 130 minutes logged against 100
/// planned.
const EstimatePeriodFigure shortFigure = EstimatePeriodFigure(
  outcomeCount: 3,
  estimateMinutesTotal: 100,
  loggedMinutesTotal: 130,
);

/// A week that ran 30 % under its estimates: 70 minutes logged against 100
/// planned.
const EstimatePeriodFigure longFigure = EstimatePeriodFigure(
  outcomeCount: 3,
  estimateMinutesTotal: 100,
  loggedMinutesTotal: 70,
);

Widget _host({
  required EstimateNoteDirection direction,
  required EstimatePeriodFigure figure,
  required VoidCallback onDismiss,
  int line1Draw = 0,
}) {
  return MaterialApp(
    home: Scaffold(
      body: EstimateNoteView(
        direction: direction,
        figure: figure,
        line1Draw: line1Draw,
        onDismiss: onDismiss,
      ),
    ),
  );
}

/// The labels of the custom accessibility actions a semantics node carries.
List<String?> _dismissActionLabels(SemanticsNode node) {
  final ids = node.getSemanticsData().customSemanticsActionIds ?? const <int>[];
  return ids.map((id) => CustomSemanticsAction.getAction(id)?.label).toList();
}

/// The semantics node that carries [label].
SemanticsNode _nodeWithLabel(WidgetTester tester, String label) {
  final finder = find.bySemanticsLabel(label);
  expect(finder, findsOneWidget);
  return tester.getSemantics(finder);
}

void main() {
  group('the Estimate note copy', () {
    testWidgets('a week that ran short reads the short copy', (tester) async {
      await tester.pumpWidget(_host(
        direction: EstimateNoteDirection.runningShort,
        figure: shortFigure,
        onDismiss: () {},
      ));

      expect(
        find.text('Your estimates have run short lately, sir.'),
        findsOneWidget,
      );
      expect(
        find.text('Work took 30% longer than planned over the last 7 days. '
            "A little padding on today's figures may serve."),
        findsOneWidget,
      );
    });

    testWidgets('a week that ran long reads the long copy', (tester) async {
      await tester.pumpWidget(_host(
        direction: EstimateNoteDirection.runningLong,
        figure: longFigure,
        onDismiss: () {},
      ));

      expect(
        find.text('Your estimates have run long lately, sir.'),
        findsOneWidget,
      );
      expect(
        find.text('Work took 30% less time than planned over the last 7 days. '
            'Today may hold more than the bar suggests.'),
        findsOneWidget,
      );
    });

    testWidgets('the opening line is drawn from the direction pool',
        (tester) async {
      for (var draw = 0; draw < 8; draw++) {
        await tester.pumpWidget(_host(
          direction: EstimateNoteDirection.runningShort,
          figure: shortFigure,
          onDismiss: () {},
          line1Draw: draw,
        ));
        final line1 = tester
            .widget<Text>(find.descendant(
              of: find.byType(EstimateNoteView),
              matching: find.byType(Text),
            ).first)
            .data;
        expect(estimateNoteShortLinePool, contains(line1));

        await tester.pumpWidget(_host(
          direction: EstimateNoteDirection.runningLong,
          figure: longFigure,
          onDismiss: () {},
          line1Draw: draw,
        ));
        final longLine1 = tester
            .widget<Text>(find.descendant(
              of: find.byType(EstimateNoteView),
              matching: find.byType(Text),
            ).first)
            .data;
        expect(estimateNoteLongLinePool, contains(longLine1));
      }
    });

    test('every pool line is reachable from a draw', () {
      for (var draw = 0; draw < 8; draw++) {
        final short = estimateNoteShortLinePool[draw % estimateNoteShortLinePool.length];
        final long = estimateNoteLongLinePool[draw % estimateNoteLongLinePool.length];
        expect(estimateNoteShortLinePool, contains(short));
        expect(estimateNoteLongLinePool, contains(long));
      }
      expect(estimateNoteShortLinePool, hasLength(2));
      expect(estimateNoteLongLinePool, hasLength(2));
    });

    test('the word Nudge appears in no copy the note can show', () {
      final strings = <String>[
        ...estimateNoteShortLinePool,
        ...estimateNoteLongLinePool,
        estimateNoteSecondLine(
          direction: EstimateNoteDirection.runningShort,
          figure: shortFigure,
        ),
        estimateNoteSecondLine(
          direction: EstimateNoteDirection.runningLong,
          figure: longFigure,
        ),
        estimateNoteSemanticsLabel(
          direction: EstimateNoteDirection.runningShort,
          figure: shortFigure,
        ),
        estimateNoteSemanticsLabel(
          direction: EstimateNoteDirection.runningLong,
          figure: longFigure,
        ),
      ];
      for (final string in strings) {
        expect(string.toLowerCase(), isNot(contains('nudge')));
      }
    });
  });

  group('the Estimate note semantics', () {
    testWidgets('a screen reader reads the note and offers Dismiss',
        (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_host(
        direction: EstimateNoteDirection.runningShort,
        figure: shortFigure,
        onDismiss: () {},
      ));

      final node = _nodeWithLabel(
        tester,
        'Estimate note: over the last 7 days, work took 30% longer than '
        'planned. Your estimates have run short.',
      );
      expect(_dismissActionLabels(node), contains('Dismiss'));
      handle.dispose();
    });

    testWidgets('the long note reads the long sentence', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_host(
        direction: EstimateNoteDirection.runningLong,
        figure: longFigure,
        onDismiss: () {},
      ));

      final node = _nodeWithLabel(
        tester,
        'Estimate note: over the last 7 days, work took 30% less time than '
        'planned. Your estimates have run long.',
      );
      expect(
        node.label,
        'Estimate note: over the last 7 days, work took 30% less time than '
        'planned. Your estimates have run long.',
      );
      handle.dispose();
    });

    testWidgets('the Dismiss action dismisses the note', (tester) async {
      final handle = tester.ensureSemantics();
      var dismissed = false;
      await tester.pumpWidget(_host(
        direction: EstimateNoteDirection.runningShort,
        figure: shortFigure,
        onDismiss: () => dismissed = true,
      ));

      final node = _nodeWithLabel(
        tester,
        'Estimate note: over the last 7 days, work took 30% longer than '
        'planned. Your estimates have run short.',
      );
      final ids =
          node.getSemanticsData().customSemanticsActionIds ?? const <int>[];
      final dismissId = ids.firstWhere(
        (id) => CustomSemanticsAction.getAction(id)?.label == 'Dismiss',
      );
      node.owner!.performAction(
        node.id,
        SemanticsAction.customAction,
        dismissId,
      );
      expect(dismissed, isTrue);
      handle.dispose();
    });
  });

  group('the Estimate note affordances', () {
    testWidgets('swiping the note dismisses it', (tester) async {
      var dismissed = false;
      await tester.pumpWidget(_host(
        direction: EstimateNoteDirection.runningShort,
        figure: shortFigure,
        onDismiss: () => dismissed = true,
      ));

      await tester.drag(find.byType(EstimateNoteView), const Offset(-600, 0));
      await tester.pumpAndSettle();

      expect(dismissed, isTrue);
    });

    testWidgets('the note is not tappable', (tester) async {
      await tester.pumpWidget(_host(
        direction: EstimateNoteDirection.runningShort,
        figure: shortFigure,
        onDismiss: () {},
      ));

      expect(
        find.descendant(
          of: find.byType(EstimateNoteView),
          matching: find.byType(InkWell),
        ),
        findsNothing,
      );
      final detectors = tester.widgetList<GestureDetector>(
        find.descendant(
          of: find.byType(EstimateNoteView),
          matching: find.byType(GestureDetector),
        ),
      );
      for (final detector in detectors) {
        expect(detector.onTap, isNull, reason: 'the note is not tappable');
      }
    });

    testWidgets('the note wears only neutral colours', (tester) async {
      await tester.pumpWidget(_host(
        direction: EstimateNoteDirection.runningShort,
        figure: shortFigure,
        onDismiss: () {},
      ));

      final colours = <Color>{};
      final container = tester.widget<Container>(
        find.descendant(
          of: find.byType(EstimateNoteView),
          matching: find.byType(Container),
        ).first,
      );
      final decoration = container.decoration! as BoxDecoration;
      colours.add(decoration.color!);
      colours.add((decoration.border! as Border).top.color);
      colours.add(tester
          .widget<Icon>(find.descendant(
            of: find.byType(EstimateNoteView),
            matching: find.byType(Icon),
          ))
          .color!);
      for (final text
          in tester.widgetList<Text>(find.descendant(
        of: find.byType(EstimateNoteView),
        matching: find.byType(Text),
      ))) {
        colours.add(text.style!.color!);
      }

      expect(
        colours,
        {
          const Color(0xFFF9FAFB), // the fill
          const Color(0xFFE5E7EB), // the border
          const Color(0xFF4B5563), // the glyph
          const Color(0xFF6B7280), // the second line
          const Color(0xFF1A1A2E), // the first line, in ink
        },
      );
    });
  });

  group('the Estimate note on the step', () {
    testWidgets('a swipe hides the note and records the day', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final now = DateTime(2026, 12, 14, 9, 30);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            clockProvider.overrideWithValue(() => now),
            estimateNoteProvider.overrideWith(
              (_) async => EstimateNoteReading(
                direction: EstimateNoteDirection.runningShort,
                figure: shortFigure,
              ),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: EstimateNote()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(EstimateNoteView), findsOneWidget);

      await tester.drag(find.byType(EstimateNoteView), const Offset(-600, 0));
      await tester.pumpAndSettle();

      expect(find.byType(EstimateNoteView), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(estimateNoteDismissedOnKey), '2026-12-14');
    });

    testWidgets('a phone that refuses the dismissal hides the note without '
        'an error', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = RefusingPreferencesStore(
        refusedKeySuffix: estimateNoteDismissedOnKey,
      )..throwing = true;
      SharedPreferencesStorePlatform.instance = store;
      final now = DateTime(2026, 12, 14, 9, 30);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            clockProvider.overrideWithValue(() => now),
            estimateNoteProvider.overrideWith(
              (_) async => EstimateNoteReading(
                direction: EstimateNoteDirection.runningShort,
                figure: shortFigure,
              ),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: EstimateNote()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(EstimateNoteView), findsOneWidget);

      await tester.drag(find.byType(EstimateNoteView), const Offset(-600, 0));
      await tester.pumpAndSettle();

      // The note is gone, and the phone's refusal raised nothing.
      expect(find.byType(EstimateNoteView), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
