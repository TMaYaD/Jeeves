import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/calendar_timeline_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/services/calendar/calendar_types.dart';
import 'package:jeeves/services/calendar/in_memory_calendar_source.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

/// A fixed morning, so the day the provider reads is exact.
final _now = DateTime(2030, 3, 15, 9, 0);

CalendarEvent _event(String id) => CalendarEvent(
      id: id,
      title: 'Event $id',
      start: DateTime(2030, 3, 15, 9),
      end: DateTime(2030, 3, 15, 10),
    );

/// A calendar source whose reads stay pending until the test completes them, so
/// the test decides what is in flight, and in which order reads finish.
class _ControlledCalendarSource implements CalendarSource {
  final List<Completer<CalendarReading>> pendingReads = [];

  /// When set, the permission request stays pending until it is completed.
  Completer<bool>? pendingPermission;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<bool> requestPermission() {
    final pending = pendingPermission;
    if (pending != null) return pending.future;
    return Future<bool>.value(true);
  }

  @override
  Future<CalendarReading> readEvents(DateTime from, DateTime to) {
    final completer = Completer<CalendarReading>();
    pendingReads.add(completer);
    return completer.future;
  }

  /// Finishes the read at [index] with the events called [ids].
  void completeRead(int index, List<String> ids) {
    pendingReads[index].complete(
        CalendarReading.events([for (final id in ids) _event(id)]));
  }
}

/// A preference store that holds every write until the test releases it.
class _SlowWriteStore extends InMemorySharedPreferencesStore {
  _SlowWriteStore() : super.empty();

  final Completer<void> release = Completer<void>();

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    await release.future;
    return super.setValue(valueType, key, value);
  }
}

