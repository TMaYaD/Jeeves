/// Items shared from another Mac app reach the Inbox (issue #1458).
///
/// The Share extension cannot write into the app's container, so it leaves each
/// item in a folder of its own. This journey starts from that folder and drives
/// the real host, the real drain and the real Inbox screen. Only the two
/// platform channels are stood in for: the ones that name directories, and the
/// native collecting, which `infra/ci/macos-share-queue-check.sh` and
/// `infra/ci/macos-share-check.sh` check on a Mac.
@TestOn('!browser')
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/capture/share_inbox_host.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/onboarding_provider.dart';
import 'package:jeeves/screens/inbox/inbox_screen.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/share_inbox_settle.dart';
import '../test_helpers.dart';

const _fixtures = 'test/fixtures/share_inbox';
const _imageShareId = '44444444-4444-4444-8444-444444444444';
const _imageBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

const MethodChannel _pathProviderChannel =
    MethodChannel('plugins.flutter.io/path_provider');
const MethodChannel _sharedItemsChannel = MethodChannel('jeeves/shared_items');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late Directory sharedFolder;
  late Directory supportDirectory;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Directory sharedQueue() =>
      Directory(p.join(sharedFolder.path, 'share_inbox'));

  /// Stands in for the native collector: moves the queued images and then the
  /// queued files into [into].
  List<String> collectInto(String into) {
    for (final folder in ['capture_attachments', 'share_inbox']) {
      final source = Directory(p.join(sharedFolder.path, folder));
      if (!source.existsSync()) continue;
      Directory(p.join(into, folder)).createSync(recursive: true);
      for (final file in source.listSync().whereType<File>()) {
        if (folder == 'share_inbox' && !file.path.endsWith('.json')) continue;
        file.renameSync(p.join(into, folder, p.basename(file.path)));
      }
    }
    return [];
  }

  Future<Object?> answerSharedItems(MethodCall call) async {
    return switch (call.method) {
      'getFolderPath' => sharedFolder.path,
      'collect' => collectInto((call.arguments as Map)['into'] as String),
      _ => null,
    };
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    sharedFolder = await Directory.systemTemp.createTemp('mac_shared_items');
    supportDirectory = await Directory.systemTemp.createTemp('mac_support');

    sharedQueue().createSync();
    for (final name in ['text', 'url_with_subject', 'image']) {
      File('$_fixtures/$name.json')
          .copySync(p.join(sharedQueue().path, '$name.json'));
    }
    Directory(p.join(sharedFolder.path, 'capture_attachments')).createSync();
    File(p.join(
            sharedFolder.path, 'capture_attachments', '$_imageShareId.png'))
        .writeAsBytesSync(base64Decode(_imageBase64));

    messenger.setMockMethodCallHandler(
        _pathProviderChannel, (call) async => supportDirectory.path);
    messenger.setMockMethodCallHandler(_sharedItemsChannel, answerSharedItems);
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(_pathProviderChannel, null);
    messenger.setMockMethodCallHandler(_sharedItemsChannel, null);
    await db.close();
    await sharedFolder.delete(recursive: true);
    await supportDirectory.delete(recursive: true);
  });

  /// Waits until an item has left both queues: collected from the shared
  /// folder, then drained from the app's own.
  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => shareInboxDrained(sharedFolder));
    await tester.runAsync(() async {
      Directory(p.join(supportDirectory.path, 'share_inbox'))
          .createSync(recursive: true);
    });
    await settleShareInbox(tester, supportDirectory);
  }

  /// Opens the Inbox inside the host `main.dart` mounts for this platform.
  Future<void> openInbox(WidgetTester tester) async {
    // Inside runAsync so the host's first pass does its real file I/O in the
    // real zone rather than the fake-async test zone.
    await tester.runAsync(() async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            hasAnyItemProvider.overrideWith((ref) => Stream.value(true)),
          ],
          child: MaterialApp(
            home: shareInboxHostFor(child: const InboxScreen()),
          ),
        ),
      );
    });
    await settle(tester);
  }

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }

  testWidgets(
    'text, a link and an image shared on a Mac appear in the Inbox once',
    (tester) async {
      await openInbox(tester);

      expect(find.text('Call the plumber about the boiler'), findsOneWidget);
      expect(find.text('An interesting article'), findsOneWidget);
      expect(find.text('Shared image'), findsOneWidget);

      final attachment =
          (await tester.runAsync(db.select(db.captureAttachments).getSingle))!;
      expect(attachment.captureId, _imageShareId);
      final image =
          File(p.join(supportDirectory.path, attachment.relativePath));
      expect(image.readAsBytesSync(), base64Decode(_imageBase64));

      expect(sharedQueue().listSync(), isEmpty);
      expect(
        Directory(p.join(sharedFolder.path, 'capture_attachments')).listSync(),
        isEmpty,
      );

      // Jeeves is quit and opened again.
      await closeApp(tester);
      await openInbox(tester);

      expect(find.text('Call the plumber about the boiler'), findsOneWidget);
      final captures =
          (await tester.runAsync(db.select(db.captures).get))!;
      expect(captures, hasLength(3));
      expect(captures.map((c) => c.captureSource).toSet(), {'share_sheet'});

      await closeApp(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'an item shared while Jeeves is open appears without a restart, even if '
    'the folder could not be named at start',
    (tester) async {
      var lookupsToFail = 1;
      messenger.setMockMethodCallHandler(_sharedItemsChannel, (call) async {
        if (call.method == 'getFolderPath' && lookupsToFail-- > 0) {
          throw PlatformException(code: 'unavailable');
        }
        return answerSharedItems(call);
      });
      await openInbox(tester);

      // Jeeves is left and returned to, which is the next chance to watch.
      await tester.runAsync(() async {
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
      });
      await settle(tester);

      // Written as the extension writes it: a temporary file, then a rename.
      await tester.runAsync(() async {
        final temporary =
            File(p.join(sharedQueue().path, 'late.json.tmp'))
              ..writeAsStringSync(jsonEncode({
                'version': 1,
                'shareId': '55555555-5555-4555-8555-555555555555',
                'receivedAt': '2026-11-11T09:00:00Z',
                'text': 'Book the dentist',
                'subject': null,
                'attachment': null,
              }));
        temporary.renameSync(p.join(sharedQueue().path, 'late.json'));
      });
      await settle(tester);

      expect(find.text('Book the dentist'), findsOneWidget);
      expect(sharedQueue().listSync(), isEmpty);

      await closeApp(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'what was already collected reaches the Inbox when collecting fails',
    (tester) async {
      messenger.setMockMethodCallHandler(_sharedItemsChannel, (call) async {
        if (call.method == 'collect') {
          throw PlatformException(code: 'shared_items_folder');
        }
        return answerSharedItems(call);
      });
      sharedQueue()
          .listSync()
          .forEach((queued) => queued.deleteSync());
      final appQueue =
          Directory(p.join(supportDirectory.path, 'share_inbox'))
            ..createSync();
      File('$_fixtures/text.json')
          .copySync(p.join(appQueue.path, 'text.json'));

      await openInbox(tester);

      expect(find.text('Call the plumber about the boiler'), findsOneWidget);

      await closeApp(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
