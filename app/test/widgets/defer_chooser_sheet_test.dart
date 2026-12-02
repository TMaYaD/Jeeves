/// Widget tests for the Defer chooser (issue #1234).
///
/// The chooser writes nothing, so these tests pin only what it says: the two
/// ways to defer, what a dismissal means, and that both rows are reachable
/// with a finger and with a large text scale.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/widgets/defer_chooser_sheet.dart';

/// Opens the chooser from a button and records the answer.
Future<List<DeferChoice?>> _pumpAndOpen(
  WidgetTester tester, {
  TextScaler textScaler = TextScaler.noScaling,
  bool offerTimeContext = true,
}) async {
  final results = <DeferChoice?>[];
  await tester.pumpWidget(
    MaterialApp(
      // The sheet is a bottom sheet on the root navigator, so the scale has to
      // be set above it.
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: textScaler),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () async {
                results.add(
                  await showDeferChooser(
                    context,
                    offerTimeContext: offerTimeContext,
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

void main() {
  testWidgets('the Time context row answers with its choice', (tester) async {
    final results = await _pumpAndOpen(tester);

    expect(find.text('Defer until when?'), findsOneWidget);
    expect(find.text('Set a Time context'), findsOneWidget);
    expect(find.text('Someday/Maybe'), findsOneWidget);

    await tester.tap(find.byKey(const Key('defer_chooser_time_context')));
    await tester.pumpAndSettle();

    expect(results.single, DeferChoice.timeContext);
  });

  testWidgets('the Someday/Maybe row answers with its choice', (tester) async {
    final results = await _pumpAndOpen(tester);

    await tester.tap(find.byKey(const Key('defer_chooser_someday')));
    await tester.pumpAndSettle();

    expect(results.single, DeferChoice.someday);
  });

  testWidgets('without a Time context there is only the Someday/Maybe row',
      (tester) async {
    final results = await _pumpAndOpen(tester, offerTimeContext: false);

    expect(find.text('Set a Time context'), findsNothing);
    expect(find.text('Someday/Maybe'), findsOneWidget);

    await tester.tap(find.byKey(const Key('defer_chooser_someday')));
    await tester.pumpAndSettle();

    expect(results.single, DeferChoice.someday);
  });

  testWidgets('a barrier tap answers null', (tester) async {
    final results = await _pumpAndOpen(tester);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(results.single, isNull);
  });

  testWidgets('the system back answers null', (tester) async {
    final results = await _pumpAndOpen(tester);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(results.single, isNull);
  });

  testWidgets('each row is at least 48dp tall', (tester) async {
    await _pumpAndOpen(tester);

    for (final key in const [
      Key('defer_chooser_time_context'),
      Key('defer_chooser_someday'),
    ]) {
      final size = tester.getSize(find.byKey(key));
      expect(size.height, greaterThanOrEqualTo(48.0),
          reason: '$key is under the minimum tap target');
    }
  });

  testWidgets('nothing overflows at text scale 2.0', (tester) async {
    await _pumpAndOpen(tester, textScaler: const TextScaler.linear(2.0));

    expect(tester.takeException(), isNull);
    expect(find.text('Defer until when?'), findsOneWidget);
    expect(find.text('Someday/Maybe'), findsOneWidget);
  });
}
