/// The journey: the sync host refuses or cannot read a local change, the drawer's indicator
/// becomes tappable, and the screen behind it says the change did not sync.
///
/// The refusal is the one the real drain filed, and the real status and detail
/// providers read it. Only the store's live watch is substituted: it never
/// settles under a widget test (docs/TESTING.md), so it is replaced by the rows
/// read out of the store in `setUp`.
@TestOn('!browser')
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jeeves/providers/folder_sync_provider.dart';
import 'package:jeeves/providers/sync_health_detail_provider.dart';
import 'package:jeeves/providers/sync_status_provider.dart';
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/screens/sync_health/sync_health_copy.dart';
import 'package:jeeves/screens/sync_health/sync_health_screen.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/folder/folder_platform.dart';
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/change.dart';
import 'package:jeeves/sync/merge_strategy.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:jeeves/sync/sync_health_devices.dart';

import '../sync/host/host_harness.dart';
import '../test_helpers.dart';

Widget _app(List<QuarantineRow> refusals) {
  final router = GoRouter(
    initialLocation: '/inbox',
    routes: [
      GoRoute(
        path: '/inbox',
        builder: (_, _) => Scaffold(
          drawer: Drawer(
            child: Consumer(
              builder: (context, ref, _) =>
                  SyncIndicator(indication: ref.watch(syncStatusProvider).value),
            ),
          ),
          body: const SizedBox.shrink(),
        ),
      ),
      GoRoute(
        path: SyncHealthScreen.routePath,
        builder: (_, _) => const SyncHealthScreen(),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      outboxRefusalsProvider.overrideWith((_) => Stream.value(refusals)),
      syncHealthConditionDevicesProvider
          .overrideWith((_) async => const <String, ConditionDevice>{}),
      folderPlatformProvider
          .overrideWithValue(const UnavailableFolderPlatform()),
    ],
    child: MaterialApp.router(routerConfig: router),
  );
}

void main() {
  setUpAll(configureSqliteForTests);

  /// Start a host over an outbox holding [changeJson], and hand back a reader
  /// of the refusals its drain filed. The store is read in `setUp`, outside the
  /// widget test's fake time.
  List<QuarantineRow> Function() drained(String changeJson) {
    late HostDevice device;
    late List<QuarantineRow> refusals;

    setUp(() async {
      device = HostDevice.open('a');
      await device.domain.customStatement(
        'INSERT INTO pending_changes (change_id, change_json) VALUES (?, ?)',
        ['refused-change', changeJson],
      );
      await device.startHost();
      refusals = await device.sync.select(device.sync.quarantinedOps).get();
    });

    tearDown(() async => device.close());

    return () => refusals;
  }

  Future<void> expectSaidUnderThisDevice(
      WidgetTester tester, List<QuarantineRow> refusals) async {
    await tester.pumpWidget(_app(refusals));
    await tester.pumpAndSettle();
    tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
    await tester.pumpAndSettle();

    await tester.tap(find.byType(SyncIndicator));
    await tester.pumpAndSettle();

    expect(find.byType(SyncHealthScreen), findsOneWidget);
    expect(find.text('THIS DEVICE'), findsOneWidget);
    expect(find.text(syncHealthRefusedLocalChangeSentence), findsOneWidget);
    expect(find.text(syncHealthRejectRefusedItemLabel), findsNothing);
  }

  group('a change the merge refuses', () {
    // A preference value with no key. Capture runs the same guard, so it is put
    // in the outbox directly.
    final refusals = drained(jsonEncode(Change(
      collection: userPreferencesCollection,
      entityId: 'p1',
      fields: {
        preferenceValueField:
            ClockedValue('dark', Hlc(1700000000000, 1, 'b' * 32)),
      },
    ).toJson()));

    testWidgets('a refused local change is reachable from the drawer and said '
        'under this device',
        (tester) => expectSaidUnderThisDevice(tester, refusals()));
  });

  group('a change the host cannot read', () {
    final refusals = drained('{"collection":');

    testWidgets('an unreadable local change is reachable from the drawer and '
        'said under this device',
        (tester) => expectSaidUnderThisDevice(tester, refusals()));
  });
}
