/// Unit tests for [notesWithCaptureAdded] — the pure function that builds the
/// editable draft the user sees before a Capture's text joins an existing
/// Outcome's notes (#1191).
///
/// Pure on purpose: the draft is what the user edits, so its shape has to be
/// pinned independently of any write.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/utils/capture_note_text.dart';

void main() {
  group('notesWithCaptureAdded', () {
    test('appends the Capture title below existing notes', () {
      expect(
        notesWithCaptureAdded(
          existingNotes: 'Measured: 12 m2',
          captureTitle: 'Try the cork underlay',
        ),
        'Measured: 12 m2\n\nTry the cork underlay',
      );
    });

    test('appends the Capture notes under its title', () {
      expect(
        notesWithCaptureAdded(
          existingNotes: 'Measured: 12 m2',
          captureTitle: 'Try the cork underlay',
          captureNotes: '  6 mm sheet, from the hardware place  ',
        ),
        'Measured: 12 m2\n\nTry the cork underlay\n'
        '6 mm sheet, from the hardware place',
      );
    });

    test('null existing notes give only the Capture text', () {
      expect(
        notesWithCaptureAdded(
          existingNotes: null,
          captureTitle: 'Try the cork underlay',
        ),
        'Try the cork underlay',
      );
    });

    test('empty existing notes give only the Capture text', () {
      expect(
        notesWithCaptureAdded(
          existingNotes: '',
          captureTitle: 'Try the cork underlay',
          captureNotes: 'Ask Dana',
        ),
        'Try the cork underlay\nAsk Dana',
      );
    });

    test('whitespace-only existing notes give only the Capture text', () {
      expect(
        notesWithCaptureAdded(
          existingNotes: '   \n\t ',
          captureTitle: 'Try the cork underlay',
        ),
        'Try the cork underlay',
      );
    });

    test('trailing newlines in existing notes do not stack up', () {
      expect(
        notesWithCaptureAdded(
          existingNotes: 'Measured: 12 m2\n\n\n',
          captureTitle: 'Try the cork underlay',
        ),
        'Measured: 12 m2\n\nTry the cork underlay',
      );
    });

    test('a blank Capture note adds no line', () {
      expect(
        notesWithCaptureAdded(
          existingNotes: 'Measured: 12 m2',
          captureTitle: 'Try the cork underlay',
          captureNotes: '   ',
        ),
        'Measured: 12 m2\n\nTry the cork underlay',
      );
    });

    test('the Capture title is trimmed', () {
      expect(
        notesWithCaptureAdded(
          existingNotes: null,
          captureTitle: '  Try the cork underlay  ',
        ),
        'Try the cork underlay',
      );
    });
  });
}
