/// The reminders Jeeves holds itself where the system cannot (issue #1467).
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/running_app_notification_schedule.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Noon, so that a few hours either way stay on the same day.
final _start = DateTime(2027, 3, 10, 12);

/// A schedule on a test clock, over a desktop that records what it is asked.
class _Harness {
  _Harness(this.async, {this.show}) {
    schedule = newSchedule();
  }

  final FakeAsync async;

  /// What showing a notification does, beyond recording it.
  final Future<void> Function(HeldNotification)? show;

  late RunningAppNotificationSchedule schedule;

  /// How far the wall clock ran ahead of the timers: the computer slept.
  Duration slept = Duration.zero;

  final calls = <String>[];

  DateTime get now => _start.add(async.elapsed + slept);

  RunningAppNotificationSchedule newSchedule() =>
      RunningAppNotificationSchedule(
        now: () => now,
        show: (notification) async {
          calls.add('show ${notification.id}');
          await show?.call(notification);
        },
        withdraw: (id) async => calls.add('withdraw $id'),
      );

  HeldNotification after(
    Duration delay, {
    int id = 1,
    String? payload = 'due:1',
  }) =>
      HeldNotification(
        id: id,
        title: 'Title $id',
        body: 'Body $id',
        payload: payload,
        fireAt: now.add(delay),
      );

