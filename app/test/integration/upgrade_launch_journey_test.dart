/// Journey: the two launches a user sees — the first one after an update, and
/// an ordinary one.
///
/// The first launch after an update does work the app does not do on an
/// ordinary launch: the read model's schema moved, so the store migrates and
/// the whole store is re-projected from merge state. That work runs behind the
/// first frame, and every write the user makes while it runs waits for the
/// store's writer.
///
/// So the two launches are covered here, over a real store on disk:
///
/// - **The upgrade launch.** The work is under way, the app has not waited
///   for it, and an edit the user makes while it runs lands in the store
///   before the walk ends.
/// - **The ordinary launch.** Nothing is re-projected, and the first write is
///   in the store without waiting.
///
/// The measurements behind the two are in `test/measurement/` (GitHub #1069);
/// this is the behaviour they rest on.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:jeeves/database/domain_store.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/sync_stack_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/sync/sync_database.dart';

import '../measurement/store_profile.dart';
import '../test_helpers.dart';

/// How many Outcomes the store holds. Small enough to fit the suite's 60 s
/// budget, big enough for the re-projection to take several chunks.
const int _outcomeCount = 120;

/// The Outcome the edit is made on.
const String _editedOutcomeId = 'outcome-0';

void main() {
  setUpAll(configureSqliteForTests);

  late Directory directory;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('jeeves_upgrade_launch_');
    addTearDown(() async {
      try {
        directory.deleteSync(recursive: true);
      } on FileSystemException {
        // best-effort
      }
    });
  });

  /// The app's own start-up wiring over the files in [directory].
  ProviderContainer launch() {
    final container = ProviderContainer(overrides: [
      domainStoreProvider.overrideWith((ref) async {
        return openDomainStoreIn(directory.path);
      }),
      syncDatabaseProvider.overrideWith((ref) async {
        return SyncDatabase(
          NativeDatabase(File(p.join(directory.path, 'jeeves_sync.sqlite'))),
        );
      }),
    ]);
    return container;
  }

  test('an upgrade launch re-projects the store behind the app, and an edit '
      'made while it runs lands before the walk ends', () async {
    await seedStoreProfile(directory, outcomeCount: _outcomeCount);
    await leaveDomainStoreOneVersionBehind(directory);

    final container = launch();
    addTearDown(() async {
      container.read(hostedDomainOpCaptureProvider).detach();
      container.dispose();
    });

    // The app's own start-up order (`main.dart`): the host, then the rebuild,
    // then the conversions. None of them is awaited — the first frame comes at
    // once and the work runs behind it.
    final host = container.read(syncHostProvider.future);
    final rebuild = container.read(domainStoreRebuildProvider.future);

    // **The app did not wait for the work.** The re-projection is still
    // loading, and the app is running.
    expect(container.read(domainStoreRebuildProvider),
        isA<AsyncLoading<int>>());

    // The edit the user makes while the walk is under way.
    var walkFinished = false;
    final walk = rebuild.whenComplete(() => walkFinished = true);
    final edit = container
        .read(taskDetailNotifierProvider(_editedOutcomeId))
        .updateTitle('Edited during the upgrade');

    // **It lands, and it lands before the walk ends.** The write waits for the
    // chunk in flight and no more.
    expect(await edit, isTrue);
    expect(walkFinished, isFalse,
        reason: 'the edit must land while the re-projection is still walking '
            'the store, not after it has let go of the writer at the very end');

    // The walk finishes, and it did the whole store: the merge state holds
    // every Outcome the device has.
    expect(await walk, greaterThan(_outcomeCount));
    await host;
  });

  test('an ordinary launch re-projects nothing, and the first write is in the '
      'store without waiting', () async {
    await seedStoreProfile(directory, outcomeCount: _outcomeCount);

    final container = launch();
    addTearDown(() async {
      container.read(hostedDomainOpCaptureProvider).detach();
      container.dispose();
    });

    // The app's own start-up order, as above.
    final rebuild = container.read(domainStoreRebuildProvider.future);
    await container.read(syncHostProvider.future);

    // **Nothing is re-projected**: the store is at this build's version and
    // its replay marker is there, so the gate stays shut.
    expect(await rebuild, 0);

    // **The first write is in the store.**
    expect(
      await container
          .read(taskDetailNotifierProvider(_editedOutcomeId))
          .updateTitle('Edited on an ordinary launch'),
      isTrue,
    );
  });
}
