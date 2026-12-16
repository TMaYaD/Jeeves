/// Widget tests for the create state of the Outcome detail page
/// (GitHub issue #1358).
///
/// The page is mounted through the real route over a real router, so the test
/// sees the wiring the screen does: the title that arrives in the query, the
/// fields it holds, and the draft it hands back. It touches no database, so
/// there is none to stand up.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:jeeves/models/new_outcome_draft.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/screens/task_detail/new_outcome_screen.dart';
import 'package:jeeves/widgets/place_chip.dart';
import 'package:jeeves/widgets/time_context_sheet.dart';

/// The page the create state is pushed from. It keeps whatever the create
/// state hands back, so a test can see the result of confirming — or of
/// backing out.
class _Host extends StatefulWidget {
  const _Host({required this.title, required this.onDraft});

  final String title;
  final ValueChanged<NewOutcomeDraft?> onDraft;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          key: const Key('host_open'),
          onPressed: () async {
            final draft = await context
                .push<NewOutcomeDraft>(NewOutcomeScreen.location(widget.title));
            widget.onDraft(draft);
          },
          child: const Text('open'),
        ),
      ),
    );
  }
}

void main() {
  GoRouter? router;
  NewOutcomeDraft? draft;

  tearDown(() => router?.dispose());

  /// Mounts the app and walks to the create state.
  Future<void> open(WidgetTester tester,
      {String title = 'Call the bank'}) async {
    draft = null;
    router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => _Host(title: title, onDraft: (d) => draft = d),
        ),
        // The screen's own route, so the test drives the same definition the
        // app router uses.
        NewOutcomeScreen.route,
      ],
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('host_open')));
    await tester.pumpAndSettle();
    expect(find.byType(NewOutcomeScreen), findsOneWidget);
  }

  /// The title field's text as it stands.
  String titleText(WidgetTester tester) =>
      tester.widget<TextField>(find.byKey(const Key('new_outcome_title')))
          .controller!
          .text;

  testWidgets('the title arrives filled in', (tester) async {
    await open(tester);

    expect(find.byKey(const Key('new_outcome_title')), findsOneWidget);
    expect(titleText(tester), 'Call the bank');
  });

  testWidgets('the confirm button waits for a title', (tester) async {
    await open(tester, title: '');

    final confirm = find.byKey(const Key('new_outcome_confirm'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

    await tester.enterText(find.byKey(const Key('new_outcome_title')),
        'Call the bank');
    await tester.pump();

    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
  });

  testWidgets('confirming hands back the draft', (tester) async {
    await open(tester);

    await tester.enterText(
        find.byKey(const Key('new_outcome_notes')), 'Ring them at nine');
    await tester.pump();
    await tester.tap(find.byKey(const Key('new_outcome_confirm')));
    await tester.pumpAndSettle();

    expect(draft, isNotNull);
    expect(draft!.title, 'Call the bank');
    expect(draft!.notes, 'Ring them at nine');
    expect(draft!.priority, isNull);
    expect(draft!.energyLevel, isNull);
    expect(draft!.timeEstimateMinutes, isNull);
    expect(draft!.dueDate, isNull);
  });

  testWidgets('the title keeps its case and loses its edges', (tester) async {
    await open(tester, title: '  Call The Bank  ');

    await tester.tap(find.byKey(const Key('new_outcome_confirm')));
    await tester.pumpAndSettle();

    expect(draft!.title, 'Call The Bank');
  });

  testWidgets('backing out hands back nothing', (tester) async {
    await open(tester);

    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();

    expect(draft, isNull);
    expect(find.byType(NewOutcomeScreen), findsNothing);
  });

  testWidgets('the system back button hands back nothing', (tester) async {
    await open(tester);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(draft, isNull);
  });

  testWidgets('the attribute strip offers Priority, Energy, Estimate and Due',
      (tester) async {
    await open(tester);

    expect(find.byKey(const Key('new_outcome_attribute_priority')),
        findsOneWidget);
    expect(
        find.byKey(const Key('new_outcome_attribute_energy')), findsOneWidget);
    expect(
        find.byKey(const Key('new_outcome_attribute_time')), findsOneWidget);
    expect(find.byKey(const Key('new_outcome_attribute_due')), findsOneWidget);
    // Time and Place need a stored Outcome, so they are not here.
    expect(find.byType(TimeContextChip), findsNothing);
    expect(find.byType(PlaceChip), findsNothing);
  });

  testWidgets('a chosen Priority lands in the draft', (tester) async {
    await open(tester);

    await tester.tap(find.byKey(const Key('new_outcome_attribute_priority')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('High'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('new_outcome_confirm')));
    await tester.pumpAndSettle();

    expect(draft!.priority, OutcomePriority.high);
  });

  testWidgets('a chosen Energy level lands in the draft', (tester) async {
    await open(tester);

    await tester.tap(find.byKey(const Key('new_outcome_attribute_energy')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Medium'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('new_outcome_confirm')));
    await tester.pumpAndSettle();

    expect(draft!.energyLevel, 'medium');
  });

  testWidgets('a chosen estimate lands in the draft', (tester) async {
    await open(tester);

    await tester.tap(find.byKey(const Key('new_outcome_attribute_time')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('estimate_sheet_more')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('estimate_sheet_save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('new_outcome_confirm')));
    await tester.pumpAndSettle();

    expect(draft!.timeEstimateMinutes, 5);
  });

  testWidgets('a chosen due date lands in the draft', (tester) async {
    await open(tester);

    await tester.tap(find.byKey(const Key('new_outcome_attribute_due')));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
      of: find.byType(DatePickerDialog),
      matching: find.text('20'),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('new_outcome_confirm')));
    await tester.pumpAndSettle();

    expect(draft!.dueDate, isNotNull);
    expect(draft!.dueDate!.day, 20);
  });
}
