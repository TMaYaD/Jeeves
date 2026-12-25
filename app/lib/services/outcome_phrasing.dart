/// What the phone's model is asked, and what its answer is made of
/// (issue #1433).
///
/// The prompt is the only place the wording of a suggestion is decided, so a
/// weak answer is fixed here and nowhere else. The clean-up keeps whatever the
/// model says down to one short line of plain text: the suggestion is shown to
/// the user and never run.
library;

const int _maxTitleCharacters = 500;
const int _maxNotesCharacters = 1000;
const int _maxSuggestionCharacters = 120;

const String _instruction = '''
Rewrite the note as the finished result the person wants: how things are once it is done, not something to do.
Answer with the result only: one line, at most 12 words, in the language of the note. Use only what the note says.
Note: call dentist
Result: Teeth cleaned and checked for the year
Note: car insurance
Result: Car insurance renewed
Note: talk to Sam about the roof leak
Result: Roof leak fixed
''';

const Map<String, String> _quotePairs = {
  '"': '"',
  "'": "'",
  '“': '”',
  '‘': '’',
};

const List<String> _bullets = ['-', '*', '•'];

const String _endPunctuation = '.!?,;:';

/// The prompt that asks for a Capture's Outcome title.
String outcomePhrasingPrompt({required String title, String? notes}) {
  final prompt = StringBuffer(_instruction)
    ..writeln('Note: ${_cut(title, _maxTitleCharacters)}');
  if (notes != null && notes.trim().isNotEmpty) {
    prompt.writeln('Details: ${_cut(notes, _maxNotesCharacters)}');
  }
  prompt.write('Result:');
  return prompt.toString();
}

/// The model's answer as one line of text, or null when it is not a suggestion
/// worth offering.
String? cleanOutcomeSuggestion(String? raw, {required String captureTitle}) {
  if (raw == null) return null;
  var text = raw
      .split('\n')
      .map((line) => line.trim())
      .firstWhere((line) => line.isNotEmpty, orElse: () => '');

  var stripped = true;
  while (stripped) {
    stripped = false;
    if (text.length >= 7 && text.substring(0, 7).toLowerCase() == 'result:') {
      text = text.substring(7).trimLeft();
      stripped = true;
      continue;
    }
    for (final bullet in _bullets) {
      if (text.startsWith(bullet)) {
        text = text.substring(bullet.length).trimLeft();
        stripped = true;
      }
    }
    if (text.length >= 2 && _quotePairs[text[0]] == text[text.length - 1]) {
      text = text.substring(1, text.length - 1).trim();
      stripped = true;
    }
    // The stop is stripped here, inside the loop, so that a stop written
    // outside the quotes still leaves a pair for the step above to see:
    // `"Roof leak fixed".` is an answer in quotes, not a quoted full stop.
    if (text.endsWith('.')) {
      text = text.substring(0, text.length - 1);
      stripped = true;
    }
  }

  text = text.replaceAll(RegExp(r'\s+'), ' ').trim();

  if (text.isEmpty || text.length > _maxSuggestionCharacters) return null;
  if (_sameText(text, captureTitle)) return null;
  return text;
}

String _cut(String text, int most) =>
    text.length > most ? text.substring(0, most) : text;

bool _sameText(String suggestion, String captureTitle) {
  String withoutEndPunctuation(String text) {
    var end = text.trim().toLowerCase();
    while (end.isNotEmpty && _endPunctuation.contains(end[end.length - 1])) {
      end = end.substring(0, end.length - 1);
    }
    return end;
  }

  return withoutEndPunctuation(suggestion) == withoutEndPunctuation(captureTitle);
}
