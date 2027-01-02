/// What the Project sheet says about several chosen Outcomes (issue #1775).
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/project_placement.dart';
import 'package:jeeves/widgets/project_selection_text.dart';

const _names = {
  'p-1': 'Village concert',
  'p-2': 'Aunt Agatha’s visit',
  'p-3': 'Move house',
};

ChosenOutcome _outcome(String title, [String? projectId]) =>
    (id: title, title: title, projectId: projectId);

ProjectSelectionText _say(List<ChosenOutcome> chosen) =>
    describeProjectSelection(chosen, _names);

void main() {
  group('with no Project among them', () {
    test('asks for a name and lists the Outcomes', () {
      final said = _say([_outcome('Get quotes'), _outcome('Pack')]);

      expect(said.title, 'What would you call the whole thing?');
      expect(said.line, 'For Get quotes and Pack');
      expect(said.tickedProjectId, isNull);
      expect(said.takeOutLabel, isNull);
    });

    test('names up to three, then counts the rest', () {
      List<ChosenOutcome> of(int count) =>
          [for (var i = 1; i <= count; i++) _outcome('O$i')];

      expect(_say(of(1)).line, 'For O1');
      expect(_say(of(3)).line, 'For O1, O2 and O3');
      expect(_say(of(4)).line, 'For O1, O2 and 2 more');
      expect(_say(of(12)).line, 'For O1, O2 and 10 more');
    });

    test('an id that names no Project counts as none', () {
      final said = _say([_outcome('Pack', 'gone')]);

      expect(said.title, 'What would you call the whole thing?');
      expect(said.takeOutLabel, isNull);
    });
  });

  group('all in one Project', () {
    test('ticks it and offers to take them out', () {
      final said = _say([
        _outcome('Get quotes', 'p-1'),
        _outcome('Pack', 'p-1'),
      ]);

      expect(said.title, 'Project');
      expect(said.line, 'For Get quotes and Pack');
      expect(said.tickedProjectId, 'p-1');
      expect(said.takeOutLabel, 'Take them out of Village concert');
    });

    test('says "it" of one', () {
      expect(_say([_outcome('Pack', 'p-1')]).takeOutLabel,
          'Take it out of Village concert');
    });
  });

  group('in more than one place', () {
    test('one Project and none', () {
      final said = _say([_outcome('Get quotes', 'p-1'), _outcome('Pack')]);

      expect(said.title, 'Project');
      expect(said.line,
          '2 Outcomes: from Village concert and one with no Project.');
      expect(said.tickedProjectId, isNull);
      expect(said.takeOutLabel, 'Take them out of Village concert');
    });

    test('two Projects', () {
      final said = _say([_outcome('A', 'p-1'), _outcome('B', 'p-2')]);

      expect(said.line,
          '2 Outcomes: from Village concert and from Aunt Agatha’s visit.');
      expect(said.tickedProjectId, isNull);
      expect(said.takeOutLabel, 'Take them out of their Projects');
    });

    test('two Projects and none, each named once in selection order', () {
      final said = _say([
        _outcome('A', 'p-2'),
        _outcome('B'),
        _outcome('C', 'p-1'),
        _outcome('D', 'p-2'),
      ]);

      expect(
          said.line,
          '4 Outcomes: from Aunt Agatha’s visit, from Village concert, '
          'and one with no Project.');
    });

    test('three Projects and several with none', () {
      final said = _say([
        _outcome('A', 'p-1'),
        _outcome('B', 'p-2'),
        _outcome('C', 'p-3'),
        _outcome('D'),
        _outcome('E', 'gone'),
      ]);

      expect(
          said.line,
          '5 Outcomes: from Village concert, from Aunt Agatha’s visit, '
          'from Move house, and 2 with no Project.');
    });
  });
}
