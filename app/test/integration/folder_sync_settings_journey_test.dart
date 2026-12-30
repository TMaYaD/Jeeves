/// Turning folder sync on from the screen, pairing, and turning it off — through
/// the real controller, plugin, stores and a real temporary folder. The only
/// stand-in is the system folder picker, which is a dialog and cannot run headless,
/// and, for the Mac, the native half of its access to the picked folder.
@TestOn('!browser')
library;

import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/auth/session_gate.dart';
import 'package:jeeves/providers/folder_sync_provider.dart';
import 'package:jeeves/screens/folder_sync/folder_sync_screen.dart';
import 'package:jeeves/sync/device_key_store.dart';
import 'package:jeeves/sync/folder/folder_platform.dart';
import 'package:jeeves/sync/folder/folder_platform_io.dart' show MacFolderPlatform;
import 'package:jeeves/sync/folder/op_log_folder_plugin.dart';
import 'package:jeeves/sync/folder/segment_folder.dart';
import 'package:jeeves/sync/folder/segment_folder_io.dart';
import 'package:jeeves/sync/folder_sync_controller.dart';
import 'package:jeeves/sync/host/sync_host_service.dart';
import 'package:jeeves/sync/folder/folder_metadata.dart';

import '../sync/folder/folder_harness.dart';
import '../sync/host/host_harness.dart';

class _TestPlatform implements FolderPlatform {
  _TestPlatform(this.directory);

  final Directory directory;

  @override
  bool get isAvailable => true;

  @override
  Future<String?> pickFolder() async => directory.path;

  @override
  SegmentFolder open(String location) => DirectorySegmentFolder(Directory(location));
}

/// The Mac's folder dialog: [answer] is the chosen folder, or null to cancel.
class _MacPicker extends FilePickerPlatform {
  Directory? answer;
  int opened = 0;

  @override
  Future<Uri?> pickDirectory({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    opened++;
    return answer?.uri;
  }
}

/// Stands in for the folder dialog and for `FolderAccess.swift`.
_MacPicker _useMacFolderDialog() {
  final systemPicker = FilePickerPlatform.instance;
  final picker = _MacPicker();
  FilePickerPlatform.instance = picker;
  const channel = MethodChannel('jeeves/mac_folder');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    final path = (call.arguments as Map<Object?, Object?>)['path']! as String;
    if (call.method != 'createBookmark') {
      // As the real one: a folder that is not there cannot be opened.
      if (!Directory(path).existsSync()) {
        throw PlatformException(code: 'folder_unavailable');
      }
      return null;
    }
    return {
      // The folder's own path, without the URI's trailing slash.
      'path': path.substring(0, path.length - 1),
      'bookmark': Uint8List.fromList([1]),
    };
  });
  addTearDown(() {
    FilePickerPlatform.instance = systemPicker;
    messenger.setMockMethodCallHandler(channel, null);
  });
  return picker;
}

/// A folder on a storage provider that does not report file sizes.
class _SizelessFolder implements SegmentFolder {
  _SizelessFolder(this._inner);

  final SegmentFolder _inner;

  @override
  Future<int?> length(String path) async {
    if (await _inner.length(path) == null) return null;
    throw FolderSizeUnknown(path);
  }

  @override
  Future<List<String>> listDirectories(String directory) => _inner.listDirectories(directory);

  @override
  Future<List<String>> listFiles(String directory) => _inner.listFiles(directory);

  @override
  Future<Uint8List> read(String path, {required int offset, required int maxBytes}) =>
      _inner.read(path, offset: offset, maxBytes: maxBytes);

  @override
  Future<void> append(String path, Uint8List bytes) => _inner.append(path, bytes);

  @override
  Future<bool> createIfAbsent(String path, Uint8List bytes) =>
      _inner.createIfAbsent(path, bytes);
}

Future<void> _eventually(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 200; attempt++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
    if (finder.evaluate().isNotEmpty) return;
  }
  fail('never found $finder');
}

/// Runs [work] to its end. It may wait on the fake clock and on real files, so
/// both have to move.
Future<void> _complete(WidgetTester tester, Future<void> work) async {
  var done = false;
  final finished = work.whenComplete(() => done = true);
  for (var attempt = 0; attempt < 200 && !done; attempt++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
  }
  if (!done) fail('never finished');
  await finished;
}

