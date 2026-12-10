/// The arrival path runs in a headless engine, and it may not open the store.
///
/// The arrival notification tells the user what is due at a Place, and it does
/// so while Jeeves is closed: the OS wakes a background engine, which has no
/// Riverpod container and no store. So the foreground app writes the facts
/// down, and the background code reads them.
///
/// This test walks the imports of that background code and fails when they
/// reach the store — the drift database, or anything in `lib/database/`. The
/// rule that says whether a Habit is for a day lives in `models/`, so both the
/// foreground and the background judge a Habit the same way.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// The file the background engine starts at.
const String _entryPoint = 'lib/services/arrival_background_entry_point.dart';

/// The import or export of a file: the URI it names.
final RegExp _directive =
    RegExp(r"(?:^|\n)\s*(?:import|export)\s+'([^']+)'");

void main() {
  test('the arrival path never reaches the store', () {
    final lib = _libDirectory();
    final visited = <String>{};
    final uris = <String>{};
    final queue = <String>[p.join(lib.parent.path, _entryPoint)];

    while (queue.isNotEmpty) {
      final file = queue.removeLast();
      if (!visited.add(file)) continue;
      if (!File(file).existsSync()) {
        fail('the arrival path imports a file that is not there: $file');
      }
      final source = File(file).readAsStringSync();
      for (final match in _directive.allMatches(source)) {
        final uri = match.group(1)!;
        uris.add(uri);
        final target = _resolve(lib, file, uri);
        if (target != null) queue.add(target);
      }
    }

    final storeFiles = visited
        .where((file) => p.isWithin(lib.path, file))
        .where((file) => p.split(p.relative(file, from: lib.path)).first == 'database')
        .toList();
    expect(storeFiles, isEmpty,
        reason: 'the arrival path reaches the store: $storeFiles');
    expect(
        uris.where((uri) => uri.startsWith('package:drift')), isEmpty,
        reason: 'the arrival path reaches drift');
  });

  test('the arrival path judges a Habit by the shared rule', () {
    final lib = _libDirectory();
    final visited = <String>{};
    final queue = <String>[p.join(lib.parent.path, _entryPoint)];

    while (queue.isNotEmpty) {
      final file = queue.removeLast();
      if (!visited.add(file)) continue;
      if (!File(file).existsSync()) continue;
      final source = File(file).readAsStringSync();
      for (final match in _directive.allMatches(source)) {
        final target = _resolve(lib, file, match.group(1)!);
        if (target != null) queue.add(target);
      }
    }

    expect(
      visited.any((file) =>
          p.relative(file, from: lib.path).replaceAll('\\', '/') ==
              'models/habit_for_day.dart'),
      isTrue,
      reason: 'the arrival path does not reach the shared rule',
    );
  });
}

/// The app's `lib` directory, found from the working directory.
Directory _libDirectory() {
  var directory = Directory.current;
  for (var depth = 0; depth < 6; depth++) {
    final candidate = Directory(p.join(directory.path, 'lib'));
    if (candidate.existsSync() &&
        File(p.join(directory.path, 'pubspec.yaml')).existsSync()) {
      return candidate;
    }
    final parent = directory.parent;
    if (parent.path == directory.path) break;
    directory = parent;
  }
  throw StateError('the app\'s lib directory was not found');
}

/// The file the import [uri] in [file] names, or null when it names no file
/// of this app.
String? _resolve(Directory lib, String file, String uri) {
  if (uri.startsWith('package:jeeves/')) {
    return p.join(lib.path, p.joinAll(uri.substring('package:jeeves/'.length).split('/')));
  }
  if (uri.startsWith('dart:') || uri.contains(':')) return null;
  return p.normalize(p.join(p.dirname(file), uri));
}
