/// Integration tests for the Daily Planning and Evening Shutdown Cadence
/// Triggers under the ES-anchor day-attribution model (issue #460, ADR-0020).
///
/// The DPR trigger fires when now is past today's DPR anchor AND no qualifying
/// session exists (none started since the last Evening Shutdown anchor). The ES
/// trigger is unchanged: session open AND past the shutdown anchor. Both read
/// the clock through the overridable [clockProvider]; [nudgeBoundaryTickProvider]
/// is stubbed to a constant so no wall-clock timer is scheduled.
library;

import 'package:flutter/material.dart' show TimeOfDay;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/focus_session_planning_settings.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/models/shutdown_settings.dart';
import 'package:jeeves/providers/ceremony_in_progress_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/focus_session_planning_provider.dart'
    show activeSessionProvider;
import 'package:jeeves/providers/focus_session_planning_settings_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/providers/inbox_provider.dart' show inboxItemsProvider;
import 'package:jeeves/providers/nudge_clock_provider.dart';
import 'package:jeeves/providers/nudge_triggers.dart';
import 'package:jeeves/providers/onboarding_provider.dart';
import 'package:jeeves/models/nudge_predicates.dart';
import 'package:jeeves/providers/shutdown_settings_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/system_trust_provider.dart'
    show weeklyReviewDueAtProvider;

class _StubPlanningSettings extends FocusSessionPlanningSettingsNotifier {
  _StubPlanningSettings(this._time);
  final TimeOfDay _time;
  @override
  FocusSessionPlanningSettings build() =>
      FocusSessionPlanningSettings(planningTime: _time);
}

class _StubLeftAt extends UnfinishedReviewLeftAtNotifier {
  _StubLeftAt(this._leftAt);
  final DateTime? _leftAt;
  @override
  DateTime? build() => _leftAt;
}

class _StubShutdownSettings extends ShutdownSettingsNotifier {
  _StubShutdownSettings(this._time);
  final TimeOfDay _time;
  @override
  ShutdownSettings build() => ShutdownSettings(shutdownTime: _time);
}

FocusSession _openSession(DateTime startedAt) => FocusSession(
      id: 'open',
      userId: 'u',
      startedAt: startedAt.toUtc().toIso8601String(),
      endedAt: null,
      currentTaskId: null,
    );

Todo _todo() => Todo(
      id: 't',
      title: 'A next action',
      createdAt: DateTime(2026, 1, 1),
      intent: 'next',
      userId: 'u',
    );

/// No stored preferences: the Evening Shutdown facts read the last available
/// time from them, and the real provider would open a database.
class _EmptyPreferences extends SyncedPreferencesNotifier {
  @override
  Future<SyncedPreferences> build() async => const SyncedPreferences({});
}

ProviderContainer _makeContainer({
  required DateTime now,
  TimeOfDay planningTime = const TimeOfDay(hour: 8, minute: 0),
  TimeOfDay shutdownTime = const TimeOfDay(hour: 18, minute: 0),
  bool qualifying = false,
  FocusSession? activeSession,
  bool hasItems = true,
  bool nextEmpty = false,
}) {
  return ProviderContainer(overrides: [
    clockProvider.overrideWithValue(() => now),
    nudgeBoundaryTickProvider.overrideWithValue(0),
    syncedPreferencesProvider.overrideWith(_EmptyPreferences.new),
    focusSessionPlanningSettingsProvider
        .overrideWith(() => _StubPlanningSettings(planningTime)),
    shutdownSettingsProvider
        .overrideWith(() => _StubShutdownSettings(shutdownTime)),
    qualifyingSessionTodayProvider.overrideWith((ref) => Stream.value(qualifying)),
    activeSessionProvider.overrideWith((ref) => Stream.value(activeSession)),
    hasAnyItemProvider.overrideWith((ref) => Stream.value(hasItems)),
    inboxItemsProvider.overrideWith((ref) => Stream.value(const [])),
    unfilteredNextProvider
        .overrideWith((ref) => Stream.value(nextEmpty ? const [] : [_todo()])),
    ceremonyInProgressForProvider.overrideWith((ref, r) => false),
  ]);
}

