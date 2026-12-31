/// The vault plugin, and the device it runs on.
///
/// **One plugin at a time** (#914): the vault runs where the op log does not,
/// and the op log's arrival stops it. It reads the folder again while the app
/// is open, and it hands the host's changes back to the folder — including the
/// ones a failed write left behind.
///
/// Real stores, a real host, a real plugin. The only stand-in is the folder:
/// the system folder is reached through the platform, and a test needs a folder
/// it can make slow, or make fail.
@TestOn('!browser')
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/auth/session_gate.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/sync_stack_provider.dart';
import 'package:jeeves/providers/sync_status_provider.dart';
import 'package:jeeves/providers/vault_sync_provider.dart';
import 'package:jeeves/sync/mac_folder_access.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:jeeves/sync/vault/vault_folder.dart';
import 'package:jeeves/sync/vault/vault_folder_factory.dart';
import 'package:path/path.dart' as p;

import '../test_helpers.dart';

const String _userId = 'vault-user';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(configureSqliteForTests);

  late ProviderContainer container;
  /// Whether the body has already disposed the container. A widget test has
  /// to dispose it in the body, because the teardown runs too late for the
  /// vault's timer (`docs/TESTING.md`).
  var containerDisposed = false;
  late GtdDatabase db;
  late SyncDatabase syncDb;
  late _FakeSetting setting;
  late _FakeFolder folder;

  /// What the person picks next.
  String? picked;

  setUp(() {
    // A signed-out device: the steady state the vault is offered in.
    sessionGateNotifier.value = SessionGate.signedOut;
    setting = _FakeSetting('folder-a');
    folder = _FakeFolder();
    picked = null;
    syncDb = SyncDatabase(NativeDatabase.memory());
    containerDisposed = false;
    container = ProviderContainer(overrides: [
      // The app's own store, with the app's own capture binding: a write
      // through the DAO is a change the host merges, exactly as in production.
      databaseProvider.overrideWith((ref) => db),
      syncDatabaseProvider.overrideWith((ref) async => syncDb),
      vaultFolderSettingProvider.overrideWithValue(setting),
      vaultFolderPickerProvider
          .overrideWithValue(() async => picked ?? await pickVaultFolder()),
      // A folder picked on the Mac, or named by its path, is a real one.
      vaultFolderFactoryProvider.overrideWithValue((reference) =>
          reference.startsWith(macFolderScheme) || p.isAbsolute(reference)
              ? openVaultFolder(reference)
              : folder),
    ]);
    db = GtdDatabase(
      NativeDatabase.memory(),
      opCapture: container.read(hostedDomainOpCaptureProvider),
    );
  });

  tearDown(() async {
    sessionGateNotifier.value = SessionGate.checking;
    if (!containerDisposed) container.dispose();
    await db.close();
    await syncDb.close();
  });

  /// Let the real work happen: the providers that rebuild, and the event queue
  /// the real work runs on.
  Future<void> settle() async {
    await container.pump();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await pumpEventQueue(times: 5);
  }

  /// Turn the vault off before the widget test's body ends.
  ///
  /// The vault reads the folder on a timer, and a widget test fails while
  /// one is pending, so the vault is disposed here rather than in the
  /// teardown, which runs too late (`docs/TESTING.md`).
  Future<void> turnTheVaultOff(WidgetTester tester) async {
    await tester.runAsync(() async {
      container.dispose();
      containerDisposed = true;
    });
    await tester.pump();
  }

  group('the folder picker', () {
    test('there is one on Android, macOS, Linux and Windows, and not on iOS',
        () {
      try {
        for (final (platform, available) in [
          (TargetPlatform.android, true),
          (TargetPlatform.macOS, true),
          (TargetPlatform.linux, true),
          (TargetPlatform.windows, true),
          (TargetPlatform.iOS, false),
        ]) {
          debugDefaultTargetPlatformOverride = platform;
          expect(vaultFolderPickerAvailable(), available, reason: '$platform');
        }
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    test('a folder picked on the Mac gets the pages', () async {
      final root = await Directory.systemTemp.createTemp('vault_on_the_mac');
      addTearDown(() => root.delete(recursive: true));
      final systemPicker = FilePickerPlatform.instance;
      FilePickerPlatform.instance = _FakeFolderDialog(root);
      addTearDown(() => FilePickerPlatform.instance = systemPicker);
      const channel = MethodChannel('jeeves/mac_folder');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'createBookmark'
              ? {'path': root.path, 'bookmark': Uint8List.fromList([1])}
              : null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      setting.reference = null;
      await db.todoDao.insertOutcome(
        id: 'outcome-1',
        title: 'Ship the vault',
        userId: _userId,
      );
      await settle();

      try {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        expect(await container.read(vaultControllerProvider).turnOn(),
            VaultTurnOutcome.changed);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
      expect(setting.reference, startsWith(macFolderScheme));
      expect(await container.read(vaultPluginProvider.future), isNotNull);

      final pages = Directory('${root.path}/Outcomes')
          .listSync()
          .whereType<File>()
          .map((file) => file.readAsStringSync());
      expect(pages, [contains('Ship the vault')]);
    });

    // Not for Windows: on a Linux or Mac host the picked address would be
    // turned into a path by Windows rules. The Windows app proves it.
    test('a folder picked on Linux gets the pages', () async {
      final root = await Directory.systemTemp.createTemp('vault_on_linux');
      addTearDown(() => root.delete(recursive: true));
      final systemPicker = FilePickerPlatform.instance;
      FilePickerPlatform.instance = _FakeFolderDialog(root);
      addTearDown(() => FilePickerPlatform.instance = systemPicker);

      setting.reference = null;
      await db.todoDao.insertOutcome(
        id: 'outcome-1',
        title: 'Ship the vault',
        userId: _userId,
      );
      await settle();

      try {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        expect(await container.read(vaultControllerProvider).turnOn(),
            VaultTurnOutcome.changed);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
      expect(setting.reference, root.uri.toFilePath());
      expect(await container.read(vaultPluginProvider.future), isNotNull);

      final pages = Directory('${root.path}/Outcomes')
          .listSync()
          .whereType<File>()
          .map((file) => file.readAsStringSync());
      expect(pages, [contains('Ship the vault')]);
    });
  });

  group('a folder that cannot be opened', () {
    late Directory parent;
    late Directory notes;

    setUp(() async {
      parent = await Directory.systemTemp.createTemp('vault_moved');
      notes = await Directory('${parent.path}/notes').create();
      setting.reference = notes.path;
    });
    tearDown(() => parent.delete(recursive: true));

    List<File> outcomePages(String root) =>
        Directory('$root/Outcomes').listSync().whereType<File>().toList();

    /// The vault started on [notes] with one Outcome in it, and listened to
    /// the way the app listens.
    Future<void> startTheVault() async {
      await db.todoDao.insertOutcome(
        id: 'outcome-1',
        title: 'Ship the vault',
        userId: _userId,
      );
      await settle();
      container.listen(vaultPluginProvider, (_, _) {});
      container.listen(vaultNeedsAttentionProvider, (_, _) {});
      container.listen(syncStatusProvider, (_, _) {});
      await container.read(vaultPluginProvider.future);
      await settle();
    }

    Future<void> rescan() async {
      await (await container.read(vaultPluginProvider.future))!.rescan();
      await settle();
    }

    bool? needsAttention() =>
        container.read(vaultNeedsAttentionProvider).value;

    test('needs attention until it is picked at its new place', () async {
      await startTheVault();
      expect(needsAttention(), isFalse);
      expect(outcomePages(notes.path), hasLength(1));

      final moved = await notes.rename('${parent.path}/moved');
      await rescan();

      expect(needsAttention(), isTrue);
      expect(container.read(syncStatusProvider).value?.status,
          SyncStatus.error);
      expect(await Directory('${parent.path}/notes').exists(), isFalse,
          reason: 'nothing is written where the folder was');

      final page = outcomePages(moved.path).single;
      await page.writeAsString((await page.readAsString())
          .replaceFirst('title: Ship the vault', 'title: Moved and edited'));
      picked = moved.path;
      await container.read(vaultControllerProvider).turnOn();
      await settle();
      await container.read(vaultPluginProvider.future);
      await settle();

      expect(needsAttention(), isFalse);
      expect(container.read(syncStatusProvider).value?.status,
          SyncStatus.localOnly);
      expect((await db.todoDao.getTodo('outcome-1'))?.title,
          'Moved and edited');
      expect(outcomePages(moved.path), hasLength(1));
    });

    test('needs none once the folder is back, without picking', () async {
      await startTheVault();

      final away = await notes.rename('${parent.path}/away');
      await rescan();
      expect(needsAttention(), isTrue);

      await away.rename('${parent.path}/notes');
      await rescan();
      expect(needsAttention(), isFalse);
    });
  });

  group('the vault runs where the op log does not', () {
    test('a device that has not enrolled runs the vault', () async {
      sessionGateNotifier.value = SessionGate.signedInNotEnrolled;

      final plugin = await container.read(vaultPluginProvider.future);

      expect(plugin, isNotNull);
      final host = await container.read(syncHostProvider.future);
      expect(await host.cursorOf('vault'), isNotNull,
          reason: 'the vault is attached to the host');
    });

    test('an enrolled device does not run the vault', () async {
      sessionGateNotifier.value = SessionGate.ready;

      expect(await container.read(vaultPluginProvider.future), isNull);
      final host = await container.read(syncHostProvider.future);
      expect(await host.cursorOf('vault'), isNull,
          reason: 'the op log runs; the vault does not');
    });

    test('the op log arriving stops the vault', () async {
      sessionGateNotifier.value = SessionGate.signedInNotEnrolled;
      await container.read(vaultPluginProvider.future);
      final host = await container.read(syncHostProvider.future);
      expect(await host.cursorOf('vault'), isNotNull);

      // The account signs back in, and this device is enrolled.
      sessionGateNotifier.value = SessionGate.ready;
      await settle();

      expect(await host.cursorOf('vault'), isNull,
          reason: 'the vault let the host go when the op log took over');
    });
  });

  test('a folder change keeps the new vault its cursor', () async {
    // The old vault's first scan is still running when the folder changes.
    final blocked = Completer<void>();
    folder.readGate = blocked;

    unawaited(container.read(vaultPluginProvider.future));
    await settle();
    expect(folder.outcomeListCalls, 1,
        reason: 'the old vault is still reading the folder');

    // The person picks another folder.
    setting.reference = 'folder-b';
    container.invalidate(vaultFolderProvider);
    await settle();

    blocked.complete();
    await settle();
    await settle();

    final host = await container.read(syncHostProvider.future);
    expect(await host.cursorOf('vault'), isNotNull,
        reason: 'the old vault finished cleaning up before the new one attached');
  });

  test('a first scan that cannot write leaves the vault on the host', () async {
    // An Outcome in the store: the first pass has a page to write.
    await db.todoDao.insertOutcome(
      id: 'outcome-1',
      title: 'Old title',
      userId: _userId,
    );
    await settle();
    folder.failWrites = true;

    // The folder cannot be written to. The vault still attaches: a folder that
    // cannot be written now is not a folder that is gone, and the page is owed
    // a write rather than lost. The same is true of a folder that cannot be
    // listed at all.
    final plugin = await container.read(vaultPluginProvider.future);
    expect(plugin, isNotNull);
    final host = await container.read(syncHostProvider.future);
    expect(await host.cursorOf('vault'), isNotNull,
        reason: 'the vault is attached to the host');
    expect(folder.pages, isEmpty, reason: 'the page could not be written');

    // The folder is writable again. The next pass writes the page that was
    // owed, without a restart and without another change.
    folder.failWrites = false;
    await plugin!.rescan();

    expect(
      folder.pages.keys.where((path) => path.startsWith('Outcomes/')),
      isNotEmpty,
      reason: 'the owed page was written once the folder came back',
    );
  });

  testWidgets('the folder is read again once, however many times it is asked',
      (tester) async {
    // The vault's own work needs the real event loop, so the provider is
    // started rather than awaited, and the frames are pumped until it is on
    // the host (see `docs/TESTING.md`).
    var attached = false;
    Object? failure;
    unawaited(container.read(vaultPluginProvider.future).then((_) {
      attached = true;
    }, onError: (Object error) {
      failure = error;
    }));
    await _settleUntil(tester, () => attached || failure != null);
    if (failure != null) fail('the vault did not attach: $failure');
    expect(folder.outcomeListCalls, 1, reason: 'the first pass read it once');

    // The app comes forward, and the read is slow.
    final blocked = Completer<void>();
    folder.readGate = blocked;
    for (var i = 0; i < 5; i++) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    await _settleUntil(tester, () => folder.outcomeListCalls >= 2);
    expect(folder.outcomeListCalls, 2,
        reason: 'one read is running, and the rest wait for it');

    blocked.complete();
    await _settleUntil(tester, () => folder.outcomeListCalls >= 3);
    expect(folder.outcomeListCalls, 3,
        reason: 'the five asks were one running read and one waiting');

    await turnTheVaultOff(tester);
  });

  testWidgets('a page whose write failed is delivered once the folder is '
      'writable again', (tester) async {
    var attached = false;
    Object? failure;
    unawaited(container.read(vaultPluginProvider.future).then((_) {
      attached = true;
    }, onError: (Object error) {
      failure = error;
    }));
    await _settleUntil(tester, () => attached || failure != null);
    if (failure != null) fail('the vault did not attach: $failure');

    // The folder cannot be written to: the host's delivery fails, and the
    // change stays owed.
    folder.failWrites = true;
    unawaited(db.todoDao.insertOutcome(
      id: 'outcome-1',
      title: 'Old title',
      userId: _userId,
    ));
    await _settleUntil(tester, () => folder.failedWriteCount > 0);
    expect(folder.failedWriteCount, greaterThan(0),
        reason: 'the delivery reached the folder while it refused writes');
    expect(folder.pages, isEmpty, reason: 'the page could not be written');

    // The folder is writable again, and the app comes forward.
    folder.failWrites = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _settleUntil(tester, () => folder.pages.isNotEmpty);

    expect(
      folder.pages.keys.where((path) => path.startsWith('Outcomes/')),
      isNotEmpty,
      reason: 'the owed change was delivered after the folder came back',
    );

    await turnTheVaultOff(tester);
  });
}

/// The same, until [done] says the work is done.
///
/// The vault's own work finishes on the real event loop, and the test's own
/// zone owns the clock: awaiting it there would never come back. So the
/// frames are pumped until the condition holds, the way the vault journey
/// does it (`docs/TESTING.md`).
Future<void> _settleUntil(WidgetTester tester, bool Function() done) async {
  for (var round = 0; round < 40; round++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
    if (done()) return;
  }
  fail('the vault did not settle in time');
}


/// The system's folder dialog, answering with [chosen].
class _FakeFolderDialog extends FilePickerPlatform {
  _FakeFolderDialog(this.chosen);

  final Directory chosen;

  @override
  Future<Uri?> pickDirectory({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => chosen.uri;
}

/// The vault's folder setting, in a test's hands.
class _FakeSetting implements VaultFolderSetting {
  _FakeSetting(this.reference);

  String? reference;

  @override
  Future<String?> read() async => reference;

  @override
  Future<bool> save(String reference) async {
    this.reference = reference;
    return true;
  }

  @override
  Future<bool> clear() async {
    reference = null;
    return true;
  }
}

/// A folder a test can make slow, and make fail.
class _FakeFolder implements VaultFolder {
  /// The pages the folder holds.
  final Map<String, String> pages = <String, String>{};

  /// Whether a write fails.
  bool failWrites = false;

  /// How many writes were refused because [failWrites] was set.
  int failedWriteCount = 0;

  /// What a read waits for, when it is set.
  Completer<void>? readGate;

  /// How many times the Outcomes folder was listed: one per read of the
  /// folder.
  int outcomeListCalls = 0;

  @override
  Future<List<String>> listMarkdownFiles(String subfolder) async {
    if (subfolder == 'Outcomes') outcomeListCalls++;
    final gate = readGate;
    if (gate != null) await gate.future;
    return [
      for (final path in pages.keys)
        if (path.startsWith('$subfolder/')) path,
    ];
  }

  @override
  Future<String?> read(String relativePath,
          {bool allowRememberedId = false}) async =>
      pages[relativePath];

  @override
  Future<void> writeAtomically(String relativePath, String text) async {
    if (failWrites) {
      failedWriteCount++;
      throw StateError('the folder is not writable');
    }
    pages[relativePath] = text;
  }

  @override
  Future<void> remove(String relativePath) async {
    pages.remove(relativePath);
  }
}
