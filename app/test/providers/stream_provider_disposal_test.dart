/// What disposing a container does to a `StreamProvider`'s subscription.
///
/// The Now journey test's cleanup leans on it, and so does the trap in
/// docs/TESTING.md: a disposed container cancels the subscription, so the
/// controller's `close()` future is complete at once. A controller whose
/// subscription is only paused — the last listener gone, the container still
/// alive — never completes it.
@TestOn('!browser')
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final _numbers = StreamProvider<int>((ref) => const Stream<int>.empty());

void main() {
  test('a disposed container cancels the subscription', () async {
    final events = <String>[];
    final controller = StreamController<int>(
      onListen: () => events.add('listen'),
      onPause: () => events.add('pause'),
      onResume: () => events.add('resume'),
      onCancel: () => events.add('cancel'),
    );
    final container = ProviderContainer(
      overrides: [_numbers.overrideWith((ref) => controller.stream)],
    );
    container.listen(_numbers, (_, _) {});
    expect(events, contains('listen'));

    container.dispose();

    // The disposal cancels the subscription: onCancel fires during the
    // dispose, and a cancelled single-subscription controller completes the
    // future its close() returns, so this await returns.
    expect(events.last, 'cancel');
    await controller.close();
  });

  test('a paused subscription never completes the close future', () async {
    final controller = StreamController<int>();
    final container = ProviderContainer(
      overrides: [_numbers.overrideWith((ref) => controller.stream)],
    );
    final subscription = container.listen(_numbers, (_, _) {});

    // The last listener goes: Riverpod pauses the stream rather than
    // cancelling it, so the controller's done event can never arrive and
    // awaiting the close would wait forever.
    subscription.close();

    var completed = false;
    unawaited(controller.close().then((_) => completed = true));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(completed, isFalse);
    container.dispose();
  });

  test('disposing the container cancels a paused subscription', () async {
    final events = <String>[];
    final controller = StreamController<int>(
      onListen: () => events.add('listen'),
      onPause: () => events.add('pause'),
      onCancel: () => events.add('cancel'),
    );
    final container = ProviderContainer(
      overrides: [_numbers.overrideWith((ref) => controller.stream)],
    );
    final subscription = container.listen(_numbers, (_, _) {});

    // The last listener goes, so the subscription is paused rather than
    // cancelled: on its own, that never completes the close future.
    subscription.close();
    expect(events, contains('pause'));

    // Disposing the container cancels the paused subscription, so the close
    // future completes at once. This is the state the Now journey test is in
    // when it unmounts the widget before disposing the container, and it is
    // why that test can await the close in the same runAsync block.
    container.dispose();
    expect(events.last, 'cancel');
    await controller.close();
  });
}
