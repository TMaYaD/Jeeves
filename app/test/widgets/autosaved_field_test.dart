/// Unit tests for [AutosavedField] — the holder that keeps what a clarify card
/// *shows* apart from what local storage *holds*, so a save that fails can put
/// the stored value back (#1259).
///
/// Plain `test`, no widgets: the class has no Flutter import, and a
/// [Completer] per write is what makes "the write has not finished yet" a state
/// a test can stand in.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/widgets/autosaved_field.dart';

void main() {
  group('AutosavedField', () {
    test('a pick shows before the write finishes, and a later adopted value '
        'shows once it has landed', () async {
      final field = AutosavedField<String>();
      field.seed('high');
      final write = Completer<bool>();

      final saving = field.save('low', () => write.future);
      expect(field.shown, 'low',
          reason: 'the pick must show at once, without waiting for the write');

      write.complete(true);
      await saving;

      expect(field.adopt('medium'), isTrue,
          reason: 'no save is in flight, so an incoming value may be shown');
      expect(field.shown, 'medium');
    });

    test('a failed write puts the stored value back and throws', () async {
      final field = AutosavedField<String>();
      field.seed('high');

      await expectLater(
        field.save('low', () async => throw StateError('unwritable')),
        throwsStateError,
      );

      expect(field.shown, 'high',
          reason: 'the card must show what is stored, not what was picked');
    });

    test('a value adopted during a save is not shown yet, and is the one shown '
        'if that save then fails', () async {
      final field = AutosavedField<String>();
      field.seed('high');
      final write = Completer<bool>();

      final saving = field.save('low', () => write.future);
      expect(field.adopt('medium'), isFalse,
          reason: 'a save is in flight, so the pick stays on screen');
      expect(field.shown, 'low');

      write.completeError(StateError('unwritable'));
      await expectLater(saving, throwsStateError);

      expect(field.shown, 'medium',
          reason: 'storage answered with the newer value, so that is what the '
              'card returns to');
    });

    test('two overlapping saves, the first fails and the second lands: the '
        'first neither throws nor takes the second value away', () async {
      final field = AutosavedField<String>();
      field.seed('high');
      final firstWrite = Completer<bool>();
      final secondWrite = Completer<bool>();

      final first = field.save('low', () => firstWrite.future);
      final second = field.save('medium', () => secondWrite.future);

      firstWrite.completeError(StateError('unwritable'));
      await first;

      secondWrite.complete(true);
      await second;

      expect(field.shown, 'medium',
          reason: 'the later pick landed, so the earlier failure must not put '
              'anything back');
    });

    test('two overlapping saves, the first lands and the second fails: the '
        'first value shows and the second call throws', () async {
      final field = AutosavedField<String>();
      field.seed('high');
      final firstWrite = Completer<bool>();
      final secondWrite = Completer<bool>();

      final first = field.save('low', () => firstWrite.future);
      final second = field.save('medium', () => secondWrite.future);

      firstWrite.complete(true);
      await first;

      secondWrite.completeError(StateError('unwritable'));
      await expectLater(second, throwsStateError);

      expect(field.shown, 'low',
          reason: 'the first pick is what storage holds');
    });

    test('a write that reports the subject is gone does not throw, and the '
        'next adopted value shows', () async {
      final field = AutosavedField<String>();
      field.seed('high');

      await field.save('low', () async => false);

      expect(field.shown, 'low',
          reason: 'a deleted Outcome is not a failed save — nothing is put '
              'back and nothing is reported');
      expect(field.adopt('medium'), isTrue);
      expect(field.shown, 'medium');
    });
  });
}
