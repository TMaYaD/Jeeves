/// The one rule every Outcome title search matches by (issue #1517).
///
/// Daily Planning, Add to Today's Plan and clarify's Outcome picker all call
/// this, so a title one of them finds is a title all of them find. The
/// function is pure, so it is tested on its own: the substring, both kinds of
/// case, the term's outer spaces and the two characters SQLite would read as
/// wildcards.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/outcome_title_match.dart';

void main() {
  test('matches a substring of the title', () {
    expect(outcomeTitleMatches('Plan the kitchen', 'kitchen'), isTrue);
    expect(outcomeTitleMatches('Plan the kitchen', 'the kit'), isTrue);
  });

  test('ignores ASCII case', () {
    expect(outcomeTitleMatches('Plan the Kitchen', 'kitchen'), isTrue);
    expect(outcomeTitleMatches('plan the kitchen', 'KITCHEN'), isTrue);
  });

  test('ignores case outside ASCII', () {
    expect(outcomeTitleMatches('Über receipts', 'über'), isTrue);
    expect(outcomeTitleMatches('Über receipts', 'ÜBER'), isTrue);
    expect(outcomeTitleMatches('Café refurb', 'CAFÉ'), isTrue);
    // The Kelvin sign folds onto a plain ASCII k.
    expect(outcomeTitleMatches('\u{212A}elvin', 'kelvin'), isTrue);
  });

  test("ignores the term's outer spaces", () {
    expect(outcomeTitleMatches('Plan the kitchen', '  kitchen  '), isTrue);
  });

  test('reads % and _ as the characters they are', () {
    expect(outcomeTitleMatches('100% done deal', '%'), isTrue);
    expect(outcomeTitleMatches('no wildcard here', '%'), isFalse);
    expect(outcomeTitleMatches('snake_case title', '_'), isTrue);
    expect(outcomeTitleMatches('no wildcard here', '_'), isFalse);
  });

  test('does not match a title that lacks the term', () {
    expect(outcomeTitleMatches('Plan the kitchen', 'bathroom'), isFalse);
    // Accents are part of the title: "uber" is not "über".
    expect(outcomeTitleMatches('Über receipts', 'uber'), isFalse);
  });
}
