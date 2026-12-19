/// The boundary between a screen and the database.
///
/// A screen holds no DAO and no database: it reads and writes through
/// providers. This is a source scan, not a behaviour test — it fails the
/// build the day a screen reaches for a DAO or for the database provider.
///
/// A DAO's pure static helpers are not data access. `ActionDao.isStoppedAtLimit`
/// is a predicate over a row the caller already holds, so a screen may call
/// it and the DAO is not changed for it.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

List<File> _dartFiles(String directory) => [
      for (final entity in Directory(directory).listSync(recursive: true))
        if (entity is File && entity.path.endsWith('.dart')) entity,
    ];

/// A screen that reaches for the database or for a DAO.
///
/// The DAO pattern is a lowercase member ending in `Dao` — `db.todoDao`,
/// `.focusSessionDao` — which leaves a static helper such as
/// `ActionDao.isStoppedAtLimit` alone: there the name after the dot does not
/// end in `Dao`.
final RegExp _reachesTheDatabase = RegExp(
  r'databaseProvider|GtdDatabase|\.[a-z][A-Za-z]*Dao\b',
);

void main() {
  test('no screen under lib/screens reaches the database', () {
    final offenders = <String>[];
    for (final file in _dartFiles('lib/screens')) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final code = lines[i].split('//').first;
        if (!_reachesTheDatabase.hasMatch(code)) continue;
        offenders.add('${file.path}:${i + 1}: ${lines[i].trim()}');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: 'a screen reads and writes through a provider. Route the call '
          'through a provider (or a notifier that owns it) and take the DAO '
          'out of the screen.',
    );
  });
}