void main() {
  group('what Settings offers', () {
    FolderSyncOffer offer({
      SessionGate gate = SessionGate.signedOut,
      bool platformAvailable = true,
      bool folderOn = false,
      bool neverEnrolled = true,
      bool vaultKnown = true,
      bool vaultOn = false,
    }) =>
        folderSyncOfferFor(
          gate: gate,
          platformAvailable: platformAvailable,
          folderOn: folderOn,
          neverEnrolled: neverEnrolled,
          vaultKnown: vaultKnown,
          vaultOn: vaultOn,
        );

    test('a signed-out device with no vault is offered folder sync', () {
      expect(offer(), FolderSyncOffer.offer);
    });

    test('a device that is signed in, or whose gate has not answered, is not offered it', () {
      expect(offer(gate: SessionGate.checking), FolderSyncOffer.none);
      expect(offer(gate: SessionGate.signedInNotEnrolled), FolderSyncOffer.none);
      expect(offer(gate: SessionGate.ready), FolderSyncOffer.none);
    });

    test('a device running the vault, or not yet known to be free of it, is not offered it', () {
      expect(offer(vaultOn: true), FolderSyncOffer.none);
      expect(offer(vaultKnown: false), FolderSyncOffer.none);
    });

    test('a device that has enrolled, or not yet known not to have, is not offered it', () {
      expect(offer(neverEnrolled: false), FolderSyncOffer.none);
    });

    test('a platform with no folder picker is offered nothing', () {
      expect(offer(platformAvailable: false), FolderSyncOffer.none);
      expect(offer(platformAvailable: false, folderOn: true), FolderSyncOffer.none);
    });

    test('while it is on, the way back to the screen is always there', () {
      expect(offer(folderOn: true), FolderSyncOffer.manage);
      expect(offer(folderOn: true, gate: SessionGate.signedInNotEnrolled), FolderSyncOffer.manage);
    });
  });

  group('the screen', () {
    late Directory directory;
    late HostDevice deviceA;
    late SyncHostService hostA;
    late FolderDevice deviceB;
    late FolderSyncController controller;

    setUp(() async {
      directory = Directory.systemTemp.createTempSync('folder-screen-');
      addTearDown(() => directory.deleteSync(recursive: true));
      deviceB = await FolderDevice.open('b-phone', directory);
      addTearDown(() => deviceB.close());
      await deviceB.bind(label: 'Kitchen tablet');
      deviceA = HostDevice.open('a');
      addTearDown(() => deviceA.close());
      hostA = await deviceA.startHost();
      addTearDown(() => hostA.detach(opLogFolderPluginId));
      controller = FolderSyncController(
        host: hostA,
        database: deviceA.sync,
        keyStore: InMemoryDeviceKeyStore(),
        openFolder: (location) => DirectorySegmentFolder(Directory(location)),
        isEligible: () async => true,
        nowMs: () => deviceA.wall.nowMs,
      );
    });

    testWidgets('on the Mac: choosing a folder starts sync, and it carries on after a restart',
        (tester) async {
      final picker = _useMacFolderDialog()..answer = directory;
      const platform = MacFolderPlatform();
      final keyStore = InMemoryDeviceKeyStore();
      FolderSyncController build() => FolderSyncController(
            host: hostA,
            database: deviceA.sync,
            keyStore: keyStore,
            openFolder: platform.open,
            isEligible: () async => true,
            nowMs: () => deviceA.wall.nowMs,
          );
      final first = build();
      await tester.pumpWidget(ProviderScope(
        overrides: [
          folderPlatformProvider.overrideWithValue(platform),
          folderSyncControllerProvider.overrideWith((ref) async => first),
        ],
        child: const MaterialApp(home: FolderSyncScreen()),
      ));
      await _eventually(tester, find.byKey(const Key('folder_sync_choose')));
      await tester.tap(find.byKey(const Key('folder_sync_choose')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('folder_sync_accept_unencrypted')));
      await _eventually(tester, find.byKey(const Key('folder_sync_fingerprint')));

      expect(
          tester.widget<Text>(find.byKey(const Key('folder_sync_location'))).data, directory.path);
      expect(find.textContaining('mac-folder:'), findsNothing);
      expect(find.textContaining('bookmark'), findsNothing);
      expect(first.runState, FolderSyncRunState.running);

      // Quit and open again: the same stores, a new controller, nothing chosen.
      await _complete(tester, hostA.detach(opLogFolderPluginId));
      final second = build();
      await _complete(tester, second.resume());
      expect(second.runState, FolderSyncRunState.running);
      expect(picker.opened, 1);
      // Nothing may stay attached on the test's fake clock.
      await _complete(tester, second.turnOff());
    });

    /// Folder sync turned on from the screen of a Mac, over [directory].
    Future<(_MacPicker, FolderSyncController)> turnedOnOnAMac(WidgetTester tester) async {
      final picker = _useMacFolderDialog()..answer = directory;
      const platform = MacFolderPlatform();
      final onMac = FolderSyncController(
        host: hostA,
        database: deviceA.sync,
        keyStore: InMemoryDeviceKeyStore(),
        openFolder: platform.open,
        isEligible: () async => true,
        nowMs: () => deviceA.wall.nowMs,
      );
      await tester.pumpWidget(ProviderScope(
        overrides: [
          folderPlatformProvider.overrideWithValue(platform),
          folderSyncControllerProvider.overrideWith((ref) async => onMac),
        ],
        child: const MaterialApp(home: FolderSyncScreen()),
      ));
      await _eventually(tester, find.byKey(const Key('folder_sync_choose')));
      await tester.tap(find.byKey(const Key('folder_sync_choose')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('folder_sync_accept_unencrypted')));
      await _eventually(tester, find.byKey(const Key('folder_sync_fingerprint')));
      await tester.pumpAndSettle(); // the warning's dialog is gone
      expect(find.byKey(const Key('folder_sync_unreadable')), findsNothing);
      return (picker, onMac);
    }

    Future<void> turnOffFromTheScreen(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('folder_sync_turn_off')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('folder_sync_confirm_turn_off')));
      await _eventually(tester, find.byKey(const Key('folder_sync_choose')));
    }

    /// Moves the picked folder away; it is put back before the folder is removed.
    Directory moveFolderAway() {
      final original = directory.path;
      final moved = Directory(original).renameSync('$original-moved');
      addTearDown(() {
        if (moved.existsSync()) moved.deleteSync(recursive: true);
        Directory(original).createSync();
      });
      return moved;
    }

    testWidgets('a moved folder is said, and chosen again where it is now', (tester) async {
      final (picker, onMac) = await turnedOnOnAMac(tester);
      final moved = moveFolderAway();
      await _complete(tester, onMac.scanNow());
      await _eventually(tester, find.byKey(const Key('folder_sync_unreadable')));
      expect(find.textContaining('It may have been moved or deleted'), findsOneWidget);

      const missed = '3f2d1c4e-5a6b-4c8d-9e0f-1a2b3c4d5e6f';
      await _complete(
          tester,
          deviceA.domain.todoDao
              .insertOutcome(id: missed, title: 'While it was away', userId: 'user'));
      expect(directory.existsSync(), isFalse, reason: 'nothing is made where it was');

      picker.answer = moved;
      await tester.tap(find.byKey(const Key('folder_sync_choose_again')));
      await _eventually(tester, find.text(moved.path));
      expect(find.byType(AlertDialog), findsNothing, reason: 'it was accepted for this folder');
      expect(find.byKey(const Key('folder_sync_unreadable')), findsNothing);
      expect(onMac.runState, FolderSyncRunState.running);
      expect(directory.existsSync(), isFalse);

      final memberId = memberUuidFromNodeId(hostA.deviceNodeId);
      bool written() => envelopesOf(moved, memberId).map(latin1.decode).join().contains(missed);
      await _complete(tester, hostA.deliverAll());
      for (var attempt = 0; attempt < 200 && !written(); attempt++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      expect(written(), isTrue);

      await turnOffFromTheScreen(tester);
    });

    testWidgets('a deleted folder is not swapped for another until sync is turned off',
        (tester) async {
      final (picker, onMac) = await turnedOnOnAMac(tester);
      final original = directory.path;
      directory.deleteSync(recursive: true);
      addTearDown(() => Directory(original).createSync());
      await _complete(tester, onMac.scanNow());
      await _eventually(tester, find.byKey(const Key('folder_sync_unreadable')));

      final empty = Directory.systemTemp.createTempSync('folder-screen-new-');
      addTearDown(() => empty.deleteSync(recursive: true));
      picker.answer = empty;
      await tester.tap(find.byKey(const Key('folder_sync_choose_again')));
      await _eventually(tester, find.byKey(const Key('folder_sync_message')));
      expect(find.text('Folder sync is already on with another folder. Turn it off first.'),
          findsOneWidget);
      expect(empty.listSync(), isEmpty);

      await turnOffFromTheScreen(tester);
      await tester.tap(find.byKey(const Key('folder_sync_choose')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('folder_sync_accept_unencrypted')));
      await _eventually(tester, find.byKey(const Key('folder_sync_fingerprint')));
      expect(find.text(empty.path), findsOneWidget);
      await turnOffFromTheScreen(tester);
    });

    testWidgets('cancelling the choice keeps the folder that was chosen', (tester) async {
      final (picker, onMac) = await turnedOnOnAMac(tester);
      final before = await tester.runAsync(onMac.activeBinding);
      moveFolderAway();
      await _complete(tester, onMac.scanNow());
      await _eventually(tester, find.byKey(const Key('folder_sync_unreadable')));

      picker.answer = null;
      await tester.tap(find.byKey(const Key('folder_sync_choose_again')));
      await _eventually(
          tester,
          find.byWidgetPredicate((widget) =>
              widget is ButtonStyleButton &&
              widget.key == const Key('folder_sync_choose_again') &&
              widget.onPressed != null));

      expect(picker.opened, 2);
      final after = await tester.runAsync(onMac.activeBinding);
      expect(after!.folderLocation, before!.folderLocation);
      expect(find.byKey(const Key('folder_sync_message')), findsNothing);
      await turnOffFromTheScreen(tester);
    });

    testWidgets('a folder that cannot be read still offers turning folder sync off',
        (tester) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          folderPlatformProvider.overrideWithValue(_TestPlatform(directory)),
          folderSyncControllerProvider.overrideWith((ref) async => controller),
          folderSyncSummaryProvider.overrideWith((ref) async => throw StateError('unreadable')),
        ],
        child: const MaterialApp(home: FolderSyncScreen()),
      ));
      await _eventually(tester, find.byKey(const Key('folder_sync_unreadable')));
      expect(find.byKey(const Key('folder_sync_choose_again')), findsOneWidget);
      expect(find.byKey(const Key('folder_sync_turn_off')), findsOneWidget);
    });

    testWidgets('choose a folder, pair the other device, turn it off', (tester) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          folderPlatformProvider.overrideWithValue(_TestPlatform(directory)),
          folderSyncControllerProvider.overrideWith((ref) async => controller),
        ],
        child: const MaterialApp(home: FolderSyncScreen()),
      ));
      await _eventually(tester, find.byKey(const Key('folder_sync_choose')));
      expect(find.byKey(const Key('folder_sync_permanent_warning')), findsOneWidget);

      // Declining the confirmation writes nothing.
      await tester.tap(find.byKey(const Key('folder_sync_choose')));
      await tester.pumpAndSettle();
      expect(find.textContaining('does not encrypt this folder'), findsWidgets);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      final ownDirectories = await tester.runAsync(() => DirectorySegmentFolder(directory)
          .listDirectories('ops')
          .then((names) => names.where((name) => name != deviceB.memberId).toList()));
      expect(ownDirectories, isEmpty);

      await tester.tap(find.byKey(const Key('folder_sync_choose')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('folder_sync_accept_unencrypted')));
      await _eventually(tester, find.byKey(const Key('folder_sync_fingerprint')));
      expect(find.byKey(Key('folder_sync_member_${deviceB.memberId}')), findsOneWidget);
      expect(find.text('Kitchen tablet'), findsOneWidget,
          reason: 'the other device is told apart by its name, not by "This device"');
      expect(find.textContaining('Not paired'), findsOneWidget);

      await tester.tap(find.byKey(Key('folder_sync_pair_${deviceB.memberId}')));
      await tester.pumpAndSettle();
      expect(find.textContaining('check that its key fingerprint reads'), findsOneWidget);
      expect(find.textContaining('Pair with Kitchen tablet?'), findsOneWidget);
      // A device lost to a reinstall can show no fingerprint: the dialog says
      // what to do then, after asking for the comparison.
      final body = tester
          .widget<Text>(find.textContaining('check that its key fingerprint reads'))
          .data!;
      expect(body, contains('If Kitchen tablet can no longer show its fingerprint'));
      expect(body, contains('compare with a fingerprint you noted from its folder sync screen earlier'));
      expect(body, contains('pair without comparing, but that trusts everyone who can write to this folder'));
      expect(body.indexOf('check that its key fingerprint reads'),
          lessThan(body.indexOf('can no longer show its fingerprint')),
          reason: 'comparing comes first');
      expect(
          find.descendant(
              of: find.byKey(const Key('folder_sync_confirm_pair')), matching: find.text('Pair')),
          findsOneWidget);
      expect(find.text('It matches, pair'), findsNothing);
      expect(
          find.descendant(
              of: find.byType(AlertDialog), matching: find.byType(SingleChildScrollView)),
          findsOneWidget,
          reason: 'the warning at the end is not cut off on a small screen');
      await tester.tap(find.byKey(const Key('folder_sync_confirm_pair')));
      await _eventually(tester, find.text('Paired'));

      await tester.tap(find.byKey(const Key('folder_sync_turn_off')));
      await tester.pumpAndSettle();
      expect(find.textContaining('stay there'), findsOneWidget);
      expect(find.textContaining('waiting to be written'), findsNothing);
      await tester.tap(find.byKey(const Key('folder_sync_confirm_turn_off')));
      await _eventually(tester, find.byKey(const Key('folder_sync_choose')));
    });

    testWidgets('a device name from the folder is shown as one line of plain text',
        (tester) async {
      final memberFile = File('${directory.path}/ops/${deviceB.memberId}/member.json');
      final member = jsonDecode(memberFile.readAsStringSync()) as Map<String, Object?>;
      memberFile.writeAsStringSync(
          jsonEncode({...member, 'device_label': 'Kitchen\n\u{202E}tablet\u{2066}'}));

      await tester.pumpWidget(ProviderScope(
        overrides: [
          folderPlatformProvider.overrideWithValue(_TestPlatform(directory)),
          folderSyncControllerProvider.overrideWith((ref) async => controller),
        ],
        child: const MaterialApp(home: FolderSyncScreen()),
      ));
      await _eventually(tester, find.byKey(const Key('folder_sync_choose')));
      await tester.tap(find.byKey(const Key('folder_sync_choose')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('folder_sync_accept_unencrypted')));
      await _eventually(tester, find.byKey(const Key('folder_sync_fingerprint')));
      expect(find.text('Kitchen tablet'), findsOneWidget);

      await tester.tap(find.byKey(Key('folder_sync_pair_${deviceB.memberId}')));
      await tester.pumpAndSettle();
      expect(find.text('Pair with Kitchen tablet?'), findsOneWidget);
      final body = tester
          .widget<Text>(find.textContaining('check that its key fingerprint reads'))
          .data!;
      expect(body, contains('On Kitchen tablet, check that'));
      expect(body, contains('Kitchen tablet shows the same'));
      expect(body, isNot(contains('\u{202E}')));
      expect(body, isNot(contains('\u{2066}')));

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('folder_sync_turn_off')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('folder_sync_confirm_turn_off')));
      await _eventually(tester, find.byKey(const Key('folder_sync_choose')));
    });

    testWidgets('a storage app that reports no file sizes is named, not "something went wrong"',
        (tester) async {
      final sizelessController = FolderSyncController(
        host: hostA,
        database: deviceA.sync,
        keyStore: InMemoryDeviceKeyStore(),
        openFolder: (location) => _SizelessFolder(DirectorySegmentFolder(Directory(location))),
        isEligible: () async => true,
        nowMs: () => deviceA.wall.nowMs,
      );
      await tester.pumpWidget(ProviderScope(
        overrides: [
          folderPlatformProvider.overrideWithValue(_TestPlatform(directory)),
          folderSyncControllerProvider.overrideWith((ref) async => sizelessController),
        ],
        child: const MaterialApp(home: FolderSyncScreen()),
      ));
      await _eventually(tester, find.byKey(const Key('folder_sync_choose')));

      await tester.tap(find.byKey(const Key('folder_sync_choose')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('folder_sync_accept_unencrypted')));
      await _eventually(tester, find.byKey(const Key('folder_sync_message')));

      expect(find.textContaining("doesn't tell Jeeves how large its files are"), findsOneWidget);
      expect(find.textContaining('Something went wrong'), findsNothing);
    });
  });
}
