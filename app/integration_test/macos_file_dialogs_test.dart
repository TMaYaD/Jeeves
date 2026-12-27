/// Import and export through the real macOS open and save dialogs
/// (issue #1442).
///
/// This test cannot reach a system dialog, and the script that can,
/// `infra/ci/macos-file-dialogs-check.sh`, cannot reach the app's buttons. So
/// the script runs this test and answers each dialog as it appears. Both follow
/// the same six dialogs, in the same order, and this side prints a line when it
/// has opened one and when the dialog has answered, which is what the script
/// waits for. Run on its own, it stops at the first dialog.
library;

import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/screens/settings/settings_screen.dart';

import 'mac_app.dart';

/// The real file dialogs, counting the ones that have been answered: a
/// cancelled dialog leaves nothing on screen to wait for.
class _CountedFileDialogs extends FilePickerPlatform {
  _CountedFileDialogs(this._real);

  final FilePickerPlatform _real;

  int answeredCount = 0;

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
    try {
      return await _real.pickFile(
        dialogTitle: dialogTitle,
        initialDirectory: initialDirectory,
        type: type,
        allowedExtensions: allowedExtensions,
        onFileLoading: onFileLoading,
        compressionQuality: compressionQuality,
        androidOptions: androidOptions,
        darwinOptions: darwinOptions,
        windowsOptions: windowsOptions,
        linuxOptions: linuxOptions,
        webOptions: webOptions,
      );
    } finally {
      answeredCount++;
    }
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
    try {
      return await _real.saveFile(
        fileName: fileName,
        bytes: bytes,
        mimeType: mimeType,
        dialogTitle: dialogTitle,
        initialDirectory: initialDirectory,
        // Deprecated, and still passed on so the wrapper changes nothing.
        // ignore: deprecated_member_use
        allowedExtensions: allowedExtensions,
        onFileSaving: onFileSaving,
        darwinOptions: darwinOptions,
        windowsOptions: windowsOptions,
        linuxOptions: linuxOptions,
        webOptions: webOptions,
      );
    } finally {
      answeredCount++;
    }
  }
}

/// A line the script waits for.
void _tellScript(String message) {
  // ignore: avoid_print
  print('JEEVES-DIALOG $message');
}

/// Taps [button], which opens dialog number [dialog], and waits for the script
/// to answer it.
Future<void> _throughDialog(
  WidgetTester tester,
  _CountedFileDialogs dialogs,
  int dialog,
  Finder button,
) async {
  await tapWhenReady(tester, button);
  _tellScript('$dialog opened');
  final deadline = DateTime.now().add(const Duration(minutes: 2));
  while (dialogs.answeredCount < dialog) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Dialog $dialog was never answered.');
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
  _tellScript('$dialog returned');
  // What the app does with the answer still has to be drawn.
  await letRun(tester);
  expect(tester.takeException(), isNull);
}

Finder _anywhere(String text) => find.text(text, skipOffstage: false);

/// Brings the Settings row [row] into view, wherever the list was left.
Future<void> _scrollSettingsTo(WidgetTester tester, Finder row) async {
  final list = find
      .descendant(
        of: find.byType(SettingsScreen),
        matching: find.byType(Scrollable),
      )
      .first;
  await waitFor(tester, list);
  tester.state<ScrollableState>(list).position.jumpTo(0);
  await letRun(tester);
  await tester.scrollUntilVisible(row, 200, scrollable: list);
}

/// From Settings, so each import starts on a fresh screen.
Future<void> _openImport(WidgetTester tester) async {
  final row = find.text('Import from Nirvana');
  await _scrollSettingsTo(tester, row);
  await tapWhenReady(tester, row);
  await waitFor(tester, titleBar('Import from Nirvana'));
}

Future<void> _exportData(
  WidgetTester tester,
  _CountedFileDialogs dialogs,
  int dialog,
) async {
  final tile = find.byKey(const Key('developer_options_export_tile'));
  if (tile.evaluate().isEmpty) {
    final name = find.byKey(const Key('about_jeeves_name'));
    if (name.evaluate().isEmpty) await _scrollSettingsTo(tester, name);
    await tester.ensureVisible(name);
    await letRun(tester);
    // The seventh tap unlocks the developer options; later ones do nothing.
    for (var i = 0; i < 7; i++) {
      await tester.tap(name);
      await tester.pump();
    }
    await letRun(tester);
    await _scrollSettingsTo(tester, tile);
  }
  await _throughDialog(tester, dialogs, dialog, tile);
}

/// Answers dialog number [dialog] with a file, expects [fileName] to be chosen,
/// and imports it.
Future<void> _importThrough(
  WidgetTester tester,
  _CountedFileDialogs dialogs,
  int dialog,
  Pattern fileName,
) async {
  await _openImport(tester);
  await _throughDialog(tester, dialogs, dialog, find.text('Choose file'));
  await waitFor(
    tester,
    find.textContaining(fileName, skipOffstage: false),
  );
  expect(_anywhere('Import complete'), findsNothing);
  await tapWhenReady(tester, find.text('Import', skipOffstage: false));
  await waitFor(tester, _anywhere('Import complete'));
  await goBack(tester);
}

/// Leaves Settings, finds each imported title exactly once, and comes back.
Future<void> _expectImportedOnce(WidgetTester tester) async {
  await goBack(tester);
  await openFromDrawer(tester, 'Inbox');
  for (final title in ['Call the plumber', 'Ask about the passport']) {
    await waitFor(tester, find.text(title));
    expect(find.text(title), findsOneWidget);
  }
  await openFromDrawer(tester, 'Next');
  for (final title in ['Buy a tap washer', 'Book the ferry']) {
    await waitFor(tester, find.text(title));
    expect(find.text(title), findsOneWidget);
  }
  await openFromDrawer(tester, 'Settings');
}

void main() {
  testMacApp(
    'imports and exports through the macOS file dialogs',
    (tester) async {
      final dialogs = _CountedFileDialogs(FilePickerPlatform.instance);
      FilePickerPlatform.instance = dialogs;
      addTearDown(() => FilePickerPlatform.instance = dialogs._real);

      await waitFor(tester, titleBar('Inbox'));
      await openFromDrawer(tester, 'Settings');

      // 1: the open dialog, cancelled.
      await _openImport(tester);
      await _throughDialog(tester, dialogs, 1, find.text('Choose file'));
      expect(
        find.byIcon(Icons.insert_drive_file_outlined, skipOffstage: false),
        findsNothing,
      );
      expect(
        find.byIcon(Icons.error_outline, skipOffstage: false),
        findsNothing,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Import', skipOffstage: false),
            )
            .onPressed,
        isNull,
      );
      await goBack(tester);

      // 2 and 3: a Nirvana export of each kind.
      await _importThrough(tester, dialogs, 2, 'nirvana_small.json');
      await _importThrough(tester, dialogs, 3, 'nirvana_small.csv');
      await _expectImportedOnce(tester);

      // 4: the save dialog, cancelled.
      await _exportData(tester, dialogs, 4);
      expect(find.text('Data exported'), findsNothing);
      expect(find.textContaining('Export failed'), findsNothing);

      // 5: the export, saved.
      await _exportData(tester, dialogs, 5);
      await waitFor(tester, find.text('Data exported'));

      // 6: the saved export, imported again without duplicates.
      await _importThrough(tester, dialogs, 6, 'jeeves-export-');
      await _expectImportedOnce(tester);
    },
    // Six dialogs, each waiting for the script.
    timeout: const Duration(minutes: 10),
  );
}
