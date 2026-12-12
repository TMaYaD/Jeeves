import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/capture/share_inbox_queue_watch.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory filesDirectory;

  setUp(() async {
    filesDirectory = await Directory.systemTemp.createTemp('queue_watch');
  });

  tearDown(() async {
    await filesDirectory.delete(recursive: true);
  });

  Directory inbox() => Directory(p.join(filesDirectory.path, 'share_inbox'));

  test('a watch disposed while the folder is being checked never subscribes',
      () async {
    final queued = <String>[];
    final watch = ShareInboxQueueWatch(onQueuedFile: queued.add);

    // The owner goes away while `start` is still waiting for the folder.
    final start = watch.start(inbox());
    watch.dispose();
    await start;

    expect(watch.isWatching, isFalse);

    // A file that lands afterwards is not reported: the watch is gone.
    final file = File(p.join(inbox().path, 'push-a.json'))
      ..writeAsStringSync('{}');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(queued, isEmpty);
    expect(file.existsSync(), isTrue);
  });

  test('a queued file is reported, a .tmp file is not', () async {
    final queued = <String>[];
    final watch = ShareInboxQueueWatch(onQueuedFile: queued.add);
    await watch.start(inbox());

    File(p.join(inbox().path, 'push-a.tmp')).writeAsStringSync('{}');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(queued, isEmpty);

    final tmp = File(p.join(inbox().path, 'push-a.tmp'));
    final queued2 = File(p.join(inbox().path, 'push-a.json'));
    tmp.renameSync(queued2.path);
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(queued, hasLength(1));
    expect(queued.single, endsWith('push-a.json'));

    watch.dispose();
    expect(watch.isWatching, isFalse);
  });
}
