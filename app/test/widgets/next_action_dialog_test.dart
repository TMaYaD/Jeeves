/// Widget tests for [NextActionDialog]'s opt-in [NextActionDialog.requireAction]
/// (issue #1234).
///
/// The default behaviour is unchanged — a blank save still means "the
/// Outcome's title stands in as the Action" — so what is pinned here is the
/// opt-in: Save waits for a real phrase, and a queued Action still promotes
/// on tap.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/widgets/next_action_dialog.dart';

/// Opens the dialog from a button and records the answer.
Future<List<NextActionChoice?>> _pumpAndOpen(
  WidgetTester tester, {
  required bool requireAction,
  String initial = '',
  List<PlannedActionOption> plannedActions = const <PlannedActionOption>[],
}) async {
  final results = <NextActionChoice?>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () async {
                results.add(
                  await showNextActionDialog(
                    context,
                    initial: initial,
                    taskTitle: 'Ship the thing',
                    editingExistingAction: false,
                    plannedActions: plannedActions,
                    requireAction: requireAction,
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return results;
}

FilledButton _save(WidgetTester tester) =>
    tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'));

void main() {
  testWidgets('with requireAction, Save waits for a phrase', (tester) async {
    final results = await _pumpAndOpen(tester, requireAction: true);

    expect(_save(tester).onPressed, isNull);

    // Spaces are not a phrase.
    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    expect(_save(tester).onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'Write the summary');
    await tester.pump();
    expect(_save(tester).onPressed, isNotNull);

    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();

    final choice = results.single! as NextActionPhrase;
    expect(choice.text, 'Write the summary');
  });

  testWidgets('without requireAction, a blank save still saves an empty phrase',
      (tester) async {
    final results = await _pumpAndOpen(tester, requireAction: false);

    expect(_save(tester).onPressed, isNotNull);

    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();

    final choice = results.single! as NextActionPhrase;
    expect(choice.text, isEmpty);
  });

  testWidgets('a planned Action still promotes on tap, with requireAction on',
      (tester) async {
    final results = await _pumpAndOpen(
      tester,
      requireAction: true,
      plannedActions: const [
        (id: 'p1', text: 'Step one'),
      ],
    );

    expect(_save(tester).onPressed, isNull);

    await tester.tap(find.byKey(const Key('next_action_promote_p1')));
    await tester.pumpAndSettle();

    expect(results.single, isA<NextActionPromote>());
    expect((results.single! as NextActionPromote).actionId, 'p1');
  });
}
