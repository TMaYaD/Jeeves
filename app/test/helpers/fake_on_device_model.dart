/// The recording stand-in for the phone's built-in model (issue #1433).
library;

import 'dart:async';

import 'package:jeeves/services/on_device_model.dart';

/// Answers what the test says, and remembers every prompt it was given.
class FakeOnDeviceModel implements OnDeviceModel {
  FakeOnDeviceModel({this.ready = true, this.answer});

  /// Whether the phone's model can answer now. False stands for a phone
  /// without the model, or one that has not fetched it yet.
  bool ready;

  /// The model's raw answer, or null for none.
  String? answer;

  /// Every prompt the model was asked, in order.
  final prompts = <String>[];

  /// When set, `generate` waits for it, which stands for a slow answer.
  Completer<void>? holdAnswer;

  @override
  Future<bool> isReady() async => ready;

  @override
  Future<String?> generate(String prompt) async {
    prompts.add(prompt);
    await holdAnswer?.future;
    return answer;
  }
}
