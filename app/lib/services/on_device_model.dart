/// The port to the phone's own built-in model (issue #1433).
///
/// The platform side only turns a prompt into text: the prompt, the clean-up
/// and the screens are shared Dart, so the later stories for other platforms
/// add a new [OnDeviceModel] and nothing else on the clarify surface.
library;

import 'package:flutter/services.dart';

/// A model that runs on the device itself.
abstract class OnDeviceModel {
  /// Whether the model can answer now. Never throws, never starts a download.
  Future<bool> isReady();

  /// The model's answer, or null when it gave none in time. Never throws.
  Future<String?> generate(String prompt);
}

/// Android's built-in model, through a platform channel.
class AndroidBuiltInModel implements OnDeviceModel {
  const AndroidBuiltInModel();

  static const MethodChannel _channel = MethodChannel('jeeves/on_device_model');

  @override
  Future<bool> isReady() async {
    try {
      return await _channel.invokeMethod<bool>('isReady') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<String?> generate(String prompt) async {
    try {
      return await _channel.invokeMethod<String>('generate', {
        'prompt': prompt,
      });
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}

/// A device with no model to ask.
class NoOnDeviceModel implements OnDeviceModel {
  const NoOnDeviceModel();

  @override
  Future<bool> isReady() async => false;

  @override
  Future<String?> generate(String prompt) async => null;
}
