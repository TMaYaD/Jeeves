/// The device-local record of the switched-on Places (issue #1092).
///
/// The record is what the arrival switch shows, so it has to be the record
/// the phone keeps. A write the phone refuses puts the record back, and the
/// next write starts from the record the phone last accepted — never from
/// one the phone refused.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:jeeves/providers/arrival_notification_settings.dart';

import '../helpers/fake_preferences_store.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  /// The ids the phone keeps.
  Future<List<String>> storedIds() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(arrivalNotificationPlaceIdsKey) ?? const [];
  }

  test('two writes the phone refuses leave the record as it was', () async {
    final store = RefusingPreferencesStore(
      refusedKeySuffix: arrivalNotificationPlaceIdsKey,
    );
    SharedPreferencesStorePlatform.instance = store;

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(arrivalPlaceIdsProvider.notifier);

    // Two changes arrive together, and the phone refuses both.
    final first = notifier.turnOn('place-a');
    final second = notifier.turnOn('place-b');
    await expectLater(first, throwsA(isA<ArrivalPreferenceWriteFailed>()));
    await expectLater(second, throwsA(isA<ArrivalPreferenceWriteFailed>()));

    // The record is the one the phone last accepted: nothing.
    expect(container.read(arrivalPlaceIdsProvider).asData?.value, isEmpty);
  });

  test('a later write does not bring back an id the phone refused', () async {
    final store = RefusingPreferencesStore(
      refusedKeySuffix: arrivalNotificationPlaceIdsKey,
    );
    SharedPreferencesStorePlatform.instance = store;

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(arrivalPlaceIdsProvider.notifier);

    final first = notifier.turnOn('place-a');
    final second = notifier.turnOn('place-b');
    await expectLater(first, throwsA(isA<ArrivalPreferenceWriteFailed>()));
    await expectLater(second, throwsA(isA<ArrivalPreferenceWriteFailed>()));

    // The phone takes the next write.
    store.refusing = false;
    await notifier.turnOn('place-c');

    // The id the phone refused is not in what it keeps now.
    expect(await storedIds(), ['place-c']);
  });

  test('a Place the phone would not forget is left out of the next write',
      () async {
    final store = RefusingPreferencesStore(
      refusedKeySuffix: arrivalNotificationPlaceIdsKey,
    );
    SharedPreferencesStorePlatform.instance = store;

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(arrivalPlaceIdsProvider.notifier);

    store.refusing = false;
    await notifier.turnOn('place-a');
    store.refusing = true;
    await expectLater(
      notifier.forget('place-a'),
      throwsA(isA<ArrivalPreferenceWriteFailed>()),
    );

    // The phone takes the next write: the id of the Place that is gone is
    // left out of it.
    store.refusing = false;
    await notifier.turnOn('place-b');

    expect(await storedIds(), ['place-b']);
  });

  test('a write the phone throws leaves the record as it was', () async {
    final store = RefusingPreferencesStore(
      refusedKeySuffix: arrivalNotificationPlaceIdsKey,
    )..throwing = true;
    SharedPreferencesStorePlatform.instance = store;

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(arrivalPlaceIdsProvider.notifier);

    // The phone's storage fails outright rather than saying no. The editor
    // waits for the write itself, so the test does the same, and the failure
    // is the one the editor knows how to show.
    Object? caught;
    try {
      await notifier.turnOn('place-a');
    } catch (error) {
      caught = error;
    }
    expect(caught, isA<ArrivalPreferenceWriteFailed>());

    // The record is the one the phone last accepted: nothing.
    expect(container.read(arrivalPlaceIdsProvider).asData?.value, isEmpty);

    // The phone takes the next write, and the id it would not keep is not in
    // it: a write the phone refused or threw must not come back in the next
    // one.
    store.refusing = false;
    await notifier.turnOn('place-b');

    expect(await storedIds(), ['place-b']);
  });

  test('a write the phone refuses does not stop the next write', () async {
    final store = RefusingPreferencesStore(
      refusedKeySuffix: arrivalNotificationPlaceIdsKey,
    );
    SharedPreferencesStorePlatform.instance = store;

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(arrivalPlaceIdsProvider.notifier);

    // The phone refuses this write.
    Object? caught;
    try {
      await notifier.turnOn('place-a');
    } catch (error) {
      caught = error;
    }
    expect(caught, isA<ArrivalPreferenceWriteFailed>());

    // The phone takes the next write, and it is a write of its own. The
    // refusal must not stop the writes that come after it, or the user's
    // second try would do nothing at all.
    store.refusing = false;
    await notifier.turnOn('place-b');

    expect(await storedIds(), ['place-b']);
  });
}
