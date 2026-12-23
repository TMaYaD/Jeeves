/// The port to the phone's built-in model (issue #1433).
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/on_device_model.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('jeeves/on_device_model');

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  group('AndroidBuiltInModel', () {
    test('isReady is what the platform answers', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });

      expect(await const AndroidBuiltInModel().isReady(), isTrue);
      expect(calls.single.method, 'isReady');
    });

    test('generate hands the prompt over and returns the answer', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return 'Teeth cleaned and checked for the year';
      });

      expect(
        await const AndroidBuiltInModel().generate('Note: call dentist'),
        'Teeth cleaned and checked for the year',
      );
      expect(calls.single.method, 'generate');
      expect(calls.single.arguments, {'prompt': 'Note: call dentist'});
    });

    test('a platform error is not ready and no answer', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'model_unavailable');
      });

      const model = AndroidBuiltInModel();
      expect(await model.isReady(), isFalse);
      expect(await model.generate('Note: call dentist'), isNull);
    });

    test('no plugin at all is not ready and no answer', () async {
      const model = AndroidBuiltInModel();
      expect(await model.isReady(), isFalse);
      expect(await model.generate('Note: call dentist'), isNull);
    });

    test('a null platform answer is not ready and no answer', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => null);

      const model = AndroidBuiltInModel();
      expect(await model.isReady(), isFalse);
      expect(await model.generate('Note: call dentist'), isNull);
    });
  });

  group('NoOnDeviceModel', () {
    test('is never ready and never answers', () async {
      const model = NoOnDeviceModel();
      expect(await model.isReady(), isFalse);
      expect(await model.generate('Note: call dentist'), isNull);
    });
  });
}
