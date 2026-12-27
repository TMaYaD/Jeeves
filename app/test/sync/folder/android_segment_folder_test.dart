import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/sync/folder/android_segment_folder.dart';
import 'package:jeeves/sync/folder/segment_folder.dart';
import 'package:jeeves/sync/folder/segment_folder_factory.dart';

/// The folder's Android client over a mocked `jeeves/folder` channel.
///
/// The channel's other half is Kotlin, and no CI job runs it, so what is pinned
/// is the Dart half of the contract: which operations are asked for, with which
/// arguments (the ones `FolderStoragePlugin.kt` reads), and what is made of the
/// answers.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('jeeves/folder');
  const tree = 'content://com.android.externalstorage.documents/tree/docs';

  final calls = <MethodCall>[];
  Object? answer;
  PlatformException? failure;

  setUp(() {
    calls.clear();
    answer = null;
    failure = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (failure != null) throw failure!;
      return answer;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('every call names the tree and a safe relative path', () async {
    final folder = AndroidSegmentFolder(tree);
    answer = <String>['b', 'a'];
    expect(await folder.listDirectories('ops'), ['a', 'b']);
    expect(await folder.listFiles('ops/a'), ['a', 'b']);
    expect(calls.map((c) => c.method), ['listDirectories', 'listFiles']);
    expect(calls.first.arguments, {'tree': tree, 'path': 'ops'});
    expect(calls.last.arguments, {'tree': tree, 'path': 'ops/a'});
    expect(() => folder.length('../x'), throwsArgumentError);
    expect(calls, hasLength(2));
  });

  test('length answers null for a document that is not there', () async {
    final folder = AndroidSegmentFolder(tree);
    expect(await folder.length('ops/a/000001.log'), isNull);
    answer = 12;
    expect(await folder.length('ops/a/000001.log'), 12);
  });

  test('length says when the provider reports no size, apart from missing and io errors', () async {
    final folder = AndroidSegmentFolder(tree);
    failure = PlatformException(code: 'size_unknown');
    await expectLater(
      folder.length('ops/a/000001.log'),
      throwsA(isA<FolderSizeUnknown>().having((e) => e.path, 'path', 'ops/a/000001.log')),
    );
    failure = PlatformException(code: 'io_error');
    await expectLater(folder.length('ops/a/000001.log'), throwsA(isA<PlatformException>()));
    failure = null;
    expect(await folder.length('ops/a/000001.log'), isNull);
  });

  test('read sends the offset and the limit, and an absent answer is empty', () async {
    final folder = AndroidSegmentFolder(tree);
    expect(await folder.read('f', offset: 7, maxBytes: 9), isEmpty);
    expect(calls.single.method, 'read');
    expect(calls.single.arguments, {'tree': tree, 'path': 'f', 'offset': 7, 'maxBytes': 9});
  });

  test('folder sync never allows a remembered document id', () async {
    final folder = AndroidSegmentFolder(tree);

    await folder.length('ops/a/000001.log');
    await folder.read('ops/a/000001.log', offset: 0, maxBytes: 8);

    expect(
      calls.map((call) => (call.arguments as Map).containsKey('allowRememberedId')),
      [false, false],
    );
  });

  test('append and createIfAbsent send the bytes', () async {
    final folder = AndroidSegmentFolder(tree);
    await folder.append('f', Uint8List.fromList([1, 2]));
    answer = true;
    expect(await folder.createIfAbsent('g', Uint8List.fromList([3])), isTrue);
    answer = null;
    expect(await folder.createIfAbsent('g', Uint8List.fromList([3])), isFalse);
    expect(calls.map((c) => c.method), ['append', 'createIfAbsent', 'createIfAbsent']);
    expect(calls.first.arguments, {
      'tree': tree,
      'path': 'f',
      'bytes': Uint8List.fromList([1, 2]),
    });
  });

  test('a content:// reference opens the Android folder, and the picker is the channel', () async {
    expect(openSegmentFolder(tree), isA<AndroidSegmentFolder>());
    answer = tree;
    expect(await pickAndroidSegmentFolder(), tree);
    expect(calls.single.method, 'pickFolder');
  });
}
