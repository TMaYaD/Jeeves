/// The boundary between the filter sidebar's selections and the providers
/// that read them (issue #1523).
///
/// The sidebar's Labels, energy levels and time-estimate ceiling are three
/// pieces of state. Reading them one by one is how a list ends up applying
/// some of the sidebar and forgetting the rest. So the three selections are
/// read in exactly two places: the providers that own them, and
/// `outcome_filter_provider.dart`, which assembles them into the single
/// [OutcomeFilter] value every filtered list and Search take.
///
/// This is a source scan, not a behaviour test — it fails the build the day a
/// provider reaches past that value for a selection of its own.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The providers allowed to name a sidebar selection: the ones that own a
/// selection, and the one that gathers the three into [OutcomeFilter].
const _owners = {
  'tag_filter_provider.dart',
  'outcome_filter_provider.dart',
  'tags_provider.dart',
};

final RegExp _namesASelection = RegExp(
  r'\b(tagFilterProvider|energyFilterProvider|timeEstimateCeilingMinutesProvider)\b',
);

void main() {
  test('only the sidebar\'s own providers name its selections', () {
    final offenders = <String>[];
    for (final entity
        in Directory('lib/providers').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (_owners.contains(entity.uri.pathSegments.last)) continue;

      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        // Comments name the selections freely; code may not.
        final code = lines[i].split('//').first;
        if (!_namesASelection.hasMatch(code)) continue;
        offenders.add('${entity.path}:${i + 1}: ${lines[i].trim()}');
      }
    }

    expect(
      offenders,
      isEmpty,
      reason: 'a provider reads the sidebar through outcomeFilterProvider, '
          'so every filtered list applies all three selections the same way. '
          'Take the single OutcomeFilter value instead of a selection of its '
          'own.',
    );
  });
}