  List<int> get pending => [for (final held in schedule.pending) held.id];
  List<int> get shown => [for (final held in schedule.shown) held.id];
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a notification is shown at its time and not before', () {
    fakeAsync((async) {
      final desktop = _Harness(async);
      desktop.schedule.schedule(desktop.after(const Duration(minutes: 5)));

      async.elapse(const Duration(minutes: 4, seconds: 59));
      expect(desktop.calls, isEmpty);
      expect(desktop.pending, [1]);
      expect(desktop.shown, isEmpty);

      async.elapse(const Duration(seconds: 1));
      expect(desktop.calls, ['show 1']);
      expect(desktop.pending, isEmpty);
      expect(desktop.shown, [1]);
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('two due together are shown in the order of their times', () {
    fakeAsync((async) {
      final desktop = _Harness(async);
      desktop.schedule
          .schedule(desktop.after(const Duration(seconds: 20), id: 2));
      desktop.schedule
          .schedule(desktop.after(const Duration(seconds: 10), id: 1));
      desktop.slept = const Duration(minutes: 1);

      async.elapse(const Duration(seconds: 30));

      expect(desktop.calls, ['show 1', 'show 2']);
    });
  });

  test('a time that is not in the future is refused', () {
    fakeAsync((async) {
      final desktop = _Harness(async);
      expect(
        () => desktop.schedule.schedule(desktop.after(Duration.zero)),
        throwsArgumentError,
      );
      expect(desktop.pending, isEmpty);
    });
  });

  test('a cancelled notification is never shown', () {
    fakeAsync((async) {
      final desktop = _Harness(async);
      desktop.schedule.schedule(desktop.after(const Duration(minutes: 1)));
      desktop.schedule.cancel(1);

      async.elapse(const Duration(hours: 1));

      expect(desktop.calls, isEmpty);
      expect(desktop.pending, isEmpty);
    });
  });

  test('one cancelled while it is being shown is withdrawn afterwards', () {
    fakeAsync((async) {
      final showing = Completer<void>();
      final desktop = _Harness(async, show: (_) => showing.future);
      desktop.schedule.schedule(desktop.after(const Duration(minutes: 1)));
      async.elapse(const Duration(minutes: 1));

      desktop.schedule.cancel(1);
      expect(desktop.shown, isEmpty);
      async.flushMicrotasks();
      expect(desktop.calls, ['show 1']);

      showing.complete();
      async.flushMicrotasks();
      expect(desktop.calls, ['show 1', 'withdraw 1']);
    });
  });

  test('scheduling a shown id again keeps it shown until a cancel', () {
    fakeAsync((async) {
      final desktop = _Harness(async);
      desktop.schedule.schedule(desktop.after(const Duration(minutes: 1)));
      async.elapse(const Duration(minutes: 1));

      desktop.schedule.schedule(desktop.after(const Duration(minutes: 10)));
      expect(desktop.pending, [1]);
      expect(desktop.shown, [1]);

      desktop.schedule.cancel(1);
      async.flushMicrotasks();
      expect(desktop.pending, isEmpty);
      expect(desktop.shown, isEmpty);
      expect(desktop.calls, ['show 1', 'withdraw 1']);
    });
  });

  test('cancelling everything empties both lists', () {
    fakeAsync((async) {
      final desktop = _Harness(async);
      desktop.schedule
          .schedule(desktop.after(const Duration(minutes: 1), id: 1));
      desktop.schedule.schedule(desktop.after(const Duration(hours: 1), id: 2));
      async.elapse(const Duration(minutes: 1));

      desktop.schedule.cancelAll();
      async.elapse(const Duration(hours: 2));

      expect(desktop.pending, isEmpty);
      expect(desktop.shown, isEmpty);
      expect(desktop.calls, ['show 1', 'withdraw 1']);
    });
  });

  test('after a sleep, a reminder due today is shown within 30 seconds', () {
    fakeAsync((async) {
      final desktop = _Harness(async);
      desktop.schedule.schedule(desktop.after(const Duration(hours: 1)));
      desktop.slept = const Duration(hours: 3);

      async.elapse(const Duration(seconds: 30));

      expect(desktop.calls, ['show 1']);
    });
  });

  test('after a sleep, a reminder from an earlier day is dropped', () {
    fakeAsync((async) {
      final desktop = _Harness(async);
      desktop.schedule.schedule(desktop.after(const Duration(hours: 1)));
      desktop.slept = const Duration(days: 1);

      async.elapse(const Duration(seconds: 30));

      expect(desktop.calls, isEmpty);
      expect(desktop.pending, isEmpty);
      expect(desktop.shown, isEmpty);
    });
  });

  test('a desktop that fails or never answers does not stop the next', () {
    fakeAsync((async) {
      final desktop = _Harness(
        async,
        show: (notification) => switch (notification.id) {
          1 => Future.error(StateError('refused')),
          2 => Completer<void>().future,
          _ => Future.value(),
        },
      );
      for (final id in [1, 2, 3]) {
        desktop.schedule
            .schedule(desktop.after(Duration(seconds: id), id: id));
      }

      async.elapse(const Duration(seconds: 14));

      expect(desktop.calls, ['show 1', 'show 2', 'show 3']);
    });
  });

  test('a Sprint alert survives a restart', () {
    fakeAsync((async) {
      final desktop = _Harness(async);
      desktop.schedule.schedule(desktop.after(const Duration(minutes: 25),
          id: 2, payload: 'focus'));
      desktop.schedule.schedule(desktop.after(const Duration(minutes: 25)));
      async.flushMicrotasks();

      final restarted = desktop.newSchedule();
      restarted.restore();
      async.flushMicrotasks();

      final alert = restarted.pending.single;
      expect(alert.id, 2);
      expect(alert.title, 'Title 2');
      expect(alert.body, 'Body 2');
      expect(alert.payload, 'focus');
      expect(alert.fireAt, _start.add(const Duration(minutes: 25)));
    });
  });

  test('the sound of a saved alert survives a restart', () {
    fakeAsync((async) {
      final desktop = _Harness(async);
      desktop.schedule.schedule(HeldNotification(
        id: 3,
        title: 'Break over',
        body: 'Back to it',
        payload: 'focus',
        fireAt: desktop.now.add(const Duration(minutes: 5)),
        soundName: 'complete',
      ));
      async.flushMicrotasks();

      final restarted = desktop.newSchedule();
      restarted.restore();
      async.flushMicrotasks();

      expect(restarted.pending.single.soundName, 'complete');
    });
  });

  test('a saved alert that is past or cancelled is not restored', () {
    fakeAsync((async) {
      final desktop = _Harness(async);
      desktop.schedule.schedule(desktop.after(const Duration(minutes: 5),
          id: 2, payload: 'focus'));
      desktop.schedule.schedule(desktop.after(const Duration(hours: 1),
          id: 3, payload: 'focus'));
      desktop.schedule.cancel(3);
      async.flushMicrotasks();
      desktop.slept = const Duration(minutes: 10);

      final restarted = desktop.newSchedule();
      restarted.restore();
      async.flushMicrotasks();

      expect(restarted.pending, isEmpty);
    });
  });

  test('a saved alert that cannot be read is dropped', () async {
    SharedPreferences.setMockInitialValues({'linux_focus_alerts': '[{"id":'});
    final schedule = RunningAppNotificationSchedule(
      show: (_) async {},
      withdraw: (_) async {},
    );

    await schedule.restore();

    expect(schedule.pending, isEmpty);
  });

  test('one the desktop closed is no longer shown', () {
    fakeAsync((async) {
      final desktop = _Harness(async);
      final first = desktop.after(const Duration(seconds: 1));
      desktop.schedule.schedule(first);
      async.elapse(const Duration(seconds: 1));
      desktop.schedule.closed(first);
      expect(desktop.shown, isEmpty);

      // A late word about the first does not take the one that has its id now.
      desktop.schedule.schedule(desktop.after(const Duration(seconds: 1)));
      async.elapse(const Duration(seconds: 1));
      desktop.schedule.closed(first);
      expect(desktop.shown, [1]);
    });
  });
}
