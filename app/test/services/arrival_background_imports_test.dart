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

  test('a nested block comment does not hide the import', () {
    expect(
      _directiveUris("import /* outer /* inner */ ; */ "
          "'package:drift/drift.dart';"),
      [
        ['package:drift/drift.dart']
      ],
    );
  });

  test('adjacent string literals are one URI', () {
    expect(
      _directiveUris("import 'package:dr' 'ift/drift.dart';"),
      [
        ['package:drift/drift.dart']
      ],
    );
  });

  test('a comment and a raw string inside an interpolation do not hide the '
      'directives', () {
    expect(
      _directiveUris("@Foo('\${a /* ' */ b}')\n"
          "import 'package:drift/drift.dart';"),
      [
        ['package:drift/drift.dart']
      ],
    );
    expect(
      _directiveUris("@Foo('\${r'raw\\'}')\n"
          "import 'package:drift/drift.dart';"),
      [
        ['package:drift/drift.dart']
      ],
    );
    expect(
      _directiveUris("@Deprecated('\${ /* } ' */ \"x\" }')\n"
          "import 'package:drift/drift.dart';"),
      [
        ['package:drift/drift.dart']
      ],
    );
    expect(
      _directiveUris("@Deprecated('\${r'\\'}')\n"
          "import 'package:drift/drift.dart';"),
      [
        ['package:drift/drift.dart']
      ],
    );
  });

  test('an escaped quote before the directives does not hide them', () {
    expect(
      _directiveUris("@Foo('it\\'s')\nimport 'package:drift/drift.dart';"),
      [
        ['package:drift/drift.dart']
      ],
    );
    expect(
      _directiveUris("@Foo(r'raw')\nimport 'package:drift/drift.dart';"),
      [
        ['package:drift/drift.dart']
      ],
    );
    expect(
      _directiveUris("@Foo('''triple''')\nimport 'package:drift/drift.dart';"),
      [
        ['package:drift/drift.dart']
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
/// The source is read as a sequence of tokens, so the reader knows the Dart
/// forms: comments (nested block comments included), string literals with
/// escapes, raw strings and triple-quoted strings. A comment can therefore
/// never hide a URI, and a string can never hide the directives that follow
/// it. Two string literals that stand next to each other are one URI, as in
/// Dart, so `import 'package:dr' 'ift/drift.dart';` names
/// `package:drift/drift.dart`.
List<List<String>> _directiveUris(String source) {
  final tokens = _tokenize(source);
  final directives = <List<String>>[];
  for (var index = 0; index < tokens.length; index++) {
    final token = tokens[index];
    if (token.kind != _wordKind) continue;
    if (token.text != 'import' && token.text != 'export') continue;
    final uris = <String>[];
    var pending = '';
    for (var next = index + 1; next < tokens.length; next++) {
      final part = tokens[next];
      if (part.kind == _punctKind && part.text == ';') break;
      if (part.kind != _stringKind) {
        // A conditional import puts `if (...)` between its URIs, so two URIs
        // are one URI only when no other token stands between them.
        if (pending.isNotEmpty) {
          uris.add(pending);
          pending = '';
        }
        continue;
      }
      pending += part.text;
    }
    if (pending.isNotEmpty) uris.add(pending);
    if (uris.isNotEmpty) directives.add(uris);
  }
  return directives;
}

/// A word, a string literal or a piece of punctuation.
const String _wordKind = 'word';
const String _stringKind = 'string';
const String _punctKind = 'punct';

/// A token of a Dart source file.
class _Token {
  _Token(this.kind, this.text);

  /// What the token is: a word, a string literal or punctuation.
  final String kind;

  /// The word, the text of the string literal without its quotes, or the
  /// punctuation.
  final String text;
}

/// The tokens of [source], with its comments left out.
///
/// The reader knows the Dart forms that a plain text scan gets wrong: a block
/// comment may hold another block comment, a string may hold an escaped
/// quote, a raw string (`r'...'`) has no escapes, a triple-quoted string runs
/// over lines, and a string may hold an interpolation with a string of its
/// own inside it.
List<_Token> _tokenize(String source) {
  final tokens = <_Token>[];
  var index = 0;
  while (index < source.length) {
    final char = source[index];
    if (_isWhitespace(char)) {
      index++;
      continue;
    }
    if (char == '/' && source.startsWith('//', index)) {
      while (index < source.length && source[index] != '\n') {
        index++;
      }
      continue;
    }
    if (char == '/' && source.startsWith('/*', index)) {
      index = _skipBlockComment(source, index);
      continue;
    }
    if (char == '"' || char == "'") {
      final literal = _readString(source, index, raw: false);
      tokens.add(_Token(_stringKind, literal.text));
      index = literal.end;
      continue;
    }
    if (_isWordStart(char)) {
      final start = index;
      while (index < source.length && _isWordPart(source[index])) {
        index++;
      }
      final word = source.substring(start, index);
      if ((word == 'r' || word == 'R') &&
          index < source.length &&
          (source[index] == '"' || source[index] == "'")) {
        final literal = _readString(source, index, raw: true);
        tokens.add(_Token(_stringKind, literal.text));
        index = literal.end;
        continue;
      }
      tokens.add(_Token(_wordKind, word));
      continue;
    }
    tokens.add(_Token(_punctKind, char));
    index++;
  }
  return tokens;
}

/// The index after the block comment that starts at [index].
///
/// A block comment may hold another block comment, so the comment ends at the
/// `*/` that closes the outermost one.
int _skipBlockComment(String source, int index) {
  var depth = 1;
  index += 2;
  while (index < source.length && depth > 0) {
    if (source.startsWith('/*', index)) {
      depth++;
      index += 2;
      continue;
    }
    if (source.startsWith('*/', index)) {
      depth--;
      index += 2;
      continue;
    }
    index++;
  }
  return index;
}

/// A string literal of [source] that starts at [index], and where it ends.
///
/// A raw string has no escapes: a backslash stands for itself. Any other
/// string ends at the first quote that is not escaped, and a triple-quoted
/// string ends at its closing three quotes.
({String text, int end}) _readString(String source, int index,
    {required bool raw}) {
  final quote = source[index];
  final triple = source.startsWith(quote * 3, index);
  final contentStart = index + (triple ? 3 : 1);
  var end = contentStart;
  while (end < source.length) {
    if (!raw && source[end] == r'\' && end + 1 < source.length) {
      end += 2;
      continue;
    }
    if (!raw && source[end] == r'$' && end + 1 < source.length) {
      if (source[end + 1] == '{') {
        end = _skipInterpolation(source, end + 2);
        continue;
      }
      if (_isWordStart(source[end + 1])) {
        end++;
        while (end < source.length && _isWordPart(source[end])) {
          end++;
        }
        continue;
      }
    }
    if (triple) {
      if (source.startsWith(quote * 3, end)) {
        return (text: source.substring(contentStart, end), end: end + 3);
      }
    } else if (source[end] == quote) {
      return (text: source.substring(contentStart, end), end: end + 1);
    }
    end++;
  }
  return (text: source.substring(contentStart, end), end: end);
}

/// The index after the interpolation that starts at [index].
///
/// An interpolation may hold a string of its own, so the braces are counted
/// and the quotes inside are read as strings. A comment inside the
/// interpolation is skipped, so a brace in a comment does not count; a raw
/// string inside it is read as a raw string, so a backslash in it stands for
/// itself.
int _skipInterpolation(String source, int index) {
  var depth = 1;
  while (index < source.length && depth > 0) {
    final char = source[index];
    if (char == '/' && source.startsWith('//', index)) {
      while (index < source.length && source[index] != '\n') {
        index++;
      }
      continue;
    }
    if (char == '/' && source.startsWith('/*', index)) {
      index = _skipBlockComment(source, index);
      continue;
    }
    if (char == '{') {
      depth++;
      index++;
      continue;
    }
    if (char == '}') {
      depth--;
      index++;
      continue;
    }
    if ((char == 'r' || char == 'R') &&
        index + 1 < source.length &&
        (source[index + 1] == '"' || source[index + 1] == "'")) {
      index = _readString(source, index + 1, raw: true).end;
      continue;
    }
    if (char == '"' || char == "'") {
      index = _readString(source, index, raw: false).end;
      continue;
    }
    index++;
  }
  return index;
}

/// Whether [char] is whitespace.
bool _isWhitespace(String char) =>
    char == ' ' || char == '\t' || char == '\n' || char == '\r';

/// Whether [char] starts a word.
bool _isWordStart(String char) =>
    char == '_' || char == r'$' || _isLetterOrDigit(char);

/// Whether [char] may stand inside a word.
bool _isWordPart(String char) =>
    _isWordStart(char) || char == '.';

/// Whether [char] is a letter or a digit.
bool _isLetterOrDigit(String char) {
  final code = char.codeUnitAt(0);
  return (code >= 0x30 && code <= 0x39) ||
      (code >= 0x41 && code <= 0x5a) ||
      (code >= 0x61 && code <= 0x7a);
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
