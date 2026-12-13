/// Journey: the first edit a user makes after the app has launched lands, and
/// reaches merge state.
///
/// The app's own start-up order (`main.dart`) waits for nothing: the sync
/// host opens, the store is read, and the user is already looking at the app.
/// So the first edit a user makes can be made while the launch is still under
/// way — before the host has attached its drainer to the store's capture, and
/// before the store's own background work is finished.
///
/// The edit has to survive that. It lands in the read model, and its change
/// has to reach merge state, which is what every other device and the op log
/// read. **Nothing in this test asks the host to drain.** The drain is the
/// host's own work — it happens after every commit, and again when the host
/// attaches — and a test that drained by hand would prove nothing about the
/// launch at all.
///
/// Two edits are made: the first while the host is still starting, and the
/// second once it is up. Both have to land and both have to reach merge
/// state, because the second is the ordinary case and the first is the one a
/// launch can still get wrong.
///
/// The stores are real files, over the same store profile the launch
/// measurement uses, so the launch under way is the one a device runs.
@TestOn('!browser')
library;

import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite_async/sqlite_async.dart' show SqliteDatabase;

import 'package:jeeves/database/domain_store.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/sync_stack_provider.dart';
import 'package:jeeves/providers/task_detail_provider.dart';
import 'package:jeeves/providers/tags_provider.dart' show labelTagTypeFoldProvider;
import 'package:jeeves/providers/time_context_provider.dart'
    show timeContextTagConversionProvider;
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/sync_database.dart';

import '../measurement/store_profile.dart';
import '../test_helpers.dart';

/// How many Outcomes the store holds.
///
/// Small enough to fit the suite's 60 s budget, big enough that the launch
/// has a store worth opening.
const int _outcomeCount = 40;

/// The Outcome the edits are made on.
const String _editedOutcomeId = 'outcome-3';

/// The title the first edit gives the Outcome.
const String _firstTitle = 'The first edit at launch';

/// The title the second edit gives the Outcome.
const String _secondTitle = 'The second edit at launch';

/// How long a wait may take in real time before it gives up.
///
/// The suite's budget is a minute per test and the seeding has taken part of
/// it, so the wait gives up well before that and says what it saw. Ten
/// seconds is many times what a drain of one change takes.
const Duration _waitDeadline = Duration(seconds: 10);

/// How often a wait looks at the store.
const Duration _waitStep = Duration(milliseconds: 20);

/// One launch of the app's own start-up wiring over the files in a directory.
class _Launch {
  _Launch(Directory directory) {
    container = ProviderContainer(
      overrides: [
        domainStoreProvider.overrideWith((ref) async {
          final opening = await openDomainStoreIn(directory.path);
          _domainFile = opening.database;
          return opening;
        }),
        syncDatabaseProvider.overrideWith((ref) async {
          return _sync = SyncDatabase(
            NativeDatabase(File(p.join(directory.path, 'jeeves_sync.sqlite'))),
          );
        }),
      ],
    );
  }

  late final ProviderContainer container;
  SqliteDatabase? _domainFile;
  SyncDatabase? _sync;
  bool _closed = false;

  /// The read model, as the launch's container sees it.
  GtdDatabase get domain => container.read(databaseProvider);

  /// Shut the container down and close both stores.
  ///
  /// The capture is detached first, so a write that commits while the stores
  /// are closing does not ask a host that is going away to drain.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    container.read(hostedDomainOpCaptureProvider).detach();
    await container.read(databaseProvider).close();
    await _sync?.close();
    await _domainFile?.close();
    container.dispose();
  }
}

/// Wait until the outbox is empty, without asking the host to drain.
///
/// The host drains the outbox on its own — after every commit, and again when
/// it attaches — so this waits for the outbox to empty rather than draining
/// it: a drain the test asked for would prove nothing about the launch.
///
/// The wait is bounded by the machine's clock and not by the test's, because
/// the stores are real files and the drain runs on the machine's event loop.
Future<void> _untilTheOutboxIsEmpty(
  GtdDatabase domain, {
  required String what,
}) async {
  final deadline = DateTime.now().add(_waitDeadline);
  while (true) {
    final row = await domain
        .customSelect('SELECT count(*) AS count FROM pending_changes')
        .getSingle();
    if (row.read<int>('count') == 0) return;
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting until $what');
    }
    await Future<void>.delayed(_waitStep);
  }
}

