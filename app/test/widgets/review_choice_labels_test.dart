/// Unit tests for the shared review-choice label map (#1522).
///
/// One map per list type serves both ceremonies, so the same choice never
/// carries two different labels.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/widgets/process_to_handlers.dart';
import 'package:jeeves/widgets/review_choice_labels.dart';

void main() {
  const currentActionText = 'Email Trixy';

  group('an Outcome reviewed on Waiting For', () {
    test('keeps "Still waiting" and updates the current Action', () {
      expect(
        reviewChoiceLabels(
          ReviewedList.waitingFor,
          currentActionText: currentActionText,
        ),
        {
          ProcessAction.keep: 'Still waiting',
          ProcessAction.next: 'Update next action…',
        },
      );
    });

    test('sets the first Action when there is none', () {
      expect(
        reviewChoiceLabels(ReviewedList.waitingFor),
        {
          ProcessAction.keep: 'Still waiting',
          ProcessAction.next: 'Set next action…',
        },
      );
    });

    test('sets the first Action when the current Action text is blank', () {
      expect(
        reviewChoiceLabels(ReviewedList.waitingFor, currentActionText: '   '),
        {
          ProcessAction.keep: 'Still waiting',
          ProcessAction.next: 'Set next action…',
        },
      );
    });
  });

  group('an Outcome reviewed on Next', () {
    test('keeps "Still relevant" and updates the current Action', () {
      expect(
        reviewChoiceLabels(
          ReviewedList.next,
          currentActionText: currentActionText,
        ),
        {
          ProcessAction.keep: 'Still relevant',
          ProcessAction.next: 'Update next action…',
        },
      );
    });

    test('sets the first Action when there is none', () {
      expect(
        reviewChoiceLabels(ReviewedList.next),
        {
          ProcessAction.keep: 'Still relevant',
          ProcessAction.next: 'Set next action…',
        },
      );
    });

    test('sets the first Action when the current Action text is blank', () {
      expect(
        reviewChoiceLabels(ReviewedList.next, currentActionText: '   '),
        {
          ProcessAction.keep: 'Still relevant',
          ProcessAction.next: 'Set next action…',
        },
      );
    });
  });

  group('an Outcome reviewed on Someday/Maybe', () {
    test('keeps "Keep on Someday" and promotes with "Next Action…"', () {
      expect(
        reviewChoiceLabels(
          ReviewedList.somedayMaybe,
          currentActionText: currentActionText,
        ),
        {
          ProcessAction.keep: 'Keep on Someday',
          ProcessAction.next: 'Next Action…',
        },
      );
    });

    test('reads the same with no current Action', () {
      expect(
        reviewChoiceLabels(ReviewedList.somedayMaybe),
        {
          ProcessAction.keep: 'Keep on Someday',
          ProcessAction.next: 'Next Action…',
        },
      );
    });

    test('reads the same with a blank current Action', () {
      expect(
        reviewChoiceLabels(ReviewedList.somedayMaybe, currentActionText: '   '),
        {
          ProcessAction.keep: 'Keep on Someday',
          ProcessAction.next: 'Next Action…',
        },
      );
    });
  });
}
