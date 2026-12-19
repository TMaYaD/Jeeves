/// The Jeeves lines for the two-minute offer and for the time up.
///
/// Both pools are the design's, verbatim. One draw serves both: the time-up
/// line is drawn with the same index as the offer's, so the two lines are one
/// voice and the sitting speaks in one register.
library;

import 'dart:math';

/// The lines the two-minute offer can draw, in pool order.
const List<String> kTwoMinuteOfferLines = [
  'Do it now, sir. It\'s better to get it out of the way.',
  'Two minutes, sir. Less time than it takes to file.',
  'Might I suggest now, sir? It will be off your mind.',
  'A small matter, sir. Shall we dispose of it at once?',
];

/// The lines the time up can draw, in pool order.
const List<String> kTwoMinuteTimeUpLines = [
  'Time to move on, sir.',
  'That will do for now, sir.',
  'It has outgrown two minutes, sir.',
  'We had best return to it, sir.',
];

/// The line index a sitting draws, from [random].
///
/// One draw per sitting: every two-minute Capture in it speaks with the same
/// line, and the time up answers with the same index.
int drawTwoMinuteLineIndex(Random random) =>
    random.nextInt(kTwoMinuteOfferLines.length);
