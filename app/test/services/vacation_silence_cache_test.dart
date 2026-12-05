/// The device-local copy of the Vacations' silences, and the provider that
/// keeps it in step with them.
library;

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/vacation.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/vacation_provider.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/services/vacation_silence_cache.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../helpers/fake_preferences_store.dart';
import '../test_helpers.dart';

/// A phone whose first write of the cache fails and whose next write works.
class _FailOncePreferencesStore extends InMemorySharedPreferencesStore {
  _FailOncePreferencesStore() : super.empty();

  var failuresRemaining = 0;
  var delay = Duration.zero;
  var writeAttempts = 0;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (key.endsWith(vacationSilenceCacheKey)) {
      writeAttempts++;
      if (failuresRemaining > 0) {
        await Future<void>.delayed(delay);
        failuresRemaining--;
        throw StateError('the first cache write fails');
      }
    }
    return super.setValue(valueType, key, value);
  }
}

/// A phone whose preferences cannot be read at all.
class _UnreadablePreferencesStore extends InMemorySharedPreferencesStore {
  _UnreadablePreferencesStore() : super.empty();

  @override
  Future<Map<String, Object>> getAll() async =>
      throw StateError('the preferences store cannot be read');
}

class _StubNotificationService extends NotificationService {
  _StubNotificationService() : super.forTesting();

  @override
  Future<void> cancelReminder(int id) async {}

  @override
  Future<void> cancelAll() async {}
}

