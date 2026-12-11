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

/// A quoted string inside an import or export directive.
final RegExp _quoted = RegExp("\"[^\"]*\"|'[^']*'");

/// One file the arrival path reaches, and the URIs its directives name.
class _Reached {
  _Reached(this.file, this.uris);

  /// The file the arrival path reads.
  final String file;

  /// Every URI its import and export directives name.
  final List<String> uris;
}

void main() {
  test('the arrival path never reaches the store', () {
    final lib = _libDirectory();
    final reached = _reachableFiles(lib);

    final storeFiles = reached
        .map((entry) => entry.file)
        .where((file) => p.isWithin(lib.path, file))
        .where((file) => p.split(p.relative(file, from: lib.path)).first == 'database')
        .toList();
    expect(storeFiles, isEmpty,
        reason: 'the arrival path reaches the store: $storeFiles');
    expect(
        reached
            .expand((entry) => entry.uris)
            .where((uri) => uri.startsWith('package:drift')),
        isEmpty,
        reason: 'the arrival path reaches drift');
  });

  test('a quoted word in a comment is not a dependency URI', () {
    expect(
      _directiveUris("import /* 'explanation' */ 'dart:math';"),
      [
        ['dart:math']
      ],
    );
    expect(
      _directiveUris("// import 'lib/database/gtd_database.dart';\n"
          "import 'dart:math';"),
      [
        ['dart:math']
      ],
    );
  });

  test('a semicolon in a comment does not end the directive', () {
    expect(
      _directiveUris("import /* 'why'; */ 'package:drift/drift.dart';"),
      [
        ['package:drift/drift.dart']
      ],
    );
    expect(
      _directiveUris("import 'a.dart' // the stub; see below\n"
          "    if (dart.library.io) 'package:drift/drift.dart';"),
      [
        ['a.dart', 'package:drift/drift.dart']
      ],
    );
  });

  test('every directive of a source is read, wherever it stands', () {
    expect(
      _directiveUris("/* x */ import 'a.dart'; import \"b.dart\";"),
      [
        ['a.dart'],
        ['b.dart']
      ],
    );
    expect(
      _directiveUris("import'c.dart';"),
      [
        ['c.dart']
      ],
    );
  });

  test('the arrival path judges a Habit by the shared rule', () {
    final lib = _libDirectory();
    final reached = _reachableFiles(lib);

    expect(
      reached.any((entry) =>
          p.relative(entry.file, from: lib.path).replaceAll('\\', '/') ==
              'models/habit_for_day.dart'),
      isTrue,
      reason: 'the arrival path does not reach the shared rule',
    );
  });
}

/// Every file the arrival path reaches, by following its import and export
/// directives.
///
/// A directive may name more than one file: a conditional import names the
/// default file and then the file for another platform
/// (`import 'a.dart' if (dart.library.io) 'b.dart';`). Both are followed, so
/// the guard cannot be walked past. The first URI of a directive must exist;
/// a later one is a branch that only some platforms take, so a missing one is
/// left alone.
List<_Reached> _reachableFiles(Directory lib) {
  final visited = <String>{};
  final reached = <_Reached>[];
  final queue = <String>[p.join(lib.parent.path, _entryPoint)];

  while (queue.isNotEmpty) {
    final file = queue.removeLast();
    if (!visited.add(file)) continue;
    if (!File(file).existsSync()) {
      fail('the arrival path imports a file that is not there: $file');
    }
    final source = File(file).readAsStringSync();
    final uris = <String>[];
    for (final directiveUris in _directiveUris(source)) {
      uris.addAll(directiveUris);
      for (var index = 0; index < directiveUris.length; index++) {
        final target = _resolve(lib, file, directiveUris[index]);
        if (target == null) continue;
        if (index > 0 && !File(target).existsSync()) continue;
        queue.add(target);
      }
    }
    reached.add(_Reached(file, uris));
  }

  return reached;
}

/// The URIs each import or export directive of [source] names, in the order
/// the directives stand.
///
/// The source is read whole: its comments are taken out first, and what is
/// left is split into statements at the `;` that ends a directive. A comment
/// can therefore never end a directive, and a directive is found wherever it
/// stands — after a comment, without a space after the keyword, or next to
/// another directive.
List<List<String>> _directiveUris(String source) {
  final directives = <List<String>>[];
  for (final statement in _statementsWithoutComments(source)) {
    final trimmed = statement.trimLeft();
    final head = RegExp(r'^(import|export)(?![A-Za-z0-9_])')
        .firstMatch(trimmed)
        ?.group(0);
    if (head == null) continue;
    final uris = _quoted
        .allMatches(trimmed)
        .where((match) => match.group(0)!.length >= 2)
        .map((match) => match.group(0)!.substring(1, match.group(0)!.length - 1))
        .toList();
    if (uris.isNotEmpty) directives.add(uris);
  }
  return directives;
}

/// The statements of [source], with its comments taken out.
///
/// A comment may hold anything, including the `;` that ends a directive
/// (`import /* 'why'; */ 'dart:math';`), so the comments go before the
/// statements are cut apart. A quoted string is left alone: it is a URI or
/// something else, never a comment.
List<String> _statementsWithoutComments(String source) {
  final statements = <String>[];
  final out = StringBuffer();
  var index = 0;
  var quote = '';
  while (index < source.length) {
    final char = source[index];
    if (quote.isNotEmpty) {
      out.write(char);
      if (char == quote) quote = '';
      index++;
      continue;
    }
    if (char == '"' || char == "'") {
      quote = char;
      out.write(char);
      index++;
      continue;
    }
    if (char == '/' && index + 1 < source.length && source[index + 1] == '/') {
      while (index < source.length && source[index] != '\n') {
        index++;
      }
      continue;
    }
    if (char == '/' && index + 1 < source.length && source[index + 1] == '*') {
      final end = source.indexOf('*/', index + 2);
      index = end < 0 ? source.length : end + 2;
      out.write(' ');
      continue;
    }
    if (char == ';') {
      statements.add(out.toString());
      out.clear();
      index++;
      continue;
    }
    out.write(char);
    index++;
  }
  final rest = out.toString();
  if (rest.trim().isNotEmpty) statements.add(rest);
  return statements;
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
