/// The link a pushed Capture came from: shown on the Capture in the Inbox and
/// on the clarify card, and opened in one tap (issue #1205).
///
/// Real drain, real in-memory store, real widgets. Only the opener is a fake:
/// the journey records what it was asked to open and answers with whatever the
/// test sets, so "one tap leaves Jeeves for the linked app" is asserted at the
/// boundary the widget owns.
library;

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/capture/share_inbox.dart';
import 'package:jeeves/capture/share_inbox_host.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/database/daos/capture_dao.dart' show CarvedOutcome;
import 'package:jeeves/models/clarify_mode.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/providers/clarify_mode_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/onboarding_provider.dart';
import 'package:jeeves/providers/source_link_opener_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/screens/inbox/inbox_clarify_screen.dart';
import 'package:jeeves/screens/inbox/inbox_screen.dart';
import 'package:jeeves/screens/task_detail/task_detail_screen.dart';
import 'package:jeeves/services/clarification_service.dart';
import 'package:jeeves/services/source_link_opener.dart';
import 'package:jeeves/sync/ids.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';
import '../helpers/clarify_card.dart' show pinAllOnOneScreen;

const _fixtures = 'test/fixtures/share_inbox';

const MethodChannel _pathProviderChannel =
    MethodChannel('plugins.flutter.io/path_provider');

/// The n-m clarify mode, pinned so a test can exercise that body.
class _NToMClarifyMode extends ClarifyModeNotifier {
  @override
  ClarifyMode build() => ClarifyMode.nToM;
}

/// Records what it was asked to open, and answers with [result].
class _RecordingOpener implements SourceLinkOpener {
  _RecordingOpener(this.result);

  SourceLinkOpenResult result;
  final List<String> opened = [];

