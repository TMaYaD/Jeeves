/// The optional **Time spent** field of an Outcome card (issue #1347).
///
/// The field takes minutes by hand. These tests pin the three things a user
/// can get wrong: it takes digits only, it refuses a value past the ceiling,
/// and an empty field is a legitimate answer — "no time was logged", not an
/// error.
@TestOn('!browser')
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/estimate.dart';
import 'package:jeeves/widgets/logged_time_field.dart';

void main() {
  /// Mounts the field and returns the controller it writes into.
  Future<TextEditingController> pumpField(
    WidgetTester tester, {
    TextEditingController? controller,
    ValueChanged<int?>? onChanged,
    String? message,
  }) async {
    final owned = controller ?? TextEditingController();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: LoggedTimeField(
          controller: owned,
          onChanged: onChanged,
          message: message,
        ),
      ),
    ));
    return owned;
  }

  group('typing minutes', () {
    testWidgets('reports the minutes as they are typed', (tester) async {
      int? reported;
      final controller =
          await pumpField(tester, onChanged: (m) => reported = m);

      await tester.enterText(find.byKey(const Key('logged_time_field')), '25');
      await tester.pump();

      expect(controller.text, '25');
      expect(reported, 25);
    });

    testWidgets('takes digits only', (tester) async {
      final controller = await pumpField(tester);

      await tester.enterText(
        find.byKey(const Key('logged_time_field')),
        '1a2b',
      );
      await tester.pump();

      expect(controller.text, '12', reason: 'letters never reach the field');
    });

    testWidgets('reports nothing while the field is empty', (tester) async {
      int? reported;
      await pumpField(tester, onChanged: (m) => reported = m);

      await tester.enterText(find.byKey(const Key('logged_time_field')), '');
      await tester.pump();

      expect(reported, isNull);
    });

    testWidgets('reports nothing for zero minutes', (tester) async {
      int? reported;
      await pumpField(tester, onChanged: (m) => reported = m);

      await tester.enterText(find.byKey(const Key('logged_time_field')), '0');
      await tester.pump();

      expect(reported, isNull, reason: 'zero minutes is no time at all');
    });
  });

  group('quick picks', () {
    testWidgets('put their minutes in the field and report them',
        (tester) async {
      int? reported;
      final controller =
          await pumpField(tester, onChanged: (m) => reported = m);

      await tester.tap(find.byKey(const Key('logged_time_quick_15')));
      await tester.pump();

      expect(controller.text, '15');
      expect(reported, 15);
    });

    testWidgets('offer 15, 30 and 60 minutes', (tester) async {
      await pumpField(tester);

      expect(find.byKey(const Key('logged_time_quick_15')), findsOneWidget);
      expect(find.byKey(const Key('logged_time_quick_30')), findsOneWidget);
      expect(find.byKey(const Key('logged_time_quick_60')), findsOneWidget);
    });

    testWidgets('replace what was typed', (tester) async {
      final controller = await pumpField(tester);

      await tester.enterText(find.byKey(const Key('logged_time_field')), '45');
      await tester.pump();
      await tester.tap(find.byKey(const Key('logged_time_quick_60')));
      await tester.pump();

      expect(controller.text, '60');
    });
  });

  group('a message', () {
    testWidgets('is said under the field', (tester) async {
      await pumpField(tester, message: 'The time could not be saved.');

      expect(find.byKey(const Key('logged_time_message')), findsOneWidget);
      expect(find.text('The time could not be saved.'), findsOneWidget,
          reason: 'the reason is on the card, not in a SnackBar');
    });

    testWidgets('is not said when there is none', (tester) async {
      await pumpField(tester);

      expect(find.byKey(const Key('logged_time_message')), findsNothing);
    });
  });

  group('the ceiling', () {
    testWidgets('refuses a value past the top of the ladder',
        (tester) async {
      int? reported;
      await pumpField(tester, onChanged: (m) => reported = m);

      await tester.enterText(
          find.byKey(const Key('logged_time_field')), '601');
      await tester.pump();

      expect(reported, isNull);
      expect(
        find.textContaining('more than'),
        findsOneWidget,
        reason: 'the field says why the value was not taken',
      );
    });

    testWidgets('takes the top of the ladder itself', (tester) async {
      int? reported;
      await pumpField(tester, onChanged: (m) => reported = m);

      await tester.enterText(
          find.byKey(const Key('logged_time_field')), '$kMaxEstimateMinutes');
      await tester.pump();

      expect(reported, kMaxEstimateMinutes);
      expect(find.textContaining('more than'), findsNothing);
    });

    testWidgets('refuses a value no int can hold', (tester) async {
      int? reported;
      await pumpField(tester, onChanged: (m) => reported = m);

      await tester.enterText(
          find.byKey(const Key('logged_time_field')), '9223372036854775808');
      await tester.pump();

      expect(reported, isNull,
          reason: 'minutes no int can hold are not minutes');
      expect(
        find.textContaining('more than'),
        findsOneWidget,
        reason: 'the field says why the value was not taken',
      );
    });
  });

  group('isOverCeiling', () {
    test('is false for an empty field', () {
      expect(LoggedTimeField.isOverCeiling(TextEditingController()), isFalse);
    });

    test('is false for a value at the ceiling', () {
      expect(
        LoggedTimeField.isOverCeiling(
            TextEditingController(text: '$kMaxEstimateMinutes')),
        isFalse,
      );
    });

    test('is true past the ceiling', () {
      expect(
        LoggedTimeField.isOverCeiling(
            TextEditingController(text: '${kMaxEstimateMinutes + 1}')),
        isTrue,
      );
    });

    test('is true for digits no int can hold', () {
      expect(
        LoggedTimeField.isOverCeiling(
            TextEditingController(text: '9223372036854775808')),
        isTrue,
        reason: 'such digits are more minutes than the ceiling allows',
      );
    });
  });

  group('minutesOf', () {
    test('is null for an empty field', () {
      expect(TextEditingController(text: '').minutesOf(), isNull);
    });

    test('is null for zero', () {
      expect(TextEditingController(text: '0').minutesOf(), isNull);
    });

    test('is null past the ceiling', () {
      expect(
        TextEditingController(text: '${kMaxEstimateMinutes + 1}').minutesOf(),
        isNull,
      );
    });

    test('is null for digits no int can hold', () {
      expect(
        TextEditingController(text: '9223372036854775808').minutesOf(),
        isNull,
      );
    });

    test('is the minutes otherwise', () {
      expect(TextEditingController(text: '25').minutesOf(), 25);
      expect(
        TextEditingController(text: '$kMaxEstimateMinutes').minutesOf(),
        kMaxEstimateMinutes,
      );
    });
  });
}