/// The title the read model holds for the edited Outcome.
Future<String> _titleInTheStore(GtdDatabase domain) async {
  final todo = await domain.todoDao.getTodo(_editedOutcomeId);
  if (todo == null) {
    fail('the edited Outcome is not in the read model');
  }
  return todo.title;
}

void main() {
  setUpAll(configureSqliteForTests);

  late Directory directory;

  setUp(() {
    // One store per launch, opened and closed over and over: drift's warning
    // about it is noise here.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    directory = Directory.systemTemp.createTempSync(
      'jeeves_first_edit_at_launch_',
    );
    addTearDown(() async {
      try {
        directory.deleteSync(recursive: true);
      } on FileSystemException {
        // best-effort
      }
    });
  });

  test('the first edit made while the launch is under way lands, and reaches '
      'merge state; so does the edit made after it', () async {
    await seedStoreProfile(directory, outcomeCount: _outcomeCount);

    final launch = _Launch(directory);
    addTearDown(launch.close);

    // **The app's own start-up order (`main.dart`).** The host, then the
    // store's own background work: the re-projection and the two one-off
    // conversions. None of it is awaited: the first frame comes at once and
    // the work runs behind it — which is the whole point here.
    final hostFuture = launch.container.read(syncHostProvider.future);
    final rebuildFuture =
        launch.container.read(domainStoreRebuildProvider.future);
    final conversionsFuture =
        launch.container.read(timeContextTagConversionProvider.future);
    final foldsFuture = launch.container.read(labelTagTypeFoldProvider.future);

    // **The first edit, made while the launch is still under way.** The
    // notifier is read before the edit, so nothing sits between the look and
    // the write.
    final firstEdit = launch.container
        .read(taskDetailNotifierProvider(_editedOutcomeId))
        .updateTitle(_firstTitle);

    // **It lands.** The write waits for the store's writer and for the
    // connection the store opens on its first query — and the store's schema
    // has not moved, so no migration stands in its way.
    expect(
      await firstEdit,
      isTrue,
      reason: 'the first edit lands in the read model',
    );

    // **And the launch did no re-projection.** The store's schema did not
    // move, so there is nothing to walk: the launch's own work is over, and
    // the edit did not wait for it.
    expect(
      await rebuildFuture,
      0,
      reason: 'an ordinary launch re-projects nothing',
    );

    expect(
      await _titleInTheStore(launch.domain),
      _firstTitle,
      reason: 'the read model holds the first edit',
    );

    // **And the change reached merge state, on the host's own.** The outbox
    // empties because the host drained it, not because the test did.
    await _untilTheOutboxIsEmpty(
      launch.domain,
      what: "the host drains the first edit's change out of the outbox",
    );
    final host = await hostFuture;
    expect(
      (await host.mergedEntity(todosCollection, _editedOutcomeId))
          .fields['title']
          ?.value,
      _firstTitle,
      reason: "merge state holds the first edit's title",
    );

    // **The second edit, made once the host is up.** This is the ordinary
    // case: the drainer is attached, and the drain happens after the commit.
    final secondEdit = launch.container
        .read(taskDetailNotifierProvider(_editedOutcomeId))
        .updateTitle(_secondTitle);
    expect(
      await secondEdit,
      isTrue,
      reason: 'the second edit lands in the read model',
    );
    expect(
      await _titleInTheStore(launch.domain),
      _secondTitle,
      reason: 'the read model holds the second edit',
    );
    await _untilTheOutboxIsEmpty(
      launch.domain,
      what: "the host drains the second edit's change out of the outbox",
    );
    expect(
      (await host.mergedEntity(todosCollection, _editedOutcomeId))
          .fields['title']
          ?.value,
      _secondTitle,
      reason: "merge state holds the second edit's title",
    );

    // The launch's own work is finished, so nothing is left running over a
    // store that is about to be closed.
    await rebuildFuture;
    await conversionsFuture;
    await foldsFuture;
    await host.ensureMergeStateSeeded();
  });
}
