/// The Now timeline's extras say when a read failed before its first value
/// (issue #1271).
///
/// A failed read says nothing about the windows or the Place's hours, so the
/// day is not worked out from it: the extras carry the failure, and the Now
/// timeline shows an error with "Try again" instead of a day that would keep
/// a wrong placement.
library;

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/action_place_and_time_window.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/day_timeline_provider.dart';
import 'package:jeeves/providers/place_hours_provider.dart';
import 'package:jeeves/providers/time_window_provider.dart';

import '../test_helpers.dart';

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
  });

  tearDown(() async => db.close());

  test('a failed windows read is flagged, and no value has landed', () async {
    final windows = StreamController<Map<String, ActionTimeWindow>>();
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      currentTimeWindowsProvider.overrideWith((_) => windows.stream),
      placeHoursProvider.overrideWith(
          (_) => Stream.value(const <String, ActionPlaceHours>{})),
    ]);
    addTearDown(() async {
      container.dispose();
      await windows.close();
    });
    container.listen(nowTimelineExtrasProvider, (_, _) {});
    await pumpEventQueue();

    // The read failed before it gave a value: the failure is the whole
    // answer, and the day is not worked out from it.
    windows.addError(StateError('the read failed'));
    await pumpEventQueue();

    final extras = container.read(nowTimelineExtrasProvider);
    expect(extras.timeWindowsReadFailed, isTrue);
    expect(extras.timeWindowsLoaded, isFalse);
    // The Place's hours read fine, so that one is not a failure.
    expect(extras.placeHoursReadFailed, isFalse);
    expect(extras.placeHoursLoaded, isTrue);
  });

  test('a windows read that landed a value first is not a failure', () async {
    final windows = StreamController<Map<String, ActionTimeWindow>>();
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      currentTimeWindowsProvider.overrideWith((_) => windows.stream),
      placeHoursProvider.overrideWith(
          (_) => Stream.value(const <String, ActionPlaceHours>{})),
    ]);
    addTearDown(() async {
      container.dispose();
      await windows.close();
    });
    container.listen(nowTimelineExtrasProvider, (_, _) {});
    await pumpEventQueue();

    windows.add(const {});
    await pumpEventQueue();
    windows.addError(StateError('the read failed later'));
    await pumpEventQueue();

    // A value landed first, so the read is not a failure: the last answer
    // keeps the timeline up.
    final extras = container.read(nowTimelineExtrasProvider);
    expect(extras.timeWindowsReadFailed, isFalse);
    expect(extras.timeWindowsLoaded, isTrue);
  });

  test('a failed place hours read is flagged, and no value has landed',
      () async {
    final placeHours = StreamController<Map<String, ActionPlaceHours>>();
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      currentTimeWindowsProvider.overrideWith(
          (_) => Stream.value(const <String, ActionTimeWindow>{})),
      placeHoursProvider.overrideWith((_) => placeHours.stream),
    ]);
    addTearDown(() async {
      container.dispose();
      await placeHours.close();
    });
    container.listen(nowTimelineExtrasProvider, (_, _) {});
    await pumpEventQueue();

    placeHours.addError(StateError('the read failed'));
    await pumpEventQueue();

    final extras = container.read(nowTimelineExtrasProvider);
    expect(extras.placeHoursReadFailed, isTrue);
    expect(extras.placeHoursLoaded, isFalse);
    // The windows read fine, so that one is not a failure.
    expect(extras.timeWindowsReadFailed, isFalse);
    expect(extras.timeWindowsLoaded, isTrue);
  });

  test('a failed Time contexts read is flagged, and no value has landed',
      () async {
    final timeContexts = StreamController<Map<String, TimeContext>>();
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      currentTimeContextsProvider.overrideWith((_) => timeContexts.stream),
      currentTimeWindowsProvider.overrideWith(
          (_) => Stream.value(const <String, ActionTimeWindow>{})),
      placeHoursProvider.overrideWith(
          (_) => Stream.value(const <String, ActionPlaceHours>{})),
    ]);
    addTearDown(() async {
      container.dispose();
      await timeContexts.close();
    });
    container.listen(nowTimelineExtrasProvider, (_, _) {});
    await pumpEventQueue();

    // The read failed before it gave a value: the failure is the whole
    // answer, and the day is not worked out from it.
    timeContexts.addError(StateError('the read failed'));
    await pumpEventQueue();

    final extras = container.read(nowTimelineExtrasProvider);
    expect(extras.timeContextsReadFailed, isTrue);
    expect(extras.timeContextsLoaded, isFalse);
    // The windows and the Place's hours read fine, so neither is a failure.
    expect(extras.timeWindowsReadFailed, isFalse);
    expect(extras.placeHoursReadFailed, isFalse);
  });

  test('a Time contexts read that landed a value first is not a failure',
      () async {
    final timeContexts = StreamController<Map<String, TimeContext>>();
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      currentTimeContextsProvider.overrideWith((_) => timeContexts.stream),
      currentTimeWindowsProvider.overrideWith(
          (_) => Stream.value(const <String, ActionTimeWindow>{})),
      placeHoursProvider.overrideWith(
          (_) => Stream.value(const <String, ActionPlaceHours>{})),
    ]);
    addTearDown(() async {
      container.dispose();
      await timeContexts.close();
    });
    container.listen(nowTimelineExtrasProvider, (_, _) {});
    await pumpEventQueue();

    timeContexts.add(const {});
    await pumpEventQueue();
    timeContexts.addError(StateError('the read failed later'));
    await pumpEventQueue();

    // A value landed first, so the read is not a failure: the last answer
    // keeps the timeline up.
    final extras = container.read(nowTimelineExtrasProvider);
    expect(extras.timeContextsReadFailed, isFalse);
    expect(extras.timeContextsLoaded, isTrue);
  });

  test('a place hours read that landed a value first is not a failure',
      () async {
    final placeHours = StreamController<Map<String, ActionPlaceHours>>();
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      currentTimeWindowsProvider.overrideWith(
          (_) => Stream.value(const <String, ActionTimeWindow>{})),
      placeHoursProvider.overrideWith((_) => placeHours.stream),
    ]);
    addTearDown(() async {
      container.dispose();
      await placeHours.close();
    });
    container.listen(nowTimelineExtrasProvider, (_, _) {});
    await pumpEventQueue();

    placeHours.add(const {});
    await pumpEventQueue();
    placeHours.addError(StateError('the read failed later'));
    await pumpEventQueue();

    final extras = container.read(nowTimelineExtrasProvider);
    expect(extras.placeHoursReadFailed, isFalse);
    expect(extras.placeHoursLoaded, isTrue);
  });
}
