/// Journey: import a Nirvana export from a file the user picks, and export the
/// data to a file the user names (#1442).
///
/// The real screens and app router over an in-memory database. Only the system
/// file dialog is substituted: it records what the app asked it for and
/// answers with a fixture, or with null as a cancelled dialog does.
@TestOn('!browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/import/jeeves_export.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/nudge_clock_provider.dart';
import 'package:jeeves/providers/onboarding_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/router.dart';
import 'package:jeeves/services/export_service.dart';
import 'package:jeeves/services/notification_service.dart';

import '../test_helpers.dart';

/// A picked fixture file. The app asks a picked file for its name and its
/// bytes, so anything else asked of it fails the test.
final class _FixtureFile extends PlatformFile {
  _FixtureFile(this.name)
    : _bytes = File('test/fixtures/$name').readAsBytesSync();

  @override
  final String name;

  final Uint8List _bytes;

  @override
  Future<Uint8List> readAsBytes() async => _bytes;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeFileDialogs extends FilePickerPlatform {
  /// What each coming open dialog answers, in order.
  final List<PlatformFile?> openAnswers = [];

  /// What the save dialog answers: where the user chose, or null to cancel.
  Uri? saveAnswer;

  final List<List<String>?> openRequests = [];
  final List<({String fileName, Uint8List bytes})> saveRequests = [];

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    openRequests.add(allowedExtensions);
    return openAnswers.removeAt(0);
  }

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileSaving,
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    saveRequests.add((fileName: fileName, bytes: bytes));
    return saveAnswer;
  }
}

/// The real export, held until [gate] completes: a large export still building.
class _HeldExportService extends ExportService {
  _HeldExportService(super.ref, this.gate);

  final Future<void> Function() gate;

  @override
  Future<String> buildJson() async {
    await gate();
    return super.buildJson();
  }
}

