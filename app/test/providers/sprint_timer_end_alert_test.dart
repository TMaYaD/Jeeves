/// Setting the end alert of the Sprint or Break in progress again, for when
/// the OS starts to allow notifications (issue #1638).
library;

import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/focus_settings.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/focus_settings_provider.dart';
import 'package:jeeves/providers/sprint_timer_provider.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

const _userId = 'local';
const _outcomeId = 'o1';

class _FixedFocusSettings extends FocusSettingsNotifier {
  @override
  FocusSettings build() => const FocusSettings(
        sprintDurationMinutes: 20,
        shortBreakDurationMinutes: 3,
      );
}

/// Records each end alert asked for and which of the two the device holds. A
/// call can be held or made to fail.
class _EndAlerts extends RecordingNotificationService {
  final sprintEndTimes = <DateTime>[];
  final breakEndTimes = <DateTime>[];
  bool sprintAlertHeld = false;
  bool breakAlertHeld = false;

  /// The end of the Sprint alert the device holds: the last call to land wins.
  DateTime? heldSprintEndTime;

  bool failSchedules = false;

  /// Holds back the Sprint-end call or the cancel, when set.
  Completer<void>? sprintScheduleGate;
  Completer<void>? cancelGate;

  /// Completes when the call it names has been made.
  final sprintScheduleEntered = Completer<void>();
  final cancelEntered = Completer<void>();

  @override
  Future<void> scheduleSprintEndNotification({
    required DateTime endTime,
    required String taskTitle,
  }) async {
    sprintEndTimes.add(endTime);
    if (!sprintScheduleEntered.isCompleted) sprintScheduleEntered.complete();
    await sprintScheduleGate?.future;
    if (failSchedules) throw StateError('platform refused');
    sprintAlertHeld = true;
    heldSprintEndTime = endTime;
  }

  @override
  Future<void> scheduleBreakEndNotification({
    required DateTime endTime,
    required int durationMinutes,
  }) async {
    breakEndTimes.add(endTime);
    if (failSchedules) throw StateError('platform refused');
    breakAlertHeld = true;
  }

  @override
  Future<void> cancelSprintNotifications() async {
    if (!cancelEntered.isCompleted) cancelEntered.complete();
    await cancelGate?.future;
    sprintAlertHeld = false;
    breakAlertHeld = false;
  }

  @override
  Future<void> cancelBreakEndNotification() async => breakAlertHeld = false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late RecordingDomainOpCapture capture;
  late _EndAlerts alerts;
  late ProviderContainer container;

