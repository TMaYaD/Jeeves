/// The prompt the phone's model is asked, and what its answer is made of
/// (issue #1433).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/outcome_phrasing.dart';

void main() {
  group('outcomePhrasingPrompt', () {
    test('asks for the finished result, with the note last', () {
      final prompt = outcomePhrasingPrompt(title: 'call dentist');

      expect(prompt, startsWith('Rewrite the note as the finished result'));
      expect(prompt, contains('not something to do.'));
      expect(
        prompt,
        contains('one line, at most 12 words, in the language of the note.'),
      );
      expect(prompt, contains('Note: call dentist\nResult: Teeth cleaned'));
      expect(prompt, endsWith('Note: call dentist\nResult:'));
    });

    test('the worked examples are in the prompt', () {
      final prompt = outcomePhrasingPrompt(title: 'call dentist');

      expect(prompt, contains('Note: car insurance\nResult: Car insurance'));
      expect(prompt, contains('Note: talk to Sam about the roof leak'));
    });

    test('a Capture with notes gets a Details line', () {
      final prompt = outcomePhrasingPrompt(
        title: 'call dentist',
        notes: 'ask about the crown',
      );

      expect(
        prompt,
        endsWith(
          'Note: call dentist\nDetails: ask about the crown\nResult:',
        ),
      );
    });

    test('a Capture with no notes has no Details line', () {
      expect(outcomePhrasingPrompt(title: 'gym'), isNot(contains('Details:')));
      expect(
        outcomePhrasingPrompt(title: 'gym', notes: '   '),
        isNot(contains('Details:')),
      );
    });

    test('a long title is cut to 500 characters', () {
      final prompt = outcomePhrasingPrompt(title: 'x' * 600);

      expect(prompt, endsWith('Note: ${'x' * 500}\nResult:'));
    });

    test('long notes are cut to 1000 characters', () {
      final prompt = outcomePhrasingPrompt(
        title: 'gym',
        notes: 'y' * 1500,
      );

      expect(prompt, endsWith('Details: ${'y' * 1000}\nResult:'));
    });
  });

  group('cleanOutcomeSuggestion', () {
    test('keeps an answer that reads as a result', () {
      expect(
        cleanOutcomeSuggestion(
          'Passport renewed',
          captureTitle: 'passport',
        ),
        'Passport renewed',
      );
    });

    test('no answer is no suggestion', () {
      expect(cleanOutcomeSuggestion(null, captureTitle: 'gym'), isNull);
      expect(cleanOutcomeSuggestion('', captureTitle: 'gym'), isNull);
      expect(cleanOutcomeSuggestion('  \n  ', captureTitle: 'gym'), isNull);
    });

    test('only the first non-blank line is taken', () {
      expect(
        cleanOutcomeSuggestion(
          '\n  Roof leak fixed  \nResult: something else',
          captureTitle: 'talk to Sam about the roof leak',
        ),
        'Roof leak fixed',
      );
    });

    test('a leading Result: is stripped', () {
      expect(
        cleanOutcomeSuggestion(
          'Result: Car insurance renewed',
          captureTitle: 'car insurance',
        ),
        'Car insurance renewed',
      );
    });

    test('a leading bullet is stripped', () {
      for (final bullet in ['-', '*', '•']) {
        expect(
          cleanOutcomeSuggestion(
            '$bullet Roof leak fixed',
            captureTitle: 'talk to Sam about the roof leak',
          ),
          'Roof leak fixed',
          reason: 'bullet "$bullet"',
        );
      }
    });

    test('surrounding quotes are stripped', () {
      expect(
        cleanOutcomeSuggestion(
          '"Roof leak fixed"',
          captureTitle: 'talk to Sam about the roof leak',
        ),
        'Roof leak fixed',
      );
      expect(
        cleanOutcomeSuggestion(
          '“Roof leak fixed”',
          captureTitle: 'talk to Sam about the roof leak',
        ),
        'Roof leak fixed',
      );
    });

    test('a final full stop is stripped', () {
      expect(
        cleanOutcomeSuggestion(
          'Roof leak fixed.',
          captureTitle: 'talk to Sam about the roof leak',
        ),
        'Roof leak fixed',
      );
    });

    test('a full stop that follows the closing quote is stripped too', () {
      expect(
        cleanOutcomeSuggestion(
          '"Roof leak fixed".',
          captureTitle: 'talk to Sam about the roof leak',
        ),
        'Roof leak fixed',
      );
      expect(
        cleanOutcomeSuggestion(
          'Result: “Roof leak fixed”.',
          captureTitle: 'talk to Sam about the roof leak',
        ),
        'Roof leak fixed',
      );
    });

    test('runs of spaces collapse to one', () {
      expect(
        cleanOutcomeSuggestion(
          'Roof   leak  fixed',
          captureTitle: 'talk to Sam about the roof leak',
        ),
        'Roof leak fixed',
      );
    });

    test('an answer over 120 characters is no suggestion', () {
      expect(
        cleanOutcomeSuggestion('z' * 121, captureTitle: 'gym'),
        isNull,
      );
      expect(
        cleanOutcomeSuggestion('z' * 120, captureTitle: 'gym'),
        'z' * 120,
      );
    });

    test('the Capture title itself is no suggestion', () {
      expect(
        cleanOutcomeSuggestion('Call dentist', captureTitle: 'call dentist'),
        isNull,
      );
      expect(
        cleanOutcomeSuggestion(
          'Result: "Call dentist."',
          captureTitle: 'call dentist',
        ),
        isNull,
      );
      expect(
        cleanOutcomeSuggestion('gym!', captureTitle: 'Gym'),
        isNull,
      );
    });
  });
}
