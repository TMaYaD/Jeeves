/// While folder sync's binding is being read, Settings offers neither of the
/// competing activations (the vault folder, signing in): one plugin at a time
/// (#914), and "not read yet" or "could not be read" is not "off".
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/auth/session_gate.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/folder_sync_provider.dart';
import 'package:jeeves/providers/nudge_clock_provider.dart';
import 'package:jeeves/providers/sync_stack_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/vault_sync_provider.dart';
import 'package:jeeves/screens/settings/settings_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/sync/folder/folder_platform.dart';
import 'package:jeeves/sync/folder/segment_folder.dart';
import 'package:jeeves/sync/folder_sync_controller.dart';
import 'package:jeeves/sync/sync_database.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helpers.dart';

class _Platform implements FolderPlatform {
  @override
  bool get isAvailable => true;

  @override
  Future<String?> pickFolder() async => null;

  @override
  SegmentFolder open(String location) => throw UnimplementedError();
}

class _EmptyVaultSetting implements VaultFolderSetting {
  @override
  Future<String?> read() async => null;

  @override
  Future<bool> save(String reference) async => true;

  @override
  Future<bool> clear() async => true;
}

const _vaultTile = Key('vault_folder_tile');
const _signInTile = Key('sign_in_to_sync_tile');
const _folderTile = Key('folder_sync_tile');

Future<void> _pump(
  WidgetTester tester,
  Future<bool> Function() readBinding, {
  bool hasEnrolled = false,
  FolderSyncRunState runState = FolderSyncRunState.running,
}) async {
  tester.view.physicalSize = const Size(1200, 6000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  sessionGateNotifier.value = SessionGate.signedOut;
  addTearDown(() => sessionGateNotifier.value = SessionGate.checking);

  final db = GtdDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final syncDb = SyncDatabase(NativeDatabase.memory());
  addTearDown(syncDb.close);
  if (hasEnrolled) {
    // What enrolment leaves behind, signed out or not: the pinned Root.
    await syncDb.into(syncDb.rootPins).insert(RootPinsCompanion.insert(
          workspaceId: 'workspace',
          userId: 'user',
          rootPk: Uint8List(32),
          highestEscrowVersionSeen: 1,
          pinnedAt: DateTime.utc(2026),
        ));
  }
  final container = ProviderContainer(
    overrides: [
      nudgeBoundaryTickProvider.overrideWithValue(0),
      databaseProvider.overrideWithValue(db),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      vaultFolderSettingProvider.overrideWithValue(_EmptyVaultSetting()),
      vaultFolderPickerAvailableProvider.overrideWithValue(true),
      folderPlatformProvider.overrideWithValue(_Platform()),
      syncDatabaseProvider.overrideWith((ref) async => syncDb),
      folderBindingActiveProvider.overrideWith((ref) => readBinding()),
      // Without this the tile of a folder that is on builds the real controller.
      folderSyncRunStateProvider.overrideWith((ref) => Stream.value(runState)),
    ],
  );
  addTearDown(container.dispose);
  await container.read(syncedPreferencesProvider.future);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: const MaterialApp(home: SettingsScreen()),
  ));
  await tester.pump();
  await tester.pump();
}

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a binding read still pending offers neither competing activation; '
      'an active result offers only folder management', (tester) async {
    final binding = Completer<bool>();
    await _pump(tester, () => binding.future);

    expect(find.byKey(_vaultTile), findsNothing);
    expect(find.byKey(_signInTile), findsNothing);
    expect(find.byKey(_folderTile), findsNothing);

    binding.complete(true);
    await tester.pumpAndSettle();

    expect(find.byKey(_vaultTile), findsNothing);
    expect(find.byKey(_signInTile), findsNothing);
    expect(find.byKey(_folderTile), findsOneWidget);
  });

  testWidgets('an inactive result restores the vault, sign-in and folder offers',
      (tester) async {
    final binding = Completer<bool>();
    await _pump(tester, () => binding.future);
    expect(find.byKey(_vaultTile), findsNothing);

    binding.complete(false);
    await tester.pumpAndSettle();

    expect(find.byKey(_vaultTile), findsOneWidget);
    expect(find.byKey(_signInTile), findsOneWidget);
    expect(find.byKey(_folderTile), findsOneWidget);
  });

  testWidgets('a device that has enrolled is not offered folder sync', (tester) async {
    await _pump(tester, () async => false, hasEnrolled: true);
    await tester.pumpAndSettle();

    expect(find.byKey(_folderTile), findsNothing);
    expect(find.byKey(_vaultTile), findsOneWidget);
    expect(find.byKey(_signInTile), findsOneWidget);
  });

  testWidgets('a folder that is on and failing needs attention', (tester) async {
    await _pump(tester, () async => true, runState: FolderSyncRunState.failing);
    await tester.pumpAndSettle();

    expect(find.byKey(_folderTile), findsOneWidget);
    expect(find.text('Folder sync needs attention'), findsOneWidget);
    expect(find.text('Jeeves cannot use the folder. Open this to choose it again.'),
        findsOneWidget);
    expect(find.text('Folder sync is on'), findsNothing);
  });

  testWidgets('a folder that is on and running says so', (tester) async {
    await _pump(tester, () async => true);
    await tester.pumpAndSettle();

    expect(find.text('Folder sync is on'), findsOneWidget);
    expect(find.text('Folder sync needs attention'), findsNothing);
  });

  testWidgets('a binding that cannot be read is not taken to be off', (tester) async {
    await _pump(tester, () async => throw StateError('unreadable'));
    await tester.pumpAndSettle();

    expect(find.byKey(_vaultTile), findsNothing);
    expect(find.byKey(_signInTile), findsNothing);
  });
}