  /// Holds the app clock at one instant, when set.
  DateTime? heldNow;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    capture = RecordingDomainOpCapture();
    db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
    alerts = _EndAlerts();
    heldNow = null;
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      focusSettingsProvider.overrideWith(_FixedFocusSettings.new),
      notificationServiceProvider.overrideWithValue(alerts),
      clockProvider.overrideWithValue(() => heldNow ?? DateTime.now()),
    ]);
    await db.todoDao
        .insertOutcome(id: _outcomeId, title: 'Write', userId: _userId);
    await seedCurrentAction(db,
        outcomeId: _outcomeId, text: 'draft it', userId: _userId);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  DateTime ago(int minutes) =>
      DateTime.now().subtract(Duration(minutes: minutes));

  /// Records an open TimeLog and a Sprint begun [startedMinutesAgo], ended
  /// [endedMinutesAgo] when given.
  Future<void> record({
    required int startedMinutesAgo,
    int? endedMinutesAgo,
  }) async {
    await db.timeLogDao.openLog(
        taskId: _outcomeId,
        userId: _userId,
        now: ago(startedMinutesAgo + 1));
    await db.sprintDao.startSprint(
      taskId: _outcomeId,
      userId: _userId,
      plannedDurationMinutes: 20,
      now: ago(startedMinutesAgo),
    );
    if (endedMinutesAgo != null) {
      await db.sprintDao
          .endRunningSprint(userId: _userId, now: ago(endedMinutesAgo));
    }
  }

  SprintTimerNotifier timer() {
    container.listen(sprintTimerProvider, (_, _) {});
    return container.read(sprintTimerProvider.notifier);
  }

  Matcher closeToTime(DateTime expected) => predicate<DateTime>(
        (actual) =>
            actual.difference(expected).abs() < const Duration(seconds: 1),
        'within 1 second of $expected',
      );

  test('a running Sprint gets its alert at its recorded end', () async {
    final expected = DateTime.now().add(const Duration(minutes: 15));
    await record(startedMinutesAgo: 5);

    await timer().setEndAlertAgain();

    expect(alerts.sprintEndTimes, [closeToTime(expected)]);
    expect(alerts.breakEndTimes, isEmpty);
  });

  test('a Break in progress gets its alert at its recorded end', () async {
    final expected = DateTime.now().add(const Duration(minutes: 2));
    await record(startedMinutesAgo: 21, endedMinutesAgo: 1);

    await timer().setEndAlertAgain();

    expect(alerts.breakEndTimes, [closeToTime(expected)]);
    expect(alerts.sprintEndTimes, isEmpty);
  });

  void expectNoAlert() {
    expect(alerts.sprintEndTimes, isEmpty);
    expect(alerts.breakEndTimes, isEmpty);
  }

  test('a Sprint past its end gets no alert', () async {
    await record(startedMinutesAgo: 25);

    await timer().setEndAlertAgain();

    expectNoAlert();
  });

  test('a Break past its end gets no alert', () async {
    await record(startedMinutesAgo: 25, endedMinutesAgo: 5);

    await timer().setEndAlertAgain();

    expectNoAlert();
  });

  test('with no open TimeLog there is no alert', () async {
    await timer().setEndAlertAgain();

    expectNoAlert();
  });

  test('a failure to schedule leaves the Sprint recorded as it was', () async {
    await record(startedMinutesAgo: 5);
    final before = (await db.sprintDao.getAllRecords()).single;
    alerts.failSchedules = true;
    final sprintTimer = timer();

    await sprintTimer.setEndAlertAgain();

    final after = (await db.sprintDao.getAllRecords()).single;
    expect(after.startedAtUtc, before.startedAtUtc);
    expect(after.storedEndedAtUtc, isNull);

    await sprintTimer.completeSprint();

    final ended = (await db.sprintDao.getAllRecords()).single;
    expect(ended.storedEndedAtUtc, isNotNull);
  });

  test('a Stop while the alert is being set takes it back', () async {
    await record(startedMinutesAgo: 5);
    final gate = alerts.sprintScheduleGate = Completer<void>();
    final sprintTimer = timer();

    final reset = sprintTimer.setEndAlertAgain();
    await alerts.sprintScheduleEntered.future;
    final stopped = sprintTimer.stopSprint();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    gate.complete();
    await Future.wait([reset, stopped]);

    expect(alerts.sprintAlertHeld, isFalse);
  });

  test('a Stop takes back an alert still being set after a later one landed',
      () async {
    await record(startedMinutesAgo: 5);
    final gate = alerts.sprintScheduleGate = Completer<void>();
    final sprintTimer = timer();

    final first = sprintTimer.setEndAlertAgain();
    await alerts.sprintScheduleEntered.future;
    // Only the first call is held: the second one lands straight away.
    alerts.sprintScheduleGate = null;
    final second = sprintTimer.setEndAlertAgain();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(alerts.sprintEndTimes, hasLength(2));
    final stopped = sprintTimer.stopSprint();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    gate.complete();
    await Future.wait([first, second, stopped]);

    expect(alerts.sprintAlertHeld, isFalse);
  });

  test('a permission change during a Complete sets no Sprint-end alert',
      () async {
    await record(startedMinutesAgo: 5);
    final gate = alerts.cancelGate = Completer<void>();
    final sprintTimer = timer();
    // Lets the timer read the record, so there is a Sprint to complete.
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final completed = sprintTimer.completeSprint();
    await alerts.cancelEntered.future;
    await sprintTimer.setEndAlertAgain();
    gate.complete();
    await completed;
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(alerts.sprintEndTimes, isEmpty);
    expect(alerts.breakAlertHeld, isTrue);
  });

  /// Runs [end] with the cancel held back, and checks that the Sprint's end is
  /// recorded as when it was asked for, not as when the cancel returned.
  Future<void> expectEndRecordedAtTheAction(
      Future<void> Function(SprintTimerNotifier) end) async {
    await record(startedMinutesAgo: 5);
    final gate = alerts.cancelGate = Completer<void>();
    final sprintTimer = timer();
    // Lets the timer read the record, so there is a Sprint to end.
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final ended = end(sprintTimer);
    await alerts.cancelEntered.future;
    final askedAt = DateTime.now().toUtc();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    gate.complete();
    await ended;

    final sprint = (await db.sprintDao.getAllRecords()).single;
    expect(sprint.storedEndedAtUtc!.toUtc().isAfter(askedAt), isFalse);
  }

  test('a Complete records its end before a slow cancel returns', () async {
    await expectEndRecordedAtTheAction(
        (sprintTimer) => sprintTimer.completeSprint());
  });

  test('a Stop records its end before a slow cancel returns', () async {
    await expectEndRecordedAtTheAction(
        (sprintTimer) => sprintTimer.stopSprint());
  });

  test('a Stop before the timer has read the record still records the end',
      () async {
    await record(startedMinutesAgo: 5);

    await timer().stopSprint();

    final sprint = (await db.sprintDao.getAllRecords()).single;
    expect(sprint.storedEndedAtUtc, isNotNull);
  });

  /// Stops on a timer that has read nothing yet, and holds the record back
  /// until a peer's Sprint, begun after the Stop, has landed. With
  /// [peerEndsMine] the peer's later end of the user's Sprint lands with it.
  Future<void> expectStopToEndTheSprintRunningWhenAsked({
    required bool peerEndsMine,
  }) async {
    await record(startedMinutesAgo: 5);
    final mine = (await db.sprintDao.getAllRecords()).single;
    capture.recorded.clear();
    final gate = Completer<void>();
    // Rows as sync projects them, in a transaction the lookup has to wait for.
    final projected = db.uncapturedTransaction(() async {
      await gate.future;
      final now = DateTime.now().toUtc().toIso8601String();
      if (peerEndsMine) {
        await (db.update(db.sprints)..where((s) => s.id.equals(mine.id)))
            .write(SprintsCompanion(endedAt: Value(now)));
      }
      await db.into(db.sprints).insert(SprintsCompanion.insert(
            id: 'peer',
            userId: _userId,
            actionId: Value(mine.actionId),
            startedAt: now,
            plannedDurationMinutes: 20,
          ));
    });

    final stopped = timer().stopSprint();
    final askedBy = DateTime.now().toUtc();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    gate.complete();
    await Future.wait([projected, stopped]);

    final sprints = await db.sprintDao.getAllRecords();
    final closed = sprints.singleWhere((sprint) => sprint.id == mine.id);
    final peer = sprints.singleWhere((sprint) => sprint.id == 'peer');
    expect(peer.startedAtUtc.isAfter(askedBy), isTrue);
    expect(peer.storedEndedAtUtc, isNull);
    expect(closed.storedEndedAtUtc, isNotNull);
    expect(closed.storedEndedAtUtc!.isAfter(askedBy), isFalse);
    expect(capture.forCollection(sprintsCollection).single.entityId, mine.id);
  }

  test('a Stop before the record is read leaves a newer peer Sprint running',
      () async {
    await expectStopToEndTheSprintRunningWhenAsked(peerEndsMine: false);
  });

  test('a Stop before the record is read still ends a Sprint a peer ended later',
      () async {
    await expectStopToEndTheSprintRunningWhenAsked(peerEndsMine: true);
  });

  test('a Stop leaves a peer Sprint begun later in its millisecond running',
      () async {
    await record(startedMinutesAgo: 5);
    final mine = (await db.sprintDao.getAllRecords()).single;
    capture.recorded.clear();
    final millisecond = DateTime.fromMillisecondsSinceEpoch(
        DateTime.now().millisecondsSinceEpoch,
        isUtc: true);
    heldNow = millisecond.add(const Duration(microseconds: 100));
    // Begun 800 microseconds after the Stop: both are stored as one instant.
    await db.into(db.sprints).insert(SprintsCompanion.insert(
          id: 'peer',
          userId: _userId,
          actionId: Value(mine.actionId),
          startedAt: encodeInstant(
              millisecond.add(const Duration(microseconds: 900)))!,
          plannedDurationMinutes: 20,
        ));

    // No wait since the timer was made: it has not read the record.
    await timer().stopSprint();

    final sprints = await db.sprintDao.getAllRecords();
    final closed = sprints.singleWhere((sprint) => sprint.id == mine.id);
    final peer = sprints.singleWhere((sprint) => sprint.id == 'peer');
    expect(peer.storedEndedAtUtc, isNull);
    expect(closed.storedEndedAtUtc, millisecond);
    expect(capture.forCollection(sprintsCollection).single.entityId, mine.id);
  });

  Future<Todo> outcome(String id) async => (await db.todoDao.getTodo(id))!;

  test('the alert is set at the recorded end when the clock moved back',
      () async {
    // The record's start is ahead of the clock: the countdown reads a whole
    // Sprint, but the Sprint still ends 20 minutes after that start.
    final expected = DateTime.now().add(const Duration(minutes: 30));
    await record(startedMinutesAgo: -10);

    await timer().setEndAlertAgain();

    expect(alerts.sprintEndTimes, [closeToTime(expected)]);
  });

  test('a reset that stood down for an adoption runs after it', () async {
    final expected = DateTime.now().add(const Duration(minutes: 15));
    await record(startedMinutesAgo: 5);
    final task = await outcome(_outcomeId);
    final sprintTimer = timer();

    // The reset reads the record first, so it finds the Start in progress.
    final reset = sprintTimer.setEndAlertAgain();
    final adopted = sprintTimer.startSprint(task);
    await Future.wait([reset, adopted]);

    expect(alerts.sprintEndTimes, [closeToTime(expected)]);
    expect(await db.sprintDao.getAllRecords(), hasLength(1));
  });

  test('adopting a Sprint with no permission change sets no alert', () async {
    await record(startedMinutesAgo: 5);

    await timer().startSprint(await outcome(_outcomeId));

    expectNoAlert();
  });

  test('an alert still being set again does not replace a new Sprint\'s',
      () async {
    await record(startedMinutesAgo: 5);
    await db.todoDao.insertOutcome(id: 'o2', title: 'Read', userId: _userId);
    final next = await outcome('o2');
    final gate = alerts.sprintScheduleGate = Completer<void>();
    final sprintTimer = timer();

    final reset = sprintTimer.setEndAlertAgain();
    await alerts.sprintScheduleEntered.future;
    alerts.sprintScheduleGate = null;
    final expected = DateTime.now().add(const Duration(minutes: 20));
    final started = sprintTimer.startSprint(next);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    gate.complete();
    await Future.wait([reset, started]);

    expect(alerts.heldSprintEndTime, closeToTime(expected));
  });

  /// Runs [end] with the cancel held back while a peer's newer Sprint arrives,
  /// and checks that only the Sprint the user ended gets the end.
  Future<void> expectOnlyTheEndedSprintClosed(
      Future<void> Function(SprintTimerNotifier) end) async {
    await record(startedMinutesAgo: 5);
    final mine = (await db.sprintDao.getAllRecords()).single;
    final gate = alerts.cancelGate = Completer<void>();
    final sprintTimer = timer();
    // Lets the timer read the record, so there is a Sprint to end.
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final ended = end(sprintTimer);
    await alerts.cancelEntered.future;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    // A row as sync projects it: it leaves the earlier Sprint open.
    await db.into(db.sprints).insert(SprintsCompanion.insert(
          id: 'peer',
          userId: _userId,
          actionId: Value(mine.actionId),
          startedAt: DateTime.now().toUtc().toIso8601String(),
          plannedDurationMinutes: 20,
        ));
    gate.complete();
    await ended;

    final sprints = await db.sprintDao.getAllRecords();
    final closed = sprints.singleWhere((sprint) => sprint.id == mine.id);
    final peer = sprints.singleWhere((sprint) => sprint.id == 'peer');
    expect(closed.storedEndedAtUtc, isNotNull);
    expect(closed.storedEndedAtUtc!.isBefore(peer.startedAtUtc), isTrue);
    expect(peer.storedEndedAtUtc, isNull);
    // The peer's Sprint is what runs now, so there is no Break to remind of.
    expect(alerts.breakEndTimes, isEmpty);
  }

  test('a Complete leaves a peer Sprint that arrives during it running',
      () async {
    await expectOnlyTheEndedSprintClosed(
        (sprintTimer) => sprintTimer.completeSprint());
  });

  test('a Stop leaves a peer Sprint that arrives during it running', () async {
    await expectOnlyTheEndedSprintClosed(
        (sprintTimer) => sprintTimer.stopSprint());
  });

  /// Runs [end] with the cancel held back while a peer's end of the same Sprint
  /// arrives, [peerEndAfter] the user asked, and checks that the earlier of the
  /// two ends stands.
  Future<void> expectTheEarlierEndToStand(
    Future<void> Function(SprintTimerNotifier) end, {
    required Duration peerEndAfter,
  }) async {
    await record(startedMinutesAgo: 5);
    final mine = (await db.sprintDao.getAllRecords()).single;
    final gate = alerts.cancelGate = Completer<void>();
    final sprintTimer = timer();
    // Lets the timer read the record, so there is a Sprint to end.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    capture.recorded.clear();

    final askedFrom = DateTime.now().toUtc();
    final ended = end(sprintTimer);
    await alerts.cancelEntered.future;
    final askedBy = DateTime.now().toUtc();
    final peerEnd = askedBy.add(peerEndAfter);
    // A row as sync projects it: no op of this device's own.
    await (db.update(db.sprints)..where((s) => s.id.equals(mine.id)))
        .write(SprintsCompanion(endedAt: Value(peerEnd.toIso8601String())));
    gate.complete();
    await ended;

    final stored =
        (await db.sprintDao.getAllRecords()).single.storedEndedAtUtc!.toUtc();
    final captured = capture.forCollection(sprintsCollection);
    if (peerEndAfter.isNegative) {
      expect(stored, closeToTime(peerEnd));
      expect(captured, isEmpty);
    } else {
      // Stored instants are millisecond-truncated.
      expect(stored.millisecondsSinceEpoch,
          greaterThanOrEqualTo(askedFrom.millisecondsSinceEpoch));
      expect(stored.isAfter(askedBy), isFalse);
      expect(DateTime.parse(captured.single.fields['ended_at']! as String),
          stored);
    }
  }

  final endActions = <String, Future<void> Function(SprintTimerNotifier)>{
    'a Complete': (sprintTimer) => sprintTimer.completeSprint(),
    'a Stop': (sprintTimer) => sprintTimer.stopSprint(),
    'starting a Break': (sprintTimer) => sprintTimer.startBreak(),
  };

  for (final MapEntry(key: name, value: end) in endActions.entries) {
    test('$name records its end over a later one that arrives during it',
        () async {
      await expectTheEarlierEndToStand(end,
          peerEndAfter: const Duration(seconds: 1));
    });

    test('$name keeps an earlier end that arrives during it', () async {
      await expectTheEarlierEndToStand(end,
          peerEndAfter: const Duration(minutes: -1));
    });
  }
}
