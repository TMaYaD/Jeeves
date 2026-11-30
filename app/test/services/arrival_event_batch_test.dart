/// The arrival event, handled one Place at a time (issue #1092).
///
/// The OS can wake Jeeves for several Places at once. A Place that fails
/// must not silence the ones beside it.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/arrival_event_batch.dart';

void main() {
  test('a Place that fails does not stop the ones beside it', () async {
    final handled = <String>[];
    await expectLater(
      handleEachItem(['alpha', 'bravo', 'charlie'], (place) async {
        handled.add(place);
        if (place == 'alpha') throw StateError('the notification failed');
      }),
      throwsStateError,
    );
    expect(handled, ['alpha', 'bravo', 'charlie']);
  });

  test('the first failure is the one reported', () async {
    Object? reported;
    try {
      await handleEachItem(['alpha', 'bravo'], (place) async {
        throw StateError('failed on $place');
      });
    } on Object catch (error) {
      reported = error;
    }
    expect(reported, isStateError);
    expect(reported.toString(), contains('failed on alpha'));
  });

  test('nothing failing means nothing raised', () async {
    var handled = 0;
    await handleEachItem(['alpha', 'bravo'], (place) async {
      handled++;
    });
    expect(handled, 2);
  });
}