/// Lets the pending microtasks and timers run.
Future<void> _flush() async {
  await pumpEventQueue();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({kShowCalendarOnTimelineKey: true});
  });

  ProviderContainer containerWith(_ControlledCalendarSource source) {
    final container = ProviderContainer(overrides: [
      calendarSourceProvider.overrideWithValue(source),
      clockProvider.overrideWithValue(() => _now),
    ]);
    addTearDown(container.dispose);
    return container;
  }

  ProviderContainer containerWithSource(CalendarSource source) {
    final container = ProviderContainer(overrides: [
      calendarSourceProvider.overrideWithValue(source),
      clockProvider.overrideWithValue(() => _now),
    ]);
    // Keep the offer mounted as a screen would. Its stored-switch dependency
    // rebuilds while the calendar loads, and a temporary `read` would dispose
    // that dependency before it emits.
    container.listen(calendarOfferProvider, (_, _) {});
    addTearDown(container.dispose);
    return container;
  }

  group('CalendarTimelineNotifier', () {
    test('a read still in flight when the switch goes off does not reconnect '
        'the calendar', () async {
      final source = _ControlledCalendarSource();
      final container = containerWith(source);
      final notifier = container.read(calendarTimelineProvider.notifier);
      expect(await notifier.isSwitchedOn(), isTrue);

      final read = notifier.refresh();
      await _flush();
      expect(source.pendingReads, hasLength(1));

      // The user turns the calendar off while the read is still in flight.
      await notifier.setSwitch(false);
      source.completeRead(0, ['standup']);
      await read;

      final state = container.read(calendarTimelineProvider);
      expect(state.status, CalendarTimelineStatus.notConnected);
      expect(state.events, isEmpty);
    });

    test('an older read that finishes after a newer one does not overwrite '
        'the newer snapshot', () async {
      final source = _ControlledCalendarSource();
      final container = containerWith(source);
      final notifier = container.read(calendarTimelineProvider.notifier);
      expect(await notifier.isSwitchedOn(), isTrue);

      final older = notifier.refresh();
      await _flush();
      final newer = notifier.refresh();
      await _flush();
      expect(source.pendingReads, hasLength(2));

      // The newer read finishes first; the older one finishes afterwards.
      source.completeRead(1, ['newer']);
      await newer;
      source.completeRead(0, ['older']);
      await older;

      final state = container.read(calendarTimelineProvider);
      expect(state.status, CalendarTimelineStatus.ready);
      expect(state.events.map((event) => event.id), ['newer']);
    });

    test('the switch going off while the permission is asked for leaves the '
        'calendar off', () async {
      SharedPreferences.setMockInitialValues({});
      final source = _ControlledCalendarSource();
      source.pendingPermission = Completer<bool>();
      final container = containerWith(source);
      final notifier = container.read(calendarTimelineProvider.notifier);
      expect(await notifier.isSwitchedOn(), isFalse);

      final switchingOn = notifier.setSwitch(true);
      await _flush();

      // The user turns the calendar off again while the dialog is up, and the
      // permission is then refused.
      await notifier.setSwitch(false);
      source.pendingPermission!.complete(false);
      await switchingOn;

      final state = container.read(calendarTimelineProvider);
      expect(state.status, CalendarTimelineStatus.notConnected);
      expect(state.events, isEmpty);
    });
  });

  group('calendar offer', () {
    test('is shown while the supported calendar switch is off', () async {
      SharedPreferences.setMockInitialValues({});
      final container = containerWithSource(InMemoryCalendarSource());

      expect(await container.read(calendarOfferProvider.future), isTrue);
    });

    test('a calendar that was not found is looked for again when the offer '
        'is opened again', () async {
      SharedPreferences.setMockInitialValues({});
      final source = InMemoryCalendarSource(available: false);
      final container = ProviderContainer(overrides: [
        calendarSourceProvider.overrideWithValue(source),
        clockProvider.overrideWithValue(() => _now),
      ]);
      addTearDown(container.dispose);
      var screen = container.listen(calendarOfferProvider, (_, _) {});
      expect(await container.read(calendarOfferProvider.future), isFalse);
      screen.close();
      await container.pump();

      source.available = true;
      screen = container.listen(calendarOfferProvider, (_, _) {});

      expect(await container.read(calendarOfferProvider.future), isTrue);
    });

    test('a refused permission leaves the switch off and the offer shown',
        () async {
      SharedPreferences.setMockInitialValues({});
      final source = InMemoryCalendarSource(permissionGranted: false);
      final container = containerWithSource(source);
      final notifier = container.read(calendarTimelineProvider.notifier);

      expect(await notifier.switchOnIfAllowed(), isFalse);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(kShowCalendarOnTimelineKey), isNot(true));
      expect(container.read(calendarTimelineProvider).status,
          CalendarTimelineStatus.notConnected);
      expect(await container.read(calendarOfferProvider.future), isTrue);
    });

    test('a granted permission turns the switch on and hides the offer',
        () async {
      SharedPreferences.setMockInitialValues({});
      final container = containerWithSource(InMemoryCalendarSource());
      final notifier = container.read(calendarTimelineProvider.notifier);

      expect(await notifier.switchOnIfAllowed(), isTrue);
      await _flush();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(kShowCalendarOnTimelineKey), isTrue);
      expect(container.read(calendarTimelineProvider).status,
          CalendarTimelineStatus.ready);
      expect(await container.read(calendarOfferProvider.future), isFalse);
    });

    test('dismiss stores the flag and survives a new container', () async {
      SharedPreferences.setMockInitialValues({});
      final container = containerWithSource(InMemoryCalendarSource());

      await container.read(calendarOfferProvider.notifier).dismiss();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(kCalendarOfferDismissedKey), isTrue);
      expect(await container.read(calendarOfferProvider.future), isFalse);

      final nextContainer = containerWithSource(InMemoryCalendarSource());
      expect(await nextContainer.read(calendarOfferProvider.future), isFalse);
    });

    test('a screen that closes while the dismissal is being saved leaves it '
        'saved', () async {
      SharedPreferences.setMockInitialValues({});
      final store = _SlowWriteStore();
      SharedPreferencesStorePlatform.instance = store;
      final container = ProviderContainer(overrides: [
        calendarSourceProvider.overrideWithValue(InMemoryCalendarSource()),
        clockProvider.overrideWithValue(() => _now),
      ]);
      addTearDown(container.dispose);
      var screen = container.listen(calendarOfferProvider, (_, _) {});
      expect(await container.read(calendarOfferProvider.future), isTrue);

      final dismissal =
          container.read(calendarOfferProvider.notifier).dismiss();
      screen.close();
      await container.pump();
      // Opened again while the write is still pending.
      screen = container.listen(calendarOfferProvider, (_, _) {});
      expect(await container.read(calendarOfferProvider.future), isFalse);
      screen.close();
      await container.pump();

      store.release.complete();
      await dismissal;

      screen = container.listen(calendarOfferProvider, (_, _) {});
      expect(await container.read(calendarOfferProvider.future), isFalse);
    });

    test('turning the switch on clears a stored dismissal', () async {
      SharedPreferences.setMockInitialValues({});
      final container = containerWithSource(InMemoryCalendarSource());
      final notifier = container.read(calendarTimelineProvider.notifier);
      await container.read(calendarOfferProvider.notifier).dismiss();

      await notifier.setSwitch(true);
      await notifier.setSwitch(false);

      expect(await container.read(calendarOfferProvider.future), isTrue);
    });

    test('is hidden while the stored switch is on', () async {
      SharedPreferences.setMockInitialValues({kShowCalendarOnTimelineKey: true});
      final container = containerWithSource(InMemoryCalendarSource());

      expect(await container.read(calendarOfferProvider.future), isFalse);
    });

    test('is hidden where no calendar is available', () async {
      SharedPreferences.setMockInitialValues({});
      final container =
          containerWithSource(InMemoryCalendarSource(available: false));

      expect(await container.read(calendarOfferProvider.future), isFalse);
    });
  });
}
