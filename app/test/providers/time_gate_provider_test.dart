/// The shared time gate (#1516), over a real in-memory store.
///
/// One provider answers in two modes: [TimeGateMode.plannedDay] judges an
/// Outcome's time against the day being planned, and [TimeGateMode.now]
/// against this instant. Provider plus real DB, no widgets: a live Drift
/// `watch()` hangs under widget-test fake time (docs/TESTING.md).
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/action_place_and_time_window.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/models/time_window_hours.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/place_hours_provider.dart';
import 'package:jeeves/providers/time_context_provider.dart';
import 'package:jeeves/providers/time_gate_provider.dart';
import 'package:jeeves/providers/time_window_provider.dart';
import 'package:jeeves/services/notification_service.dart';

import '../test_helpers.dart';

const _userId = 'local';

/// Every ISO weekday: Monday is 1.
const _everyDay = {1, 2, 3, 4, 5, 6, 7};

/// Monday, 23 November 2026, 09:00. The Evening Shutdown time is the default
/// 18:00, so the day being planned runs from 09:00 to 18:00.
final _mondayMorning = DateTime(2026, 11, 23, 9);

/// Every day of the week, 11:00 to 20:00.
final _everyDayElevenToTwenty = <int, DayHours>{
  for (var day = 1; day <= 7; day++)
    day: (startMinute: 11 * 60, endMinute: 20 * 60),
};

/// Wednesday only, the whole day.
final _wednesdayOnly = <int, DayHours>{
  3: (startMinute: 0, endMinute: 24 * 60),
};

Future<void> _insertOutcome(GtdDatabase db, String id) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Outcome $id'),
        intent: const Value('next'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  await seedCurrentAction(db,
      outcomeId: id, text: 'work on $id', userId: _userId);
}

/// The id of the current Action of [outcomeId].
Future<String> _currentActionId(GtdDatabase db, String outcomeId) async =>
    (await db.actionDao.getCurrentAction(outcomeId))!.id;

/// Seeds the scenario: three Outcomes whose time opens at 11:00 today — a
/// Time context, a named window and a named Place's hours — one at a Place
/// that is shut every day but Wednesday, and one with no time at all.
Future<void> _seedScenario(GtdDatabase db) async {
  for (final id in [
    'context-later',
    'window-later',
    'place-later',
    'place-shut',
    'plain',
  ]) {
    await _insertOutcome(db, id);
  }
  await db.actionDao.setTimeContext(
    await _currentActionId(db, 'context-later'),
    TimeContext.create(
        days: _everyDay, startMinute: 11 * 60, endMinute: 20 * 60),
  );
  final windowId = await db.timeWindowDao.createTimeWindow(
    name: 'Every day',
    hours: _everyDayElevenToTwenty,
    userId: _userId,
  );
  await db.actionDao
      .setTimeWindow(await _currentActionId(db, 'window-later'), windowId!);
  for (final (id, hours) in [
    ('place-later', _everyDayElevenToTwenty),
    ('place-shut', _wednesdayOnly),
  ]) {
    final placeId = await db.placeDao.createNamedPlace(
      name: 'Place $id',
      latitudeDegrees: 52.3702,
      longitudeDegrees: 4.8952,
      radiusMeters: 150,
      userId: _userId,
    );
    await db.placeDao.setPlaceHours(
      placeId: placeId!,
      timeWindowId: null,
      hours: TimeWindowHours.create(hours),
      timeZone: null,
    );
    await db.actionDao
        .setNamedPlace(await _currentActionId(db, id), placeId);
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(() => _mondayMorning),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
    ]);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<T> eventually<T>(
    ProviderListenable<T> provider,
    bool Function(T) done,
  ) async {
    final sub = container.listen(provider, (_, _) {});
    addTearDown(sub.close);
    for (var i = 0; i < 800; i++) {
      final value = sub.read();
      if (done(value)) return value;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return sub.read();
  }

  /// Waits until every time the gate reads has loaded, so the gate has been
  /// applied to all three and not merely not yet run.
  Future<void> awaitTimesLoaded() async {
    await _seedScenario(db);
    await eventually<AsyncValue<Map<String, TimeContext>>>(
      currentTimeContextsProvider,
      (v) => v.hasValue && v.value!.containsKey('context-later'),
    );
    await eventually<AsyncValue<Map<String, ActionTimeWindow>>>(
      currentTimeWindowsProvider,
      (v) => v.hasValue && v.value!.containsKey('window-later'),
    );
    await eventually<Map<String, ActionPlaceHours>>(
      currentPlaceHoursProvider,
      (v) => v.containsKey('place-later') && v.containsKey('place-shut'),
    );
  }

  test('the planned-day mode opens a Time context, a named window and a '
      'Place\'s hours that open later that day', () async {
    await awaitTimesLoaded();

    final gate = await eventually(
      timeGateProvider(TimeGateMode.plannedDay),
      (v) => v.opensLaterAt.containsKey('place-later'),
    );
    expect(gate.opensLaterAt, {
      'context-later': DateTime(2026, 11, 23, 11),
      'window-later': DateTime(2026, 11, 23, 11),
      'place-later': DateTime(2026, 11, 23, 11),
    });
    // A Place that is shut every day but Wednesday does not open in the day
    // being planned; an Outcome with no time is under no gate.
    expect(gate.notOpenOutcomeIds, {'place-shut'});
  });

  test('the now mode opens nothing later: only a time that is open now '
      'passes', () async {
    await awaitTimesLoaded();

    final gate = await eventually(
      timeGateProvider(TimeGateMode.now),
      (v) => v.notOpenOutcomeIds.contains('place-later'),
    );
    expect(gate.opensLaterAt, isEmpty);
    expect(gate.notOpenOutcomeIds, {
      'context-later',
      'window-later',
      'place-later',
      'place-shut',
    });
  });
}