/// Keeps [ritual]'s Cadence Trigger (and its transitive async deps) subscribed
/// so the overridden `Stream.value` providers emit, pumps the event loop, then
/// reads the resolved state. A live listener is required — `read` alone does
/// not hold the subscription, leaving StreamProviders stuck in loading.
Future<TriggerState> _readTrigger(
    ProviderContainer c, RitualId ritual) async {
  // Hold a live listener so the StreamProviders stay subscribed (read alone
  // does not), then pump the event queue. The trigger reads its async deps
  // sequentially — each emission triggers a recompute that starts the next
  // dep loading — so several turns are needed for the whole chain to resolve.
  final sub = c.listen(cadenceTriggerProvider(ritual), (_, _) {});
  addTearDown(sub.close);
  await pumpEventQueue(times: 30);
  return c.read(cadenceTriggerProvider(ritual));
}

void main() {
  group('Weekly Review Cadence Trigger', () {
    final due = DateTime(2026, 5, 8, 12);

    ProviderContainer container({
      required DateTime now,
      required DateTime? dueAt,
    }) {
      return ProviderContainer(overrides: [
        clockProvider.overrideWithValue(() => now),
        nudgeBoundaryTickProvider.overrideWithValue(0),
        weeklyReviewDueAtProvider.overrideWithValue(dueAt),
        ceremonyInProgressForProvider.overrideWith((ref, r) => false),
      ]);
    }

    test('idle before the review falls due', () async {
      final c = container(
          now: due.subtract(const Duration(hours: 1)), dueAt: due);
      addTearDown(c.dispose);
      expect((await _readTrigger(c, RitualId.weeklyReview)).isFiring, isFalse);
    });

    test('on the due day the edge is the due instant', () async {
      final c = container(
          now: due.add(const Duration(hours: 3)), dueAt: due);
      addTearDown(c.dispose);
      final trigger = await _readTrigger(c, RitualId.weeklyReview);
      expect(trigger.isFiring, isTrue);
      expect(trigger.firingSince, due);
    });

    for (final days in [1, 3, 12]) {
      test('$days day(s) late the edge is the start of today', () async {
        final now = due.add(Duration(days: days, hours: 3));
        final c = container(now: now, dueAt: due);
        addTearDown(c.dispose);
        final trigger = await _readTrigger(c, RitualId.weeklyReview);
        expect(trigger.isFiring, isTrue);
        expect(trigger.firingSince, DateTime(now.year, now.month, now.day));
      });
    }

    test('a swipe holds for the day and the next day releases it', () async {
      final now = due.add(const Duration(days: 2, hours: 3));
      final c = container(now: now, dueAt: due);
      addTearDown(c.dispose);
      final edge = (await _readTrigger(c, RitualId.weeklyReview)).firingSince;
      final swipedAt = now.add(const Duration(hours: 1));
      expect(
          nudgeVisibleAt(swipedAt, edge, NudgeState(dismissedAt: swipedAt), null),
          isFalse);
      final tomorrow = DateTime(now.year, now.month, now.day + 1);
      final c2 = container(
          now: tomorrow.add(const Duration(hours: 9)), dueAt: due);
      addTearDown(c2.dispose);
      final nextEdge =
          (await _readTrigger(c2, RitualId.weeklyReview)).firingSince;
      expect(
          nudgeVisibleAt(tomorrow.add(const Duration(hours: 9)), nextEdge,
              NudgeState(dismissedAt: swipedAt), null),
          isTrue);
    });
  });

  group('Weekly Review Unfinished Trigger', () {
    ProviderContainer container({
      required DateTime? leftAt,
      required DateTime now,
    }) {
      return ProviderContainer(overrides: [
        clockProvider.overrideWithValue(() => now),
        nudgeBoundaryTickProvider.overrideWithValue(0),
        unfinishedReviewLeftAtProvider.overrideWith(() => _StubLeftAt(leftAt)),
        cadenceTriggerProvider.overrideWith((ref, r) => TriggerState.idle),
        contentStateTriggerProvider.overrideWith((ref, r) => TriggerState.idle),
        // Daily Planning's and Evening Shutdown's own Unfinished Trigger reads
        // the live session stream; this group is about the Weekly Review's.
        unfinishedCeremonyTriggerProvider
            .overrideWith((ref, r) => TriggerState.idle),
      ]);
    }

    test('idle when no session is unfinished', () {
      final c = container(leftAt: null, now: DateTime(2026, 5, 20, 10));
      addTearDown(c.dispose);
      expect(c.read(unfinishedReviewTriggerProvider).isFiring, isFalse);
    });

    test('fires from the instant the session was left', () {
      final leftAt = DateTime(2026, 5, 20, 9, 30);
      final c = container(leftAt: leftAt, now: DateTime(2026, 5, 20, 10));
      addTearDown(c.dispose);
      final trigger = c.read(unfinishedReviewTriggerProvider);
      expect(trigger.isFiring, isTrue);
      expect(trigger.firingSince, leftAt);
    });

    test('a swipe earlier the same day does not hide a later unfinished review',
        () {
      final leftAt = DateTime(2026, 5, 20, 9, 30);
      final c = container(leftAt: leftAt, now: DateTime(2026, 5, 20, 10));
      addTearDown(c.dispose);
      final edge = c.read(unfinishedReviewTriggerProvider).firingSince;
      expect(
        nudgeVisibleAt(DateTime(2026, 5, 20, 10), edge,
            NudgeState(dismissedAt: DateTime(2026, 5, 20, 8)), null),
        isTrue,
      );
    });

    test('left yesterday, the edge is the start of today', () {
      final c = container(
          leftAt: DateTime(2026, 5, 19, 22), now: DateTime(2026, 5, 20, 10));
      addTearDown(c.dispose);
      expect(c.read(unfinishedReviewTriggerProvider).firingSince,
          DateTime(2026, 5, 20));
    });

    test('every Ritual carries a Cadence, a content-state and an Unfinished '
        'Trigger', () {
      final c = container(
          leftAt: DateTime(2026, 5, 20, 9), now: DateTime(2026, 5, 20, 10));
      addTearDown(c.dispose);
      for (final ritual in RitualId.values) {
        expect(c.read(triggersForRitualProvider(ritual)), hasLength(3));
      }
    });
  });

  group('Daily Planning Cadence Trigger — ES-anchor attribution', () {
    test('idle before today\'s DPR anchor (no pre-anchor nagging)', () async {
      final c = _makeContainer(now: DateTime(2026, 5, 20, 7, 0));
      addTearDown(c.dispose);
      expect((await _readTrigger(c, RitualId.dailyPlanning)).isFiring, isFalse);
    });

    test('fires past the anchor with no qualifying session', () async {
      final c = _makeContainer(now: DateTime(2026, 5, 20, 9, 0));
      addTearDown(c.dispose);
      final t = await _readTrigger(c, RitualId.dailyPlanning);
      expect(t.isFiring, isTrue);
      // firingSince = later of today's DPR anchor (08:00) and last ES anchor
      // (yesterday 18:00) = today 08:00.
      expect(t.firingSince, DateTime(2026, 5, 20, 8, 0));
    });

    test('suppressed while a qualifying session exists (early 07:30 start)',
        () async {
      // Session opened 07:30 today qualifies (after yesterday's ES anchor);
      // clock 10:00, DPR anchor 08:00. No DPR nudge.
      final c = _makeContainer(
        now: DateTime(2026, 5, 20, 10, 0),
        qualifying: true,
        activeSession: _openSession(DateTime(2026, 5, 20, 7, 30)),
      );
      addTearDown(c.dispose);
      expect((await _readTrigger(c, RitualId.dailyPlanning)).isFiring, isFalse);
    });

    test('stays idle overnight after a completed plan+shutdown (past ES anchor)',
        () async {
      // Planned 08:30, shut down 18:10; clock 18:30. The closed session started
      // before today's 18:00 ES anchor, so it no longer qualifies — but the
      // next planning period only opens at the next DPR anchor, so DPR is idle.
      final c = _makeContainer(
        now: DateTime(2026, 5, 20, 18, 30),
        planningTime: const TimeOfDay(hour: 8, minute: 30),
        qualifying: false,
        activeSession: null,
      );
      addTearDown(c.dispose);
      final t = await _readTrigger(c, RitualId.dailyPlanning);
      expect(t.isFiring, isFalse);
    });

    test('defers (idle) while content is empty', () async {
      final c = _makeContainer(
        now: DateTime(2026, 5, 20, 9, 0),
        nextEmpty: true, // inbox already empty
      );
      addTearDown(c.dispose);
      expect((await _readTrigger(c, RitualId.dailyPlanning)).isFiring, isFalse);
    });
  });

  group('Session left open from an earlier day — only ES fires', () {
    test('in the Day: Plan your day is hidden, Evening Shutdown fires',
        () async {
      final c = _makeContainer(
        now: DateTime(2026, 5, 20, 9, 0),
        qualifying: false,
        activeSession: _openSession(DateTime(2026, 5, 19, 9, 0)),
      );
      addTearDown(c.dispose);

      final dpr = await _readTrigger(c, RitualId.dailyPlanning);
      final es = await _readTrigger(c, RitualId.eveningShutdown);
      expect(dpr.isFiring, isFalse);
      expect(es.isFiring, isTrue);
      expect(es.firingSince, DateTime(2026, 5, 20, 8, 0),
          reason: 'raised again at the planning time');
    });

    test('past both anchors: DPR idle (past ES anchor) AND ES fires', () async {
      // Session opened yesterday, still open; clock 18:30 today; anchors 08:00
      // / 18:00. It started before today\'s ES anchor, so does not qualify.
      final c = _makeContainer(
        now: DateTime(2026, 5, 20, 18, 30),
        qualifying: false,
        activeSession: _openSession(DateTime(2026, 5, 19, 9, 0)),
      );
      addTearDown(c.dispose);

      final dpr = await _readTrigger(c, RitualId.dailyPlanning);
      final es = await _readTrigger(c, RitualId.eveningShutdown);
      expect(dpr.isFiring, isFalse,
          reason: 'DPR stays idle from the ES anchor to the next DPR anchor');
      expect(es.isFiring, isTrue, reason: 'session open past shutdown anchor');
      // ES leads DPR in the queue — pinned by ritual_test / nudge_provider_test
      // ("Shutdown wins", ADR-0020).
      expect(RitualId.eveningShutdown.priority,
          greaterThan(RitualId.dailyPlanning.priority));
    });
  });

  group('Evening Shutdown Cadence Trigger — unchanged', () {
    test('idle with no active session even past the anchor', () async {
      final c = _makeContainer(
        now: DateTime(2026, 5, 20, 19, 0),
        activeSession: null,
      );
      addTearDown(c.dispose);
      expect((await _readTrigger(c, RitualId.eveningShutdown)).isFiring, isFalse);
    });

    test('idle with an active session before the anchor', () async {
      final c = _makeContainer(
        now: DateTime(2026, 5, 20, 10, 0),
        activeSession: _openSession(DateTime(2026, 5, 20, 8, 0)),
      );
      addTearDown(c.dispose);
      expect((await _readTrigger(c, RitualId.eveningShutdown)).isFiring, isFalse);
    });

    test('fires with an active session past the anchor', () async {
      final c = _makeContainer(
        now: DateTime(2026, 5, 20, 18, 30),
        qualifying: true,
        activeSession: _openSession(DateTime(2026, 5, 20, 8, 0)),
      );
      addTearDown(c.dispose);
      final t = await _readTrigger(c, RitualId.eveningShutdown);
      expect(t.isFiring, isTrue);
      expect(t.firingSince, DateTime(2026, 5, 20, 18, 0));
    });
  });
}
