import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/capture/share_inbox.dart';
import 'package:jeeves/capture/share_inbox_host.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/onboarding_provider.dart';
import 'package:jeeves/screens/inbox/inbox_screen.dart';
import 'package:jeeves/services/clarification_service.dart';
import 'package:jeeves/sync/ids.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import '../helpers/share_inbox_settle.dart';
import '../test_helpers.dart';

const _fixtures = 'test/fixtures/share_inbox';

/// The channel the app asks where its documents directory is.
const MethodChannel _pathProviderChannel =
    MethodChannel('plugins.flutter.io/path_provider');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late Directory filesDirectory;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    filesDirectory = await Directory.systemTemp.createTemp('push_journey');
    Directory(p.join(filesDirectory.path, shareInboxDirectoryName)).createSync();

    // The drain asks the platform where the local stores are before it writes
    // anything, and there is no platform here. Point it at this test's
    // directory: with no store file in it the verdict is "nothing to refuse".
    messenger.setMockMethodCallHandler(_pathProviderChannel, (call) async {
      if (call.method == 'getApplicationDocumentsDirectory') {
        return filesDirectory.path;
      }
      return null;
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(_pathProviderChannel, null);
    await db.close();
    await filesDirectory.delete(recursive: true);
  });

  File queueFixture(String name, {String? as}) {
    final inbox = Directory(p.join(filesDirectory.path, shareInboxDirectoryName));
    return File('$_fixtures/$name.json')
        .copySync(p.join(inbox.path, as ?? '$name.json'));
  }

  Directory queue() =>
      Directory(p.join(filesDirectory.path, shareInboxDirectoryName));

  /// Queues a fixture the way the native side does: write the `.tmp` file,
  /// then rename it onto the queue.
  Future<void> publish(
      WidgetTester tester, String fixture, String fileName) async {
    final inbox = queue();
    final tmp = File(p.join(inbox.path, '$fileName.tmp'));
    await tester.runAsync(() async {
      await tmp.writeAsString(
          File('$_fixtures/$fixture.json').readAsStringSync());
      await tmp.rename(p.join(inbox.path, fileName));
    });
  }

  Future<void> openInbox(WidgetTester tester) async {
    // Built inside runAsync so the host's initial drain does its real file I/O
    // in the real zone rather than the fake-async test zone.
    await tester.runAsync(() async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            hasAnyItemProvider.overrideWith((ref) => Stream.value(true)),
          ],
          child: MaterialApp(
            home: ShareInboxHost(
              filesDirectoryLoader: () async => filesDirectory,
              child: const InboxScreen(),
            ),
          ),
        ),
      );
      if (shareInboxHoldsQueuedFile(filesDirectory)) {
        await shareInboxDrained(filesDirectory);
      } else {
        // Nothing shows when the folder watch has subscribed, and a file
        // published before it has would be missed.
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    });
    await settleShareInbox(tester, filesDirectory);
  }

  final pushedId = pushedCaptureIdFor('com.example.mailwatcher', 'm-123');

  testWidgets('a push queued while Jeeves was closed lands in the Inbox on '
      'app open', (tester) async {
    queueFixture('pushed_full');

    await openInbox(tester);

    expect(find.text('Reply to Priya about the lease'), findsOneWidget);

    final capture = await db.captureDao.getCapture(pushedId);
    expect(capture, isNotNull);
    expect(capture!.captureSource, 'app_push');
    expect(capture.sourceAppName, 'Mail Watcher');
    expect(capture.sourceLink, 'https://mail.example.com/m/123');
    // Who Android verified as the caller is kept, not just used to derive the
    // id: it is what Jeeves trusts for the sender's name.
    expect(capture.sourcePackage, 'com.example.mailwatcher');
    expect(capture.sourcePackageLabel, isNull);
    expect(capture.notes, 'She needs an answer by Friday');
    expect(capture.clarifiedAt, isNull);
    expect(queue().listSync(), isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('a push that carries the name Android gave the sender keeps '
      'that name on the Capture', (tester) async {
    queueFixture('pushed_with_sender_label');

    await openInbox(tester);

    final capture = await db.captureDao.getCapture(pushedId);
    expect(capture, isNotNull);
    expect(capture!.sourcePackage, 'com.example.mailwatcher');
    expect(capture.sourcePackageLabel, 'Mail');
    // The sender's own claim stays on the row, and is never the label.
    expect(capture.sourceAppName, 'Mail Watcher');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('the same id pushed again after a clarify is still one Capture, '
      'out of the Inbox', (tester) async {
    queueFixture('pushed_full');
    await openInbox(tester);
    await tester.runAsync(() => db.captureDao
        .stampClarified(pushedId, at: DateTime.utc(2026, 12, 5, 9)));

    queueFixture('pushed_full', as: 'push-again.json');
    // The drain does real file I/O, so it runs in the real zone.
    await tester.runAsync(() => drainShareInbox(
        db: db, filesDirectory: filesDirectory, userId: 'local'));
    await settleShareInbox(tester, filesDirectory);

    expect(await db.select(db.captures).get(), hasLength(1));
    expect((await db.captureDao.getCapture(pushedId))!.clarifiedAt,
        DateTime.utc(2026, 12, 5, 9));
    expect(
        await tester.runAsync(() => db.captureDao.watchInbox().first),
        isEmpty,
    );
    expect(queue().listSync(), isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('the same id pushed again after a discard is still one Capture, '
      'out of the Inbox', (tester) async {
    queueFixture('pushed_full');
    await openInbox(tester);
    // A discard is the zero-Outcome verdict, and it goes through the service
    // the app runs: the Capture is stamped and kept, never deleted.
    await tester.runAsync(() => DaoClarificationService(db)
        .discardCapture(pushedId, now: DateTime.utc(2026, 12, 5, 9)));

    queueFixture('pushed_full', as: 'push-again.json');
    // The drain does real file I/O, so it runs in the real zone.
    await tester.runAsync(() => drainShareInbox(
        db: db, filesDirectory: filesDirectory, userId: 'local'));
    await settleShareInbox(tester, filesDirectory);

    expect(await db.select(db.captures).get(), hasLength(1));
    expect(
        await tester.runAsync(() => db.captureDao.watchInbox().first),
        isEmpty,
    );
    expect(queue().listSync(), isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('a push with no id and no optional fields still lands',
      (tester) async {
    queueFixture('pushed_text_only');

    await openInbox(tester);

    expect(find.text('Buy milk'), findsOneWidget);
    final capture = await db.select(db.captures).getSingle();
    expect(capture.id, '66666666-6666-4666-8666-666666666666');
    expect(capture.sourceAppName, isNull);
    expect(capture.sourceLink, isNull);
    expect(capture.notes, isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('a push that arrives while the Inbox is open shows at once',
      (tester) async {
    await openInbox(tester);

    await publish(tester, 'pushed_full', 'push-com.example.mailwatcher-a.json');
    await settleShareInbox(tester, filesDirectory);

    expect(find.text('Reply to Priya about the lease'), findsOneWidget);
    expect(await db.select(db.captures).get(), hasLength(1));
    expect(queue().listSync(), isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('two pushes sent back to back while the Inbox is open both show',
      (tester) async {
    await openInbox(tester);

    await publish(tester, 'pushed_full', 'push-com.example.mailwatcher-a.json');
    await publish(tester, 'pushed_text_only', 'push-com.example.chat-b.json');
    await settleShareInbox(tester, filesDirectory);

    expect(find.text('Reply to Priya about the lease'), findsOneWidget);
    expect(find.text('Buy milk'), findsOneWidget);
    expect(await db.select(db.captures).get(), hasLength(2));
    expect(queue().listSync(), isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  test('a malformed push survives the drain untouched', () async {
    final bad = File(p.join(queue().path, 'push-bad.json'))
      ..writeAsStringSync(jsonEncode({'version': 2, 'pushId': 'x'}));

    await drainShareInbox(
        db: db, filesDirectory: filesDirectory, userId: 'local');

    expect(bad.existsSync(), isTrue);
    expect(await db.select(db.captures).get(), isEmpty);
  });
}
