/// #1530: a device missing an epoch key does not ask for its key wraps on every
/// pull. After a fetch that leaves a key missing it waits, 5 seconds doubling to
/// at most 5 minutes, and still asks at once when there is a reason to expect the
/// wrap: a newly applied rotation, or the first change refused at that epoch.
@TestOn('!browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/sync_rejection.dart';

import 'harness/reduced_state.dart';
import 'harness/sim_workspace.dart';

const String _collection = 'harness_docs';
const String _firstDocId = '44444444-4444-4444-8444-444444444444';
const String _secondDocId = '55555555-5555-4555-8555-555555555555';

/// A has rotated to epoch 2 and B's link withholds that epoch's wrap. B has not
/// pulled the rotation yet.
Future<SimWorkspace> _rotatedWithWrapWithheld() async {
  final workspace = await SimWorkspace.create();
  addTearDown(workspace.close);
  await workspace.a.enrolment.turnOnEncryption(passphrase: workspace.passphrase);
  await workspace.syncAll();
  workspace.b.link.withheldKeyWrapEpochs = {2};
  await workspace.a.enrolment
      .rotateWorkspaceKeys(passphrase: workspace.passphrase);
  workspace.b.link.keyWrapsFetchCount = 0;
  return workspace;
}

/// A writes one change at its current epoch and sends it.
Future<void> _writeOnA(SimWorkspace workspace, String entityId) async {
  await workspace.a.client.capture(
    collection: _collection,
    entityId: entityId,
    fields: {'title': 'written at epoch 2'},
  );
  await workspace.a.sync();
}

Future<int> _heldForKeyCount(SimWorkspace workspace) async =>
    (await workspace.b.client.quarantined(includeReleased: false))
        .where((row) => row.reason == SyncRejectionReason.missingEpochKey.code)
        .length;

Future<bool> _bHoldsKey(SimWorkspace workspace, int epoch) async =>
    await workspace.b.workspaceKeys.keyFor(workspace.workspaceId, epoch) != null;

void main() {
  test('pulls during the wait do not fetch again', () async {
    final workspace = await _rotatedWithWrapWithheld();
    final b = workspace.b;

    for (var pull = 0; pull < 4; pull++) {
      await b.client.pull();
    }

    expect(await b.client.epochFloor(), 2);
    expect(await _bHoldsKey(workspace, 2), isFalse);
    expect(b.link.keyWrapsFetchCount, 1);
  });

  test('the first change refused at an epoch fetches at once, later ones do not',
      () async {
    final workspace = await _rotatedWithWrapWithheld();
    final b = workspace.b;
    await b.client.pull();
    expect(b.link.keyWrapsFetchCount, 1);

    await _writeOnA(workspace, _firstDocId);
    await b.client.pull();
    expect(b.link.keyWrapsFetchCount, 2);

    await _writeOnA(workspace, _secondDocId);
    await b.client.pull();
    expect(b.link.keyWrapsFetchCount, 2);
    expect(await _heldForKeyCount(workspace), 2);
  });

  test('a wrap that arrives during the wait is picked up when the wait ends',
      () async {
    final workspace = await _rotatedWithWrapWithheld();
    final b = workspace.b;
    await b.client.pull();
    await _writeOnA(workspace, _firstDocId);
    await b.client.pull();
    expect(b.link.keyWrapsFetchCount, 2);

    b.link.withheldKeyWrapEpochs = {};
    workspace.clock.advance(4999);
    await b.client.pull();
    expect(b.link.keyWrapsFetchCount, 2);
    expect(await _heldForKeyCount(workspace), 1);

    workspace.clock.advance(1);
    await b.client.pull();
    expect(b.link.keyWrapsFetchCount, 3);
    expect(await _bHoldsKey(workspace, 2), isTrue);
    expect(await _heldForKeyCount(workspace), 0);
    expect(await canonicalReducedState(b.database),
        await canonicalReducedState(workspace.a.database));
  });

  test('the wait doubles up to five minutes', () async {
    final workspace = await _rotatedWithWrapWithheld();
    final b = workspace.b;
    await b.client.pull();
    var expectedFetchCount = 1;

    for (final waitSeconds in [5, 10, 20, 40, 80, 160, 300, 300]) {
      workspace.clock.advance(waitSeconds * 1000 - 1);
      await b.client.pull();
      expect(b.link.keyWrapsFetchCount, expectedFetchCount,
          reason: 'one millisecond before the $waitSeconds second wait ends');

      workspace.clock.advance(1);
      await b.client.pull();
      expectedFetchCount++;
      expect(b.link.keyWrapsFetchCount, expectedFetchCount,
          reason: 'at the end of the $waitSeconds second wait');
    }
  });

  test('a new rotation during a long wait fetches at once', () async {
    final workspace = await _rotatedWithWrapWithheld();
    final b = workspace.b;
    await b.client.pull();
    for (final waitSeconds in [5, 10, 20, 40, 80, 160]) {
      workspace.clock.advance(waitSeconds * 1000);
      await b.client.pull();
    }
    expect(b.link.keyWrapsFetchCount, 7);

    await workspace.a.enrolment
        .rotateWorkspaceKeys(passphrase: workspace.passphrase);
    await b.client.pull();

    expect(b.link.keyWrapsFetchCount, 8);
    expect(await _bHoldsKey(workspace, 3), isTrue);
  });

  test('a key that arrives another way releases held changes without a fetch',
      () async {
    final workspace = await _rotatedWithWrapWithheld();
    final b = workspace.b;
    await b.client.pull();
    await _writeOnA(workspace, _firstDocId);
    await b.client.pull();
    expect(await _heldForKeyCount(workspace), 1);

    final epochKey =
        await workspace.a.workspaceKeys.keyFor(workspace.workspaceId, 2);
    await b.workspaceKeys.remember(workspace.workspaceId, 2, epochKey!);
    await b.client.pull();

    expect(b.link.keyWrapsFetchCount, 2);
    expect(await _heldForKeyCount(workspace), 0);
    expect(await canonicalReducedState(b.database),
        await canonicalReducedState(workspace.a.database));
  });
}
