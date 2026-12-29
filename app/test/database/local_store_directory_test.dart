/// Where the two local stores live (issues #1439, #1472 and #1465): Application
/// Support on a Mac, on Windows and on Linux (the XDG data folder), the app
/// documents directory everywhere else, so the Android path does not move.
///
/// The real stores are opened over a mocked path provider that hands out two
/// different directories, so a store that lands in the wrong one is seen.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/domain_store_io.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/database/store_refusal_error.dart';
import 'package:jeeves/database/store_schema.dart';
import 'package:jeeves/sync/sync_store_io.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../test_helpers.dart';

const MethodChannel _pathProviderChannel =
    MethodChannel('plugins.flutter.io/path_provider');

/// A store file carrying [version], and nothing else.
void _writeStoreFile(String path, int version) {
  final database = sqlite3.open(path);
  try {
    database.userVersion = version;
  } finally {
    database.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory documents;
  late Directory applicationSupport;

  setUp(() {
    configureSqliteForTests();
    documents = Directory.systemTemp.createTempSync('jeeves_documents_');
    applicationSupport =
        Directory.systemTemp.createTempSync('jeeves_app_support_');
    messenger.setMockMethodCallHandler(_pathProviderChannel, (call) async {
      return switch (call.method) {
        'getApplicationDocumentsDirectory' => documents.path,
        'getApplicationSupportDirectory' => applicationSupport.path,
        _ => null,
      };
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(_pathProviderChannel, null);
    for (final directory in [documents, applicationSupport]) {
      try {
        directory.deleteSync(recursive: true);
      } on FileSystemException {
        // best-effort
      }
    }
  });

  /// Opens both stores as the app does, and closes them again.
  Future<void> openBothStores() async {
    final domain = await DomainStoreImpl().openDatabase();
    await domain.database.close();
    final sync = await SyncStoreImpl().openDatabase();
    // The op-log store opens on its first statement.
    await sync.customSelect('SELECT 1').get();
    await sync.close();
  }

  bool holdsStore(Directory directory, String fileName) =>
      File(p.join(directory.path, fileName)).existsSync();

  for (final (platform, expectsApplicationSupport) in const [
    (TargetPlatform.macOS, true),
    (TargetPlatform.windows, true),
    (TargetPlatform.linux, true),
    (TargetPlatform.android, false),
  ]) {
    final where = expectsApplicationSupport
        ? 'Application Support'
        : 'the documents directory';

    test('${platform.name} keeps both stores in $where', () async {
      debugDefaultTargetPlatformOverride = platform;
      final expected =
          expectsApplicationSupport ? applicationSupport : documents;
      final other = expectsApplicationSupport ? documents : applicationSupport;

      await openBothStores();

      for (final fileName in [domainStoreFileName, syncStoreFileName]) {
        expect(holdsStore(expected, fileName), isTrue, reason: fileName);
        expect(holdsStore(other, fileName), isFalse, reason: fileName);
      }
    });

    test('the startup gate on ${platform.name} reads the stores in $where',
        () async {
      debugDefaultTargetPlatformOverride = platform;
      final expected =
          expectsApplicationSupport ? applicationSupport : documents;
      _writeStoreFile(
        p.join(expected.path, domainStoreFileName),
        GtdDatabase.supportedSchemaVersion + 1,
      );

      final versions = await readLocalStoreVersions();

      expect(versions.refusal, isA<StoreVersionTooNewError>());
    });
  }
}
