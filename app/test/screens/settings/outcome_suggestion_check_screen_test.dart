import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/outcome_suggestion_provider.dart';
import 'package:jeeves/screens/settings/outcome_suggestion_check_screen.dart';

import '../../helpers/fake_on_device_model.dart';

Future<void> _pumpCheck(WidgetTester tester, FakeOnDeviceModel model) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [onDeviceModelProvider.overrideWithValue(model)],
      child: const MaterialApp(home: OutcomeSuggestionCheckScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('the median the check reports', () {
    test('an odd number of times is the middle one', () {
      expect(medianMs([900, 100, 400]), 400);
    });

    test('an even number of times is the mean of the two middle ones', () {
      expect(medianMs([1000, 200, 400, 600]), 500);
      expect(medianMs([1, 2]), 2, reason: 'a half millisecond rounds up');
    });
  });

  group('Outcome suggestion check', () {
    testWidgets('a phone without the model says so and offers nothing to run',
        (tester) async {
      final model = FakeOnDeviceModel(ready: false);

      await _pumpCheck(tester, model);

      expect(find.text("This phone's built-in model is not ready."),
          findsOneWidget);
      expect(find.byKey(const Key('outcome_suggestion_check_run')),
          findsNothing);
      expect(model.prompts, isEmpty,
          reason: 'a phone without the model is never asked anything');
    });

    testWidgets('Run lists the twelve samples and the median',
        (tester) async {
      final model = FakeOnDeviceModel(answer: 'Teeth cleaned and checked');

      await _pumpCheck(tester, model);
      await tester.tap(find.byKey(const Key('outcome_suggestion_check_run')));
      await tester.pumpAndSettle();

      for (var i = 0; i < 12; i++) {
        expect(find.byKey(Key('outcome_suggestion_check_row_$i')),
            findsOneWidget);
      }
      expect(find.text('book flights for Goa'), findsOneWidget);
      expect(find.text('llamar al banco'), findsOneWidget);
      expect(find.byKey(const Key('outcome_suggestion_check_median')),
          findsOneWidget);
      expect(model.prompts, hasLength(12),
          reason: 'every sample goes through the same prompt the app uses');
    });

    testWidgets('a sample the model could not answer reads "No suggestion"',
        (tester) async {
      final model = FakeOnDeviceModel(answer: null);

      await _pumpCheck(tester, model);
      await tester.tap(find.byKey(const Key('outcome_suggestion_check_run')));
      await tester.pumpAndSettle();

      expect(find.text('No suggestion'), findsNWidgets(12));
      expect(find.byKey(const Key('outcome_suggestion_check_median')),
          findsOneWidget);
    });
  });
}