/// Away from [firstDay] to [lastDay] of December 2026, quiet from 08:00 on the
/// first day to 08:00 on the day after the last.
VacationSilence _silence(int firstDay, int lastDay) => VacationSilence(
      vacation: Vacation(
        id: 'v$firstDay',
        firstDay: DateTime.utc(2026, 12, firstDay),
        lastDay: DateTime.utc(2026, 12, lastDay),
      ),
      start: DateTime.utc(2026, 12, firstDay, 8),
      end: DateTime.utc(2026, 12, lastDay + 1, 8),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(configureSqliteForTests);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('the cache', () {
    test('round trips one Vacation', () async {
      await writeVacationSilenceCache([_silence(24, 26)]);

      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 25, 12)), isTrue);
      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 23, 12)),
          isFalse);
    });

    test('holds two Vacations', () async {
      await writeVacationSilenceCache([_silence(24, 26), _silence(1, 3)]);

      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 2, 12)), isTrue);
      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 25, 12)), isTrue);
      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 10, 12)),
          isFalse);
    });

    test('includes the start and excludes the end', () async {
      await writeVacationSilenceCache([_silence(24, 26)]);

      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 24, 8)), isTrue);
      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 24, 7, 59)),
          isFalse);
      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 27, 7, 59)),
          isTrue);
      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 27, 8)), isFalse);
    });

    test('an empty cache silences nothing', () async {
      await writeVacationSilenceCache(const []);

      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 25, 12)),
          isFalse);
    });

    test('no cache at all silences nothing', () async {
      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 25, 12)),
          isFalse);
    });

    test('a store that cannot be loaded silences nothing', () async {
      final previous = SharedPreferencesStorePlatform.instance;
      SharedPreferencesStorePlatform.instance = _UnreadablePreferencesStore();
      addTearDown(() {
        SharedPreferencesStorePlatform.instance = previous;
        SharedPreferences.setMockInitialValues({});
      });

      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 25, 12)),
          isFalse,
          reason: 'an arrival and a tap on Snooze must still be handled when '
              'the cache cannot be read');
    });

    test('an unreadable value silences nothing', () async {
      final prefs = await SharedPreferences.getInstance();
      for (final raw in ['not json', '{"a":1}', '[["x","y"]]', '[[1]]']) {
        await prefs.setString(vacationSilenceCacheKey, raw);
        expect(await isSilencedByVacation(DateTime.utc(2026, 12, 25, 12)),
            isFalse,
            reason: 'a cache that cannot be read must never silence Jeeves');
      }
    });
  });

  group('the writer', () {
    test('setting, cancelling and ending early each change the cached value',
        () async {
      final db = GtdDatabase(NativeDatabase.memory());
      var now = DateTime(2026, 12, 20, 12);
      final c = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(_StubNotificationService()),
        clockProvider.overrideWithValue(() => now),
      ]);
      addTearDown(db.close);
      addTearDown(c.dispose);
      await c.read(syncedPreferencesProvider.future);
      c.listen(vacationSilenceCacheWriterProvider, (_, _) {});

      Future<void> settle() async {
        for (var i = 0; i < 5; i++) {
          await pumpEventQueue();
        }
      }

      await settle();
      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 26, 9)), isFalse);

      await c.read(vacationActionsProvider).setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      await settle();
      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 26, 9)), isTrue,
          reason: 'setting a Vacation caches its silence');

      // Ending early, while it runs.
      now = DateTime(2026, 12, 26, 9, 15);
      await c
          .read(vacationActionsProvider)
          .cancelOrEnd(c.read(vacationsProvider)!.single);
      await settle();
      expect(await isSilencedByVacation(now.add(const Duration(minutes: 45))),
          isFalse,
          reason: 'ending early takes effect at once');

      // A second Vacation, cancelled before it starts.
      await c.read(vacationActionsProvider).setVacation(
          DateTime.utc(2026, 12, 28), DateTime.utc(2026, 12, 30));
      await settle();
      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 29, 9)), isTrue);

      final planned = c
          .read(vacationsProvider)!
          .firstWhere((v) => v.firstDay == DateTime.utc(2026, 12, 28));
      await c.read(vacationActionsProvider).cancelOrEnd(planned);
      await settle();
      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 29, 9)), isFalse,
          reason: 'cancelling drops the silence');
    });

    test('a failed write is retried with the latest silences', () async {
      final previous = SharedPreferencesStorePlatform.instance;
      final store = _FailOncePreferencesStore();
      SharedPreferencesStorePlatform.instance = store;
      addTearDown(() {
        SharedPreferencesStorePlatform.instance = previous;
        SharedPreferences.setMockInitialValues({});
      });

      final db = GtdDatabase(NativeDatabase.memory());
      final c = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(_StubNotificationService()),
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 20, 12)),
      ]);
      addTearDown(db.close);
      addTearDown(c.dispose);
      await c.read(syncedPreferencesProvider.future);
      c.listen(vacationSilenceCacheWriterProvider, (_, _) {});
      await pumpEventQueue();
      store
        ..failuresRemaining = 1
        ..writeAttempts = 0;

      await c.read(vacationActionsProvider).setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      await Future<void>.delayed(const Duration(milliseconds: 500));

      final stored = await SharedPreferencesStorePlatform.instance.getAll();
      expect(stored['flutter.$vacationSilenceCacheKey'], isA<String>(),
          reason: 'the retry writes the silences that are current then');
      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 26, 9)), isTrue);
    });

    test('a refused write is retried with the latest silences', () async {
      final previous = SharedPreferencesStorePlatform.instance;
      final store = RefusingPreferencesStore(
        refusedKeySuffix: vacationSilenceCacheKey,
      )..refusing = false;
      SharedPreferencesStorePlatform.instance = store;
      addTearDown(() {
        SharedPreferencesStorePlatform.instance = previous;
        SharedPreferences.setMockInitialValues({});
      });

      final db = GtdDatabase(NativeDatabase.memory());
      final c = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(_StubNotificationService()),
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 20, 12)),
      ]);
      addTearDown(db.close);
      addTearDown(c.dispose);
      await c.read(syncedPreferencesProvider.future);
      c.listen(vacationSilenceCacheWriterProvider, (_, _) {});
      await pumpEventQueue();

      store.refusing = true;
      await c.read(vacationActionsProvider).setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      store.refusing = false;
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 26, 9)), isTrue,
          reason: 'a store that refuses once must get another chance to keep '
              'the latest silences');
    });

    test('disposing the writer cancels a pending retry', () async {
      final previous = SharedPreferencesStorePlatform.instance;
      final store = _FailOncePreferencesStore();
      SharedPreferencesStorePlatform.instance = store;
      addTearDown(() {
        SharedPreferencesStorePlatform.instance = previous;
        SharedPreferences.setMockInitialValues({});
      });

      final db = GtdDatabase(NativeDatabase.memory());
      final c = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(_StubNotificationService()),
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 20, 12)),
      ]);
      addTearDown(db.close);
      await c.read(syncedPreferencesProvider.future);
      c.listen(vacationSilenceCacheWriterProvider, (_, _) {});
      await pumpEventQueue();

      store
        ..failuresRemaining = 1
        ..delay = const Duration(milliseconds: 200)
        ..writeAttempts = 0;
      await c.read(vacationActionsProvider).setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      c.read(vacationSilenceCacheWriterProvider);
      for (var i = 0; i < 20 && store.writeAttempts == 0; i++) {
        await pumpEventQueue();
      }
      c.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 500));

      expect(store.writeAttempts, 1,
          reason: 'a failed write that finishes after disposal is not retried');
    });

    test('a store that fails the write does not leave the error unhandled',
        () async {
      final previous = SharedPreferencesStorePlatform.instance;
      final store = RefusingPreferencesStore(
        refusedKeySuffix: vacationSilenceCacheKey,
      )..throwing = true;
      SharedPreferencesStorePlatform.instance = store;
      addTearDown(() {
        SharedPreferencesStorePlatform.instance = previous;
        SharedPreferences.setMockInitialValues({});
      });

      final db = GtdDatabase(NativeDatabase.memory());
      final c = ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider
            .overrideWithValue(_StubNotificationService()),
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 20, 12)),
      ]);
      addTearDown(db.close);
      addTearDown(c.dispose);
      await c.read(syncedPreferencesProvider.future);
      c.listen(vacationSilenceCacheWriterProvider, (_, _) {});

      await c.read(vacationActionsProvider).setVacation(
          DateTime.utc(2026, 12, 24), DateTime.utc(2027, 1, 2));
      for (var i = 0; i < 5; i++) {
        await pumpEventQueue();
      }

      // The write failed, so nothing was cached; what matters is that the
      // failure was handled and did not escape as an unhandled error.
      expect(await isSilencedByVacation(DateTime.utc(2026, 12, 26, 9)), isFalse);
    });
  });
}