Future<void> _settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;
  late FilePickerPlatform systemDialogs;
  late _FakeFileDialogs dialogs;
  Completer<void>? exportGate;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    onboardingSeenNotifier.value = false;
    systemDialogs = FilePickerPlatform.instance;
    dialogs = _FakeFileDialogs();
    exportGate = null;
    FilePickerPlatform.instance = dialogs;
    db = GtdDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        exportServiceProvider.overrideWith(
          (ref) => _HeldExportService(ref, () async => exportGate?.future),
        ),
        nudgeBoundaryTickProvider.overrideWithValue(0),
        notificationServiceProvider.overrideWithValue(
          StubNotificationService(),
        ),
      ],
    );
    await container.read(syncedPreferencesProvider.future);
  });

  tearDown(() async {
    FilePickerPlatform.instance = systemDialogs;
    onboardingSeenNotifier.value = false;
    await db.close();
  });

  Future<void> openApp(WidgetTester tester, String location) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    appRouter.go(location);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: appRouter),
      ),
    );
    await _settle(tester);
  }

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => pumpEventQueue());
    container.dispose();
    await tester.pump(const Duration(milliseconds: 10));
  }

  Future<void> tapWhenScrolledTo(WidgetTester tester, Finder target) async {
    await tester.scrollUntilVisible(
      target,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(target);
    await _settle(tester);
    await tester.tap(target);
    await _settle(tester);
  }

  Future<void> openImportFromSettings(WidgetTester tester) async {
    await openApp(tester, '/settings');
    await tapWhenScrolledTo(tester, find.text('Import from Nirvana'));
  }

  Future<void> chooseFile(WidgetTester tester) =>
      tapWhenScrolledTo(tester, find.text('Choose file'));

  bool importEnabled(WidgetTester tester) =>
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Import'))
          .onPressed !=
      null;

  /// One Capture, one Outcome with Intent Next, and one Folder on it.
  Future<void> expectImported(
    WidgetTester tester, {
    required String capture,
    required String folder,
    required String outcome,
  }) async {
    final stored = await tester.runAsync(
      () async => (
        captures: await db.select(db.captures).get(),
        outcomes: await db.select(db.todos).get(),
        tags: await db.select(db.tags).get(),
        links: await db.select(db.todoTags).get(),
      ),
    );
    final rows = stored!;
    expect(rows.captures.map((c) => c.title), [capture]);
    expect(rows.outcomes.map((o) => o.title), [outcome]);
    expect(rows.outcomes.single.intent, 'next');
    final folders = rows.tags.where((t) => t.type == 'project').toList();
    expect(folders.map((f) => f.name), [folder]);
    expect(
      rows.links.where((l) => l.tagId == folders.single.id).map((l) => l.todoId),
      [rows.outcomes.single.id],
    );
  }

  testWidgets('imports a Nirvana JSON export from the first-launch card', (
    tester,
  ) async {
    dialogs.openAnswers.add(_FixtureFile('nirvana_small.json'));
    await openApp(tester, '/inbox');
    try {
      await tester.tap(find.byKey(const Key('onboarding_import')));
      await _settle(tester);
      await chooseFile(tester);

      expect(dialogs.openRequests, [
        ['csv', 'json'],
      ]);
      expect(find.text('nirvana_small.json'), findsOneWidget);
      await tapWhenScrolledTo(tester, find.text('Import'));

      await expectImported(
        tester,
        capture: 'Call the plumber',
        folder: 'Kitchen repair',
        outcome: 'Buy a tap washer',
      );
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('imports a Nirvana CSV export from Settings', (tester) async {
    dialogs.openAnswers.add(_FixtureFile('nirvana_small.csv'));
    await openImportFromSettings(tester);
    try {
      await chooseFile(tester);
      expect(find.text('nirvana_small.csv'), findsOneWidget);
      await tapWhenScrolledTo(tester, find.text('Import'));

      await expectImported(
        tester,
        capture: 'Ask about the passport',
        folder: 'Summer trip',
        outcome: 'Book the ferry',
      );
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('cancelling the open dialog leaves the import screen as it was', (
    tester,
  ) async {
    dialogs.openAnswers.add(null);
    await openImportFromSettings(tester);
    try {
      await chooseFile(tester);

      expect(dialogs.openRequests, hasLength(1));
      expect(find.byIcon(Icons.insert_drive_file_outlined), findsNothing);
      expect(find.byIcon(Icons.error_outline), findsNothing);
      expect(importEnabled(tester), isFalse);
      final stored = await tester.runAsync(
        () async => [
          ...await db.select(db.captures).get(),
          ...await db.select(db.todos).get(),
          ...await db.select(db.tags).get(),
        ],
      );
      expect(stored, isEmpty);
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('cancelling a second time keeps the file already chosen', (
    tester,
  ) async {
    dialogs.openAnswers.addAll([_FixtureFile('nirvana_small.json'), null]);
    await openImportFromSettings(tester);
    try {
      await chooseFile(tester);
      await chooseFile(tester);

      expect(dialogs.openRequests, hasLength(2));
      expect(find.text('nirvana_small.json'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline), findsNothing);
      expect(importEnabled(tester), isTrue);
    } finally {
      await closeApp(tester);
    }
  });

  Future<void> exportData(WidgetTester tester) async {
    final name = find.byKey(const Key('about_jeeves_name'));
    await tester.scrollUntilVisible(
      name,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(name);
    await _settle(tester);
    for (var i = 0; i < 7; i++) {
      await tester.tap(name);
    }
    await _settle(tester);
    await tapWhenScrolledTo(
      tester,
      find.byKey(const Key('developer_options_export_tile')),
    );
  }

  testWidgets('Export data hands a Jeeves export to the save dialog', (
    tester,
  ) async {
    dialogs.saveAnswer = Uri.file('/chosen/by/the/user.json');
    await openApp(tester, '/settings');
    try {
      await exportData(tester);

      final request = dialogs.saveRequests.single;
      expect(request.fileName, matches(r'^jeeves-export-\d{8}\.json$'));
      expect(isJeevesExport(utf8.decode(request.bytes)), isTrue);
      expect(find.text('Data exported'), findsOneWidget);
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('leaving Settings while the export builds still offers to save it', (
    tester,
  ) async {
    exportGate = Completer<void>();
    await openApp(tester, '/settings');
    try {
      await exportData(tester);
      expect(dialogs.saveRequests, isEmpty);

      appRouter.go('/inbox');
      await _settle(tester);
      exportGate!.complete();
      await _settle(tester);

      expect(
        dialogs.saveRequests.single.fileName,
        matches(r'^jeeves-export-\d{8}\.json$'),
      );
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('cancelling the save dialog says nothing', (tester) async {
    await openApp(tester, '/settings');
    try {
      await exportData(tester);

      expect(dialogs.saveRequests, hasLength(1));
      expect(find.text('Data exported'), findsNothing);
      expect(find.textContaining('Export failed'), findsNothing);
    } finally {
      await closeApp(tester);
    }
  });
}
