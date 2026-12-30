/// The other device of the Mac's folder sync runs (issue #1662): no screen, no
/// server, only the folder it shares with the real app.
///
/// `infra/ci/macos-sync-check.sh` runs it beside the open app and names the
/// folder in `JEEVES_SYNC_FOLDER` and the run in `JEEVES_SYNC_RUN`. Each run is
/// a new device, so both directions are checked every time.
@Tags(['live-server'])
library;

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart' show CapturesCompanion;
import 'package:jeeves/providers/user_constants.dart';
import 'package:jeeves/sync/folder/op_log_folder_plugin.dart';

import '../sync/folder/folder_harness.dart';
import '../sync/host/host_harness.dart';
import 'app_journey.dart';

void main() {
  test('pairs with the app through the folder and trades a Capture', () async {
    final environment = Platform.environment;
    final folder = environment['JEEVES_SYNC_FOLDER'];
    if (folder == null) {
      markTestSkipped('needs the desktop app beside it');
      return;
    }
    final run = environment['JEEVES_SYNC_RUN']!;
    final captures = folderRunCaptures[run]!;

    // The real time: the app's changes would otherwise be too far ahead.
    final wall = WallClock(DateTime.now().millisecondsSinceEpoch);
    final device = await FolderDevice.open(
      'second-$run',
      Directory(folder),
      existing: HostDevice.open('second-$run', wall: wall),
    );
    addTearDown(device.close);
    addTearDown(() => device.host.detach(opLogFolderPluginId));

    final now = DateTime.now();
    await device.device.domain.captureDao.insertCapture(CapturesCompanion(
      title: Value(captures.fromOtherDevice),
      captureSource: const Value('manual'),
      userId: const Value(kLocalUserId),
      createdAt: Value(now),
      updatedAt: Value(now),
    ));
    await device.bind(label: 'Second device $run');
    for (final member in await device.setup.candidates(device.folderId)) {
      final key = member.signPublicKey;
      if (key != null) {
        await device.setup
            .pair(device.folderId, member.memberId, expectedSignPublicKey: key);
      }
    }
    await device.attach();
    await device.host.deliverAll();

    final waited = Stopwatch()..start();
    while (true) {
      wall.nowMs = DateTime.now().millisecondsSinceEpoch;
      await device.plugin!.scan();
      await device.host.deliverAll();
      final inbox = await device.device.domain.captureDao.watchInbox().first;
      if (inbox.any((capture) => capture.title == captures.fromApp)) break;
      if (waited.elapsed > const Duration(seconds: 60)) {
        fail('The Capture "${captures.fromApp}" never arrived; the Inbox holds '
            '${[for (final capture in inbox) capture.title]}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  });
}
