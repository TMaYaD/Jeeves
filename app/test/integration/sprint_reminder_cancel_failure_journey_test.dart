/// Ending a Sprint or skipping a Break when the OS refuses to cancel a
/// scheduled reminder (issue #1661).
///
/// The timer, [NotificationService] and the macOS notification plugin are the
/// real ones; only the platform's method channel is replaced.
@TestOn('!browser')
library;

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/focus_settings.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_settings_provider.dart';
import 'package:jeeves/providers/sprint_timer_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;

import '../test_helpers.dart';

const _userId = 'local';
const _outcomeId = 'o1';
const _sprintEndReminderId = 2;
const _breakEndReminderId = 3;

const _notificationsChannel =
    MethodChannel('dexterous.com/flutter/local_notifications');

class _FixedFocusSettings extends FocusSettingsNotifier {
  @override
  FocusSettings build() => const FocusSettings(
        sprintDurationMinutes: 20,
        shortBreakDurationMinutes: 3,
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// Set by no plugin registration in a test process, so reading it can throw.
  FlutterLocalNotificationsPlatform? originalPlatform;

  setUpAll(() {
    configureSqliteForTests();
    tz_data.initializeTimeZones();
    try {
      originalPlatform = FlutterLocalNotificationsPlatform.instance;
    } on Error {
      originalPlatform = null;
    }
  });

  tearDownAll(() {
    final original = originalPlatform;
    if (original != null) {
      FlutterLocalNotificationsPlatform.instance = original;
    }
  });

  late GtdDatabase db;
  late ProviderContainer container;

  /// The reminders the mocked OS holds.
  late Set<int> pending;
  late List<int> cancelAttempts;
  late Set<int> refusedCancelIds;

  setUp(() async {
    pending = {};
    cancelAttempts = [];
    refusedCancelIds = {};
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    FlutterLocalNotificationsPlatform.instance =
        MacOSFlutterLocalNotificationsPlugin();
    messenger.setMockMethodCallHandler(_notificationsChannel, (call) async {
      switch (call.method) {
        case 'zonedSchedule':
          pending.add((call.arguments as Map)['id'] as int);
        case 'cancel':
          final id = call.arguments as int;
          cancelAttempts.add(id);
          if (refusedCancelIds.contains(id)) {
            throw PlatformException(code: 'refused');
          }
          pending.remove(id);
      }
      return null;
    });

    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      focusSettingsProvider.overrideWith(_FixedFocusSettings.new),
    ]);
    await db.todoDao
        .insertOutcome(id: _outcomeId, title: 'Write', userId: _userId);
    await seedCurrentAction(db,
        outcomeId: _outcomeId, text: 'draft it', userId: _userId);
    await db.timeLogDao
        .openLog(taskId: _outcomeId, userId: _userId, now: DateTime.now());
  });

  tearDown(() async {
    container.dispose();
    await db.close();
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(_notificationsChannel, null);
  });

  SprintTimerState state() => container.read(sprintTimerProvider);

  /// Starts a Sprint while cancels still work.
  Future<SprintTimerNotifier> startSprint() async {
    container.listen(sprintTimerProvider, (_, _) {});
    final sprintTimer = container.read(sprintTimerProvider.notifier);
    await sprintTimer.startSprint((await db.todoDao.getTodo(_outcomeId))!);
    await pumpEventQueue();
    cancelAttempts.clear();
    return sprintTimer;
  }

  void refuseBothCancels() =>
      refusedCancelIds = {_sprintEndReminderId, _breakEndReminderId};

  Future<void> expectSprintEnded() async {
    final sprint = (await db.sprintDao.getAllRecords()).single;
    expect(sprint.storedEndedAtUtc, isNotNull);
  }

  test('Stop records the Sprint\'s end', () async {
    final sprintTimer = await startSprint();
    refuseBothCancels();

    await sprintTimer.stopSprint();
    await pumpEventQueue();

    await expectSprintEnded();
    expect(state().phase, SprintPhase.idle);
  });

  test('Complete records the Sprint\'s end and begins the Break', () async {
    final sprintTimer = await startSprint();
    refuseBothCancels();

    await sprintTimer.completeSprint();
    await pumpEventQueue();

    await expectSprintEnded();
    expect(state().phase, SprintPhase.break_);
  });

  test('starting the Break records the Sprint\'s end', () async {
    final sprintTimer = await startSprint();
    refuseBothCancels();

    await sprintTimer.startBreak();
    await pumpEventQueue();

    await expectSprintEnded();
    expect(state().phase, SprintPhase.break_);
  });

  test('skipping the Break starts the next Sprint', () async {
    final sprintTimer = await startSprint();
    await sprintTimer.completeSprint();
    await pumpEventQueue();
    refuseBothCancels();

    await sprintTimer.skipBreak();
    await pumpEventQueue();

    final sprints = await db.sprintDao.getAllRecords();
    expect(sprints, hasLength(2));
    expect(sprints.first.storedEndedAtUtc, isNotNull);
    expect(sprints.last.storedEndedAtUtc, isNull);
    expect(state().phase, SprintPhase.focus);
  });

  test('a refused Sprint-end cancel still cancels the Break-end reminder',
      () async {
    final sprintTimer = await startSprint();
    await sprintTimer.completeSprint();
    await pumpEventQueue();
    expect(pending, contains(_breakEndReminderId));
    cancelAttempts.clear();
    refusedCancelIds = {_sprintEndReminderId};

    await sprintTimer.skipBreak();
    await pumpEventQueue();

    expect(cancelAttempts, contains(_breakEndReminderId));
    expect(pending, isNot(contains(_breakEndReminderId)));
  });
}
