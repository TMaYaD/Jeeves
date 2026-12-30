@TestOn('!browser')
library;

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/services/windows_toasts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../helpers/fake_preferences_store.dart';

/// What the plugin reports on Windows: the text of whatever was pressed, as
/// both the payload and the action id.
NotificationResponse _pressed(String text) => NotificationResponse(
      notificationResponseType:
          NotificationResponseType.selectedNotificationAction,
      payload: text,
      actionId: text,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const payload = 'habit:abc|day=2026-12-29|at=1767000000000';
  const actionIds = [
    kNotificationActionOpen,
    kNotificationActionSnooze,
    kNotificationActionSkip,
    kShutdownNotificationActionOpen,
    kShutdownNotificationActionSnooze,
    kShutdownNotificationActionSkip,
    kPeriodicReviewActionOpen,
    kPeriodicReviewActionSnooze,
    kPeriodicReviewActionSkip,
    kNotificationActionHabitCheckIn,
    kNotificationActionHabitStartFocus,
  ];

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a button press gives back its action and its whole payload', () {
    for (final actionId in actionIds) {
      final decoded = decodeWindowsToastResponse(
          _pressed(windowsToastButtonArguments(actionId, payload)));

      expect(decoded.actionId, actionId);
      expect(decoded.payload, payload);
      expect(decoded.notificationResponseType,
          NotificationResponseType.selectedNotificationAction);
    }
  });

  test('a button that carries no payload gives back an empty one', () {
    final decoded = decodeWindowsToastResponse(
        _pressed(windowsToastButtonArguments(kNotificationActionOpen, '')));

    expect(decoded.actionId, kNotificationActionOpen);
    expect(decoded.payload, '');
  });

  test('anything else is a click on the toast itself', () {
    for (final text in [payload, 'focus', '']) {
      final decoded = decodeWindowsToastResponse(_pressed(text));

      expect(decoded.actionId, isNull);
      expect(decoded.payload, text);
      expect(decoded.notificationResponseType,
          NotificationResponseType.selectedNotification);
    }
  });

  test('the record of payloads outlives the app', () async {
    final record = WindowsToastPayloadRecord();
    await record.load();
    await record.put(1, 'one|two');
    await record.put(2, 'three');
    await record.put(3, 'four');
    await record.remove(2);

    // A restarted app reads what was stored, not this process's cache.
    await (await SharedPreferences.getInstance()).reload();
    final reopened = WindowsToastPayloadRecord();
    await reopened.load();

    expect(reopened.payloadOf(1), 'one|two');
    expect(reopened.payloadOf(2), isNull);
    expect(reopened.payloadOf(3), 'four');

    await reopened.keepOnly({3});
    expect(reopened.payloadOf(1), isNull);
    expect(reopened.payloadOf(3), 'four');

    await reopened.keepOnly({});
    await (await SharedPreferences.getInstance()).reload();
    final emptied = WindowsToastPayloadRecord();
    await emptied.load();
    expect(emptied.payloadOf(3), isNull);
  });

  test('a refused write changes nothing, and fails a new record', () async {
    final store = RefusingPreferencesStore(
        refusedKeySuffix: 'windows_toast_payloads')
      ..refusing = false;
    SharedPreferencesStorePlatform.instance = store;
    final record = WindowsToastPayloadRecord();
    await record.load();
    await record.put(1, 'kept');
    store.refusing = true;

    await expectLater(record.put(1, 'replaced'), throwsStateError);
    await expectLater(record.put(2, 'new'), throwsStateError);
    // Forgetting is not worth an error; the record just stays.
    await expectLater(record.remove(1), completes);
    await expectLater(record.keepOnly({}), completes);

    expect(record.payloadOf(1), 'kept');
    expect(record.payloadOf(2), isNull);
  });

  test('after a write that threw, the same record is written again', () async {
    final store = RefusingPreferencesStore(
        refusedKeySuffix: 'windows_toast_payloads')
      ..refusing = false;
    SharedPreferencesStorePlatform.instance = store;
    final record = WindowsToastPayloadRecord();
    await record.load();
    await record.put(1, 'kept');
    store
      ..refusing = true
      ..throwing = true;

    await expectLater(
        record.put(2, 'new'), throwsA(isA<PlatformException>()));
    await expectLater(record.remove(1), throwsA(isA<PlatformException>()));
    expect(record.payloadOf(1), 'kept');
    expect(record.payloadOf(2), isNull);

    store.refusing = false;
    await record.put(2, 'new');

    await (await SharedPreferences.getInstance()).reload();
    final reopened = WindowsToastPayloadRecord();
    await reopened.load();
    expect(reopened.payloadOf(1), 'kept');
    expect(reopened.payloadOf(2), 'new');
  });

  // The Windows preferences keep a failed write in memory, and the next write
  // of any other preference puts it in the file.
  for (final (description, throwing, failingWrites) in [
    ('a refused save', false, 1),
    ('a thrown save', true, 1),
    ('a refused save that cannot be undone on file', false, 2),
    ('a thrown save that cannot be undone on file', true, 2),
  ]) {
    for (final previous in [null, 'old']) {
      test('$description never reaches the file later, over $previous',
          () async {
        final store = CachedFilePreferencesStore()..throwing = throwing;
        SharedPreferencesStorePlatform.instance = store;
        SharedPreferences.resetStatic();
        final record = WindowsToastPayloadRecord();
        await record.load();
        await record.put(1, previous);

        store.failingWrites = failingWrites;
        // The first failure is the one reported.
        await expectLater(
            record.put(1, 'refused'),
            throwsA(
                throwing ? isA<PlatformException>() : isA<StateError>()));
        await (await SharedPreferences.getInstance())
            .setString('unrelated', 'value');

        SharedPreferencesStorePlatform.instance =
            InMemorySharedPreferencesStore.withData(store.file);
        SharedPreferences.resetStatic();
        final reopened = WindowsToastPayloadRecord();
        await reopened.load();

        expect(reopened.payloadOf(1), previous);
      });
    }
  }

  test('a record that cannot be read is empty', () async {
    for (final stored in <Object>[
      'not json',
      '[1]',
      '{"one":"a"}',
      '{"1":2}',
      7,
      true,
      ['a'],
    ]) {
      SharedPreferences.setMockInitialValues(
          {'windows_toast_payloads': stored});
      final record = WindowsToastPayloadRecord();

      await record.load();

      expect(record.payloadOf(1), isNull, reason: '$stored');
    }
  });

  test("the longest Ritual toast stays under Windows' size limit", () {
    final start = DateTime(2026, 12, 29);
    final ritualPayload = ritualNotificationPayload(
      RitualId.weeklyReview,
      edge: start,
      snoozeMinutes: 60,
      fireAt: start,
      coveredUntil: start.add(const Duration(days: 8)),
      outranked: [
        for (var day = 0; day < 16; day++)
          (
            start: start.add(Duration(hours: 12 * day)),
            end: start.add(Duration(hours: 12 * day + 1)),
          ),
      ],
    );

    final carried = ritualPayload.length +
        windowsToastButtonArguments(kPeriodicReviewActionOpen, '').length +
        windowsToastButtonArguments(kPeriodicReviewActionSnooze, ritualPayload)
            .length +
        windowsToastButtonArguments(kPeriodicReviewActionSkip, ritualPayload)
            .length;

    expect(carried, lessThan(4000));
  });
}
