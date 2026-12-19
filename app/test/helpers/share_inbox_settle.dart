import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/capture/share_inbox.dart';
import 'package:path/path.dart' as p;

/// How long a queued file may take to leave the share queue.
///
/// Real time, because the drain does real file I/O and the folder watch
/// reports a new file when the operating system gets round to it.
const Duration shareInboxDrainBudget = Duration(seconds: 1);

bool _holdsQueuedFile(Directory filesDirectory) =>
    Directory(p.join(filesDirectory.path, shareInboxDirectoryName))
        .listSync()
        .any((entry) => entry.path.endsWith('.json'));

/// Whether a queued Capture is waiting in the share queue.
bool shareInboxHoldsQueuedFile(Directory filesDirectory) =>
    _holdsQueuedFile(filesDirectory);

/// Completes once the share queue under [filesDirectory] holds no queued
/// file, or the budget is spent. Call it in the real zone (`tester.runAsync`).
///
/// The drain deletes a file only after its Capture is committed, so an empty
/// queue means the write has landed. A file the drain leaves in place costs
/// the whole budget and no more.
Future<void> shareInboxDrained(Directory filesDirectory) async {
  final waited = Stopwatch()..start();
  while (_holdsQueuedFile(filesDirectory) &&
      waited.elapsed < shareInboxDrainBudget) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// Waits for the share queue to drain, then lets the frames that followed
/// land.
Future<void> settleShareInbox(
  WidgetTester tester,
  Directory filesDirectory,
) async {
  await tester.runAsync(() => shareInboxDrained(filesDirectory));
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}
