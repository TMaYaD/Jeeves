/// Items sent from other Linux apps reach the Inbox (issue #1500).
///
/// This journey starts from what the runner holds and drives the real intake,
/// host, drain and Inbox screen. Only the platform channels are stood in for:
/// the one that names directories, and the runner's, which
/// `infra/ci/linux-share-check.sh` checks on the built app.
@TestOn('!browser')
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/capture/linux_share_intake.dart';
import 'package:jeeves/capture/share_inbox_host.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/database/store_file_probe.dart';
import 'package:jeeves/database/store_schema.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/onboarding_provider.dart';
import 'package:jeeves/screens/inbox/inbox_screen.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/share_inbox_settle.dart';
import '../test_helpers.dart';

const MethodChannel _pathProviderChannel =
    MethodChannel('plugins.flutter.io/path_provider');
const MethodChannel _shareChannel = MethodChannel('jeeves/linux_share');

final Uint8List _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');

Uint8List _mozUrl(String value) => Uint8List.fromList(
    [for (final unit in value.codeUnits) ...[unit & 0xff, unit >> 8]]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late Directory supportDirectory;

  /// What the runner holds until Dart takes it.
  late List<Map<String, Object?>> held;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    supportDirectory = await Directory.systemTemp.createTemp('linux_support');
    held = [];
    LinuxShareIntake.instance = LinuxShareIntake();

    messenger.setMockMethodCallHandler(
        _pathProviderChannel, (call) async => supportDirectory.path);
    messenger.setMockMethodCallHandler(_shareChannel, (call) async {
      if (call.method != 'take') return null;
      final taken = held;
      held = [];
      return taken;
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(_pathProviderChannel, null);
    messenger.setMockMethodCallHandler(_shareChannel, null);
    _shareChannel.setMethodCallHandler(null);
    await db.close();
    await supportDirectory.delete(recursive: true);
  });

  Directory queue() =>
      Directory(p.join(supportDirectory.path, 'share_inbox'));

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => LinuxShareIntake.instance.idle);
    await tester.runAsync(() => queue().create(recursive: true));
    await settleShareInbox(tester, supportDirectory);
  }

  /// Starts the intake as `prepareStartup` does, then opens the Inbox inside
  /// the host `main.dart` mounts for this platform.
  Future<void> openApp(
    WidgetTester tester, {
    LocalStoreVersions versions = const LocalStoreVersions.absent(),
  }) async {
    await tester.runAsync(() async {
      await LinuxShareIntake.instance.start();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            localStoreVersionsProvider.overrideWith((ref) async => versions),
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

  /// The runner keeps an item and says so.
  Future<void> send(WidgetTester tester, Map<String, Object?> item) async {
    held.add(item);
    await tester.runAsync(() async {
      await messenger.handlePlatformMessage(
        _shareChannel.name,
        const StandardMethodCodec()
            .encodeMethodCall(const MethodCall('waiting')),
        (_) {},
      );
    });
    await settle(tester);
  }

  Future<List<Capture>> captures(WidgetTester tester) async =>
      (await tester.runAsync(db.select(db.captures).get))!;

  testWidgets(
    'text, a titled link and an image sent before the start are in the Inbox '
    'once',
    (tester) async {
      held = [
        {'text': 'Call the plumber'},
        {
          'uris': ['https://example.com/'],
          'mozUrl': _mozUrl('https://example.com/\nAn article'),
        },
        {'image': _png},
      ];

      await openApp(tester);

      expect(find.text('Call the plumber'), findsOneWidget);
      expect(find.text('An article'), findsOneWidget);
      expect(find.text('Shared image'), findsOneWidget);
      expect(find.text('Added to Inbox'), findsOneWidget);
      final attachment =
          (await tester.runAsync(db.select(db.captureAttachments).getSingle))!;
      expect(
        File(p.join(supportDirectory.path, attachment.relativePath))
            .readAsBytesSync(),
        _png,
      );
      expect(queue().listSync(), isEmpty);

      // Jeeves is quit and opened again.
      await closeApp(tester);
      await openApp(tester);

      final stored = await captures(tester);
      expect(stored, hasLength(3));
      expect(stored.map((c) => c.captureSource).toSet(), {'share_sheet'});

      await closeApp(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'an item sent while Jeeves is open appears, and a refused one is reported',
    (tester) async {
      await openApp(tester);
      expect(find.byType(SnackBar), findsNothing);

      await send(tester, {'text': 'Book the dentist'});

      expect(find.text('Book the dentist'), findsOneWidget);
      expect(find.text('Added to Inbox'), findsOneWidget);

      // Let the first message go.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await send(tester, {
        'uris': [Uri.directory(supportDirectory.path).toString()],
      });

      expect(find.text("Couldn't add to Inbox"), findsOneWidget);
      expect(await captures(tester), hasLength(1));

      await closeApp(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'a notice still waiting when the host goes away is left for the next one',
    (tester) async {
      await openApp(tester);

      // Set, and the host removed in the frame that would have shown it.
      LinuxShareIntake.instance.notice.value = 'Added to Inbox';
      await closeApp(tester);

      expect(tester.takeException(), isNull);
      expect(LinuxShareIntake.instance.notice.value, 'Added to Inbox');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'an item sent to a build that cannot open the store waits in the queue',
    (tester) async {
      held = [
        {'text': 'For later'},
      ];

      await openApp(
        tester,
        versions: LocalStoreVersions(
          domainStore: const StoreFileProbe.readable(
              GtdDatabase.supportedSchemaVersion + 1),
          syncStore: const StoreFileProbe.absent(),
        ),
      );

      expect(await captures(tester), isEmpty);
      expect(
        queue().listSync().where((f) => f.path.endsWith('.json')),
        hasLength(1),
      );

      await closeApp(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}