  @override
  Future<SourceLinkOpenResult> open(String link) async {
    opened.add(link);
    return result;
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 150));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late Directory filesDirectory;
  late _RecordingOpener opener;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  final pushedId = pushedCaptureIdFor('com.example.mailwatcher', 'm-123');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    filesDirectory = await Directory.systemTemp.createTemp('source_link');
    Directory(p.join(filesDirectory.path, shareInboxDirectoryName))
        .createSync(recursive: true);
    opener = _RecordingOpener(SourceLinkOpenResult.opened);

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

  void queueFixture(String name, {String? as}) {
    File('$_fixtures/$name.json').copySync(p.join(
        filesDirectory.path, shareInboxDirectoryName, as ?? '$name.json'));
  }

  Widget scope(Widget child) => ProviderScope(
        overrides: [
          ...pinAllOnOneScreen,
          databaseProvider.overrideWithValue(db),
          hasAnyItemProvider.overrideWith((ref) => Stream.value(true)),
          sourceLinkOpenerProvider.overrideWithValue(opener),
        ],
        child: MaterialApp(home: child),
      );

  Future<void> openInbox(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(scope(ShareInboxHost(
        filesDirectoryLoader: () async => filesDirectory,
        child: const InboxScreen(),
      )));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await _settle(tester);
  }

  Future<void> openClarify(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(scope(InboxClarifyScreen(captureId: pushedId)));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await _settle(tester);
  }

  Future<void> openOutcome(WidgetTester tester, String outcomeId) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(scope(TaskDetailScreen(todoId: outcomeId)));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await _settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }

  testWidgets('the Inbox row shows the link and the name Android gave the '
      'sender, and one tap opens that link', (tester) async {
    queueFixture('pushed_with_sender_label');

    await openInbox(tester);

    expect(find.text('From Mail'), findsOneWidget);
    expect(find.text('https://mail.example.com/m/123'), findsOneWidget);

    await tester.tap(find.byKey(const Key('capture_source_link')));
    await _settle(tester);

    expect(opener.opened, ['https://mail.example.com/m/123']);
    // The tap opened the link; it did not open the clarify screen.
    expect(find.byType(InboxClarifyScreen), findsNothing);

    await close(tester);
  });

  testWidgets('the clarify screen offers the same link', (tester) async {
    queueFixture('pushed_with_sender_label');
    await openInbox(tester);
    await close(tester);

    await openClarify(tester);

    expect(find.text('From Mail'), findsOneWidget);
    expect(find.text('https://mail.example.com/m/123'), findsOneWidget);

    await tester.tap(find.byKey(const Key('capture_source_link')));
    await _settle(tester);
    expect(opener.opened, ['https://mail.example.com/m/123']);

    await close(tester);
  });

  testWidgets('the n-m clarify body offers the same link', (tester) async {
    queueFixture('pushed_with_sender_label');
    await openInbox(tester);
    await close(tester);

    await tester.runAsync(() async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          ...pinAllOnOneScreen,
          databaseProvider.overrideWithValue(db),
          hasAnyItemProvider.overrideWith((ref) => Stream.value(true)),
          sourceLinkOpenerProvider.overrideWithValue(opener),
          clarifyModeProvider.overrideWith(() => _NToMClarifyMode()),
          // The n-m body watches the carved Outcomes. A one-shot stream keeps
          // a pending drift timer out of the test.
          carvedOutcomesProvider(pushedId)
              .overrideWith((_) => Stream.value(const <CarvedOutcome>[])),
        ],
        child: MaterialApp(home: InboxClarifyScreen(captureId: pushedId)),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await _settle(tester);

    expect(find.text('From Mail'), findsOneWidget);
    expect(find.text('https://mail.example.com/m/123'), findsOneWidget);

    await tester.tap(find.byKey(const Key('capture_source_link')));
    await _settle(tester);
    expect(opener.opened, ['https://mail.example.com/m/123']);

    await close(tester);
  });

  testWidgets('a Capture with no link shows nothing extra', (tester) async {
    queueFixture('pushed_text_only');

    await openInbox(tester);

    expect(find.text('Buy milk'), findsOneWidget);
    expect(find.byKey(const Key('capture_source_link')), findsNothing);

    await close(tester);
  });

  testWidgets('a push Android gave no name for shows the package, never the '
      'name the sender typed', (tester) async {
    queueFixture('pushed_full');

    await openInbox(tester);

    expect(find.text('From com.example.mailwatcher'), findsOneWidget);
    expect(find.text('From Mail Watcher'), findsNothing);

    await close(tester);
  });

  testWidgets('nothing on the device can open it: an inline message, never a '
      'SnackBar', (tester) async {
    queueFixture('pushed_with_sender_label');
    opener.result = SourceLinkOpenResult.noApp;
    await openInbox(tester);

    await tester.tap(find.byKey(const Key('capture_source_link')));
    await _settle(tester);

    expect(find.text('Nothing on this device can open this link.'),
        findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);

    await close(tester);
  });

  testWidgets('a link Jeeves will not open says so inline', (tester) async {
    queueFixture('pushed_with_sender_label');
    opener.result = SourceLinkOpenResult.refused;
    await openInbox(tester);

    await tester.tap(find.byKey(const Key('capture_source_link')));
    await _settle(tester);

    expect(find.text('Jeeves does not open this kind of link.'),
        findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);

    await close(tester);
  });

  testWidgets('an Outcome clarified from a pushed Capture offers the same '
      'link and sender name', (tester) async {
    queueFixture('pushed_with_sender_label');
    await openInbox(tester);
    await close(tester);

    final outcomeId = await tester.runAsync(() =>
        DaoClarificationService(db).clarifyCaptureToOutcome(
          pushedId,
          to: RoutingKind.nextAction,
          userId: 'local',
          title: 'Reply to Priya about the lease',
          now: DateTime.utc(2026, 12, 5, 9),
        ));

    await openOutcome(tester, outcomeId!);

    expect(find.text('From Mail'), findsOneWidget);
    expect(find.text('https://mail.example.com/m/123'), findsOneWidget);

    // The row sits at the foot of the page, so bring it into view first.
    await tester.ensureVisible(find.byKey(const Key('capture_source_link')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('capture_source_link')));
    await _settle(tester);
    expect(opener.opened, ['https://mail.example.com/m/123']);

    await close(tester);
  });

  testWidgets('an Outcome merged from two linked Captures shows both rows',
      (tester) async {
    queueFixture('pushed_with_sender_label');
    await openInbox(tester);
    await close(tester);

    await db.captureDao.insertCapture(CapturesCompanion(
      id: const Value('second-push'),
      title: const Value('Reply to Priya about the rent'),
      captureSource: const Value('app_push'),
      sourcePackage: const Value('com.example.chat'),
      sourcePackageLabel: const Value('Chat'),
      sourceLink: const Value('https://chat.example.com/m/7'),
      userId: const Value('local'),
      createdAt: Value(DateTime.utc(2026, 12, 5, 8, 30)),
      updatedAt: Value(DateTime.utc(2026, 12, 5, 8, 30)),
    ));

    final outcomeId = await tester.runAsync(() =>
        DaoClarificationService(db).clarifyCaptureToOutcome(
          pushedId,
          to: RoutingKind.nextAction,
          userId: 'local',
          title: 'Reply to Priya',
          now: DateTime.utc(2026, 12, 5, 9),
        ));
    await tester.runAsync(() => db.captureDao.linkOutcome(
        'second-push', outcomeId!, 'local',
        at: DateTime.utc(2026, 12, 5, 9)));

    await openOutcome(tester, outcomeId!);

    expect(find.byKey(const Key('capture_source_link')), findsNWidgets(2));
    expect(find.text('From Mail'), findsOneWidget);
    expect(find.text('From Chat'), findsOneWidget);

    await close(tester);
  });

  testWidgets('an Outcome clarified from a Capture with no link shows no row',
      (tester) async {
    queueFixture('pushed_text_only');
    await openInbox(tester);
    await close(tester);

    final captureId =
        (await db.select(db.captures).getSingle()).id;
    final outcomeId = await tester.runAsync(() =>
        DaoClarificationService(db).clarifyCaptureToOutcome(
          captureId,
          to: RoutingKind.nextAction,
          userId: 'local',
          title: 'Buy milk',
          now: DateTime.utc(2026, 12, 5, 9),
        ));

    await openOutcome(tester, outcomeId!);

    expect(find.byKey(const Key('capture_source_link')), findsNothing);

    await close(tester);
  });

  testWidgets('a Capture that arrived before the verified sender was kept '
      'shows no sender name, and never the name the sender typed',
      (tester) async {
    // A Capture drained before this change: it carries the sender's own
    // claimed name and its link, and no package Android verified.
    await db.captureDao.insertCapture(CapturesCompanion(
      id: const Value('old-push'),
      title: const Value('Reply to Priya about the lease'),
      captureSource: const Value('app_push'),
      sourceAppName: const Value('Mail Watcher'),
      sourceLink: const Value('https://mail.example.com/m/999'),
      userId: const Value('local'),
      createdAt: Value(DateTime.utc(2026, 12, 5, 8)),
      updatedAt: Value(DateTime.utc(2026, 12, 5, 8)),
    ));

    await openInbox(tester);

    expect(find.text('Original item'), findsOneWidget);
    expect(find.text('From Mail Watcher'), findsNothing);
    // The link itself still opens.
    await tester.tap(find.byKey(const Key('capture_source_link')));
    await _settle(tester);
    expect(opener.opened, ['https://mail.example.com/m/999']);

    await close(tester);
  });
}
