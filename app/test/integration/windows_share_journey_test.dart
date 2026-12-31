/// Items shared from another Windows app reach the Inbox (issue #1477).
///
/// Windows starts `jeeves.exe` with the share, which queues it in the app's own
/// folder. This journey starts from that queue and drives the real host, the
/// real drain and the real Inbox screen. Only the channel that names the folder
/// is stood in for. The native reading and queueing run on Windows alone, in
/// `infra/ci/windows-share-check.ps1`.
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late Directory supportDirectory;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Directory queue() =>
      Directory(p.join(supportDirectory.path, 'share_inbox'));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    supportDirectory = await Directory.systemTemp.createTemp('windows_support');
    queue().createSync();
    messenger.setMockMethodCallHandler(
        _pathProviderChannel, (call) async => supportDirectory.path);
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(_pathProviderChannel, null);
    await db.close();
    await supportDirectory.delete(recursive: true);
  });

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
    await settleShareInbox(tester, supportDirectory);
  }

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }

  testWidgets(
    'text, a link and an image shared while Jeeves was closed appear once',
    (tester) async {
      for (final name in ['text', 'url_with_subject', 'image']) {
        File('$_fixtures/$name.json')
            .copySync(p.join(queue().path, '$name.json'));
      }
      Directory(p.join(supportDirectory.path, 'capture_attachments'))
          .createSync();
      File(p.join(supportDirectory.path, 'capture_attachments',
              '$_imageShareId.png'))
          .writeAsBytesSync(base64Decode(_imageBase64));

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
      expect(queue().listSync(), isEmpty);

      // Jeeves is closed and opened again.
      await closeApp(tester);
      await openInbox(tester);

      expect(find.text('Call the plumber about the boiler'), findsOneWidget);
      final captures =
          (await tester.runAsync(db.select(db.captures).get))!;
      expect(captures, hasLength(3));
      expect(captures.map((c) => c.captureSource).toSet(), {'share_sheet'});

      await closeApp(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'an item shared while Jeeves is open appears without a restart',
    (tester) async {
      await openInbox(tester);

      // Written as `jeeves.exe` writes it: a temporary file, then a rename.
      await tester.runAsync(() async {
        final temporary = File(p.join(queue().path, 'late.json.tmp'))
          ..writeAsStringSync(jsonEncode({
            'version': 1,
            'shareId': '55555555-5555-4555-8555-555555555555',
            'receivedAt': '2026-11-11T09:00:00Z',
            'text': 'Book the dentist',
            'subject': null,
            'attachment': null,
          }));
        temporary.renameSync(p.join(queue().path, 'late.json'));
      });
      await settleShareInbox(tester, supportDirectory);

      expect(find.text('Book the dentist'), findsOneWidget);
      expect(queue().listSync(), isEmpty);

      await closeApp(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
