/// The suggestion state for one Capture's Outcome title (issue #1433).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/outcome_suggestion_provider.dart';
import 'package:jeeves/services/on_device_model.dart';

import '../helpers/fake_on_device_model.dart';

const OutcomeSuggestionKey _dentist = (
  captureId: 'c1',
  title: 'call dentist',
  notes: null,
);
const OutcomeSuggestionKey _passport = (
  captureId: 'c2',
  title: 'passport',
  notes: null,
);

void main() {
  late FakeOnDeviceModel model;
  late ProviderContainer container;

  setUp(() {
    model = FakeOnDeviceModel(answer: 'Teeth cleaned and checked for the year');
    container = ProviderContainer(
      overrides: [onDeviceModelProvider.overrideWithValue(model)],
    );
    addTearDown(container.dispose);
  });

  Future<void> start(
    OutcomeSuggestionKey key, {
    bool draftUntouched = true,
  }) => container.read(outcomeSuggestionProvider(key).notifier).start(
    draftUntouched: draftUntouched,
  );

  OutcomeSuggestionState stateOf(OutcomeSuggestionKey key) =>
      container.read(outcomeSuggestionProvider(key));

  group('onDeviceModelProvider', () {
    test('off Android there is no model', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final plain = ProviderContainer();
      addTearDown(plain.dispose);

      expect(plain.read(onDeviceModelProvider), isA<NoOnDeviceModel>());
    });

    test('on Android the built-in model is used', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final plain = ProviderContainer();
      addTearDown(plain.dispose);

      expect(plain.read(onDeviceModelProvider), isA<AndroidBuiltInModel>());
    });
  });

  group('start', () {
    test('a phone without the model is never asked', () async {
      model.ready = false;

      await start(_dentist);

      expect(stateOf(_dentist).phase, OutcomeSuggestionPhase.none);
      expect(model.prompts, isEmpty);
    });

    test('a ready model is asked once and its cleaned answer is offered',
        () async {
      await start(_dentist);

      expect(stateOf(_dentist).phase, OutcomeSuggestionPhase.offered);
      expect(
        stateOf(_dentist).text,
        'Teeth cleaned and checked for the year',
      );
      expect(model.prompts, hasLength(1));
      expect(model.prompts.single, contains('Note: call dentist'));
    });

    test('the Capture notes are in the prompt', () async {
      await start((captureId: 'c3', title: 'call dentist', notes: 'the crown'));

      expect(model.prompts.single, contains('Details: the crown'));
    });

    test('the model is thinking while it answers', () async {
      final hold = Completer<void>();
      model.holdAnswer = hold;

      final running = start(_dentist);
      await pumpEventQueue();
      expect(stateOf(_dentist).phase, OutcomeSuggestionPhase.thinking);

      hold.complete();
      await running;
      expect(stateOf(_dentist).phase, OutcomeSuggestionPhase.offered);
    });

    test('no answer leaves no suggestion', () async {
      model.answer = null;

      await start(_dentist);

      expect(stateOf(_dentist).phase, OutcomeSuggestionPhase.none);
      expect(stateOf(_dentist).text, isNull);
    });

    test('an unusable answer leaves no suggestion', () async {
      model.answer = 'Call dentist';

      await start(_dentist);

      expect(stateOf(_dentist).phase, OutcomeSuggestionPhase.none);
    });

    test('the answer is cleaned before it is offered', () async {
      model.answer = '  Result: "Roof leak fixed."  \nResult: another';

      await start(_dentist);

      expect(stateOf(_dentist).text, 'Roof leak fixed');
    });

    test('two starts while the first waits make one request', () async {
      final hold = Completer<void>();
      model.holdAnswer = hold;

      final first = start(_dentist);
      final second = start(_dentist);
      await pumpEventQueue();
      hold.complete();
      await Future.wait([first, second]);

      expect(model.prompts, hasLength(1));
      expect(stateOf(_dentist).phase, OutcomeSuggestionPhase.offered);
    });

    test('a failure can be retried', () async {
      model.answer = null;
      await start(_dentist);
      expect(stateOf(_dentist).phase, OutcomeSuggestionPhase.none);

      model.answer = 'Passport renewed';
      await start(_dentist);

      expect(stateOf(_dentist).phase, OutcomeSuggestionPhase.offered);
      expect(stateOf(_dentist).text, 'Passport renewed');
      expect(model.prompts, hasLength(2));
    });

    test('an offered suggestion is not asked for again', () async {
      await start(_dentist);

      await start(_dentist);

      expect(model.prompts, hasLength(1));
      expect(stateOf(_dentist).phase, OutcomeSuggestionPhase.offered);
    });

    test('a dismissed suggestion never comes back', () async {
      await start(_dentist);
      container.read(outcomeSuggestionProvider(_dentist).notifier).dismiss();

      await start(_dentist);

      expect(stateOf(_dentist).phase, OutcomeSuggestionPhase.dismissed);
      expect(model.prompts, hasLength(1));
    });

    test('an accepted suggestion stays away while the draft is kept',
        () async {
      await start(_dentist);
      container.read(outcomeSuggestionProvider(_dentist).notifier).accept();

      await start(_dentist, draftUntouched: false);

      expect(stateOf(_dentist).phase, OutcomeSuggestionPhase.accepted);
      expect(model.prompts, hasLength(1));
    });

    test('an accepted suggestion comes back when the draft was lost',
        () async {
      await start(_dentist);
      container.read(outcomeSuggestionProvider(_dentist).notifier).accept();

      await start(_dentist);

      expect(stateOf(_dentist).phase, OutcomeSuggestionPhase.offered);
      expect(
        stateOf(_dentist).text,
        'Teeth cleaned and checked for the year',
      );
      expect(model.prompts, hasLength(1), reason: 'the model is not asked again');
    });

    test('changed Capture text makes a new request', () async {
      model.answer = 'Passport renewed';
      await start(_dentist);

      await start(_passport);

      expect(model.prompts, hasLength(2));
      expect(stateOf(_dentist).text, 'Passport renewed');
      expect(stateOf(_passport).text, 'Passport renewed');
      expect(model.prompts.last, contains('Note: passport'));
    });
  });

  group('accept and dismiss', () {
    test('accept keeps the text', () async {
      await start(_dentist);

      container.read(outcomeSuggestionProvider(_dentist).notifier).accept();

      expect(stateOf(_dentist).phase, OutcomeSuggestionPhase.accepted);
      expect(
        stateOf(_dentist).text,
        'Teeth cleaned and checked for the year',
      );
    });

    test('dismiss keeps no text', () async {
      await start(_dentist);

      container.read(outcomeSuggestionProvider(_dentist).notifier).dismiss();

      expect(stateOf(_dentist).phase, OutcomeSuggestionPhase.dismissed);
      expect(stateOf(_dentist).text, isNull);
    });
  });
}
