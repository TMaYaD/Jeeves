import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/source_link_opener.dart';

const MethodChannel _channel = MethodChannel('jeeves/source_link');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;
  late Object? answer;

  setUp(() {
    calls = [];
    answer = 'opened';
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      final value = answer;
      if (value is PlatformException) throw value;
      return value;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('an allowed link is handed to the platform, which opens it', () async {
    expect(
      await const PlatformSourceLinkOpener()
          .open('https://mail.example.com/m/123'),
      SourceLinkOpenResult.opened,
    );
    expect(calls, hasLength(1));
    expect(calls.single.method, 'openSourceLink');
    expect(calls.single.arguments, {'link': 'https://mail.example.com/m/123'});
  });

  test('a refused link never reaches the platform', () async {
    expect(
      await const PlatformSourceLinkOpener().open('javascript:alert(1)'),
      SourceLinkOpenResult.refused,
    );
    expect(calls, isEmpty);
  });

  test('nothing on the device can open it', () async {
    answer = 'no_app';
    expect(
      await const PlatformSourceLinkOpener().open('slack://channel?id=1'),
      SourceLinkOpenResult.noApp,
    );
  });

  test('the platform refusing the link again is refused', () async {
    answer = 'refused';
    expect(
      await const PlatformSourceLinkOpener().open('slack://channel?id=1'),
      SourceLinkOpenResult.refused,
    );
  });

  test('an answer this build does not know is treated as no app', () async {
    answer = 'something else';
    expect(
      await const PlatformSourceLinkOpener().open('slack://channel?id=1'),
      SourceLinkOpenResult.noApp,
    );
  });

  test('a platform failure is treated as no app', () async {
    answer = PlatformException(code: 'error');
    expect(
      await const PlatformSourceLinkOpener().open('slack://channel?id=1'),
      SourceLinkOpenResult.noApp,
    );
  });
}
