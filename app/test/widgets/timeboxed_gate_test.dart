/// The gate before a Sprint started past a Timeboxed limit (issue #923).
///
/// The gate is exercised over a real in-memory database: the limit is
/// derived from the Action's estimate, its TimeLogs and its Sprints, so the
/// assertions read the same rows the app reads. The sheet is driven by taps
/// — confirm, dismiss, or raise the estimate — and what the guard does
/// afterwards is asserted against the rows it wrote.
library;

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/day_timeline.dart' show CarriedOnSprint;
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/day_timeline_provider.dart';
import 'package:jeeves/widgets/timeboxed_gate.dart';
import 'package:jeeves/widgets/timeboxed_limit_strip.dart';

import '../test_helpers.dart';

const _userId = 'local';

/// The instant the gate's clock reads, so the recorded carry-on is exact.
final _fixedNow = DateTime.now();

/// Lets the gate's real database reads and writes finish, then settles the
/// sheet's animation.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => pumpEventQueue());
  await tester.pumpAndSettle();
  await tester.pump();
}

/// The screen the tests drive: one button that asks the guard to start.
class _GateHarness extends ConsumerWidget {
  const _GateHarness({required this.onStart, this.capture});

  final VoidCallback onStart;

  /// Called with the screen's own context and ref when it builds, so a test
  /// can reach the guard after the screen has gone.
  final void Function(BuildContext context, WidgetRef ref)? capture;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    capture?.call(context, ref);
    return Scaffold(
      body: Center(
        child: ElevatedButton(
          key: const Key('open_gate'),
          onPressed: () {
            unawaited(
              guardSprintPastLimit(
                context,
                ref,
                outcomeId: 't1',
                start: () async => onStart(),
              ),
            );
          },
          child: const Text('open'),
        ),
      ),
    );
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;

  setUp(() async {
    db = GtdDatabase(NativeDatabase.memory());
    final now = DateTime.now().toUtc();
    await db.todoDao.insertOutcome(
      id: 't1',
      title: 'Write the report',
      userId: _userId,
      now: now,
    );
    await db.actionDao.setCurrentAction(
      't1',
      'Draft',
      timeEstimate: 30,
      now: now,
    );
  });
  tearDown(() async => db.close());

  Widget harness({
    required VoidCallback onStart,
    void Function(BuildContext context, WidgetRef ref)? capture,
  }) {
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => _fixedNow),
      ],
      child: MaterialApp(
        home: _GateHarness(onStart: onStart, capture: capture),
      ),
    );
  }

  /// Turns the current Action Timeboxed.
  Future<void> makeTimeboxed() async {
    await db.todoDao.updateFields(
      't1',
      timeboxed: true,
      now: DateTime.now().toUtc(),
    );
  }

  /// Logs [logged] minutes on the Action, ending just now.
  Future<void> logTime(Duration logged) async {
    final now = DateTime.now().toUtc();
    final opened = now.subtract(logged);
    await db.timeLogDao.openLog(taskId: 't1', userId: _userId, now: opened);
    await db.timeLogDao.closeLog(taskId: 't1', now: now);
  }

  /// Records a Sprint that started past the limit.
  Future<void> recordSprintPastLimit() async {
    await db.sprintDao.startSprint(
      taskId: 't1',
      userId: _userId,
      plannedDurationMinutes: 20,
      now: DateTime.now().toUtc().subtract(const Duration(minutes: 5)),
    );
  }

  Future<int?> storedEstimate() async =>
      (await db.todoDao.getTodo('t1'))?.timeEstimate;

  testWidgets('an Action that is not Timeboxed starts without asking', (
    tester,
  ) async {
    var started = false;
    await tester.pumpWidget(harness(onStart: () => started = true));

    await tester.tap(find.byKey(const Key('open_gate')));
    await settle(tester);

    expect(started, isTrue);
    expect(find.byKey(const Key('timeboxed_gate_stop')), findsNothing);
  });

  testWidgets('a limit that has not passed starts without asking', (
    tester,
  ) async {
    await makeTimeboxed();
    await logTime(const Duration(minutes: 10));
    var started = false;
    await tester.pumpWidget(harness(onStart: () => started = true));

    await tester.tap(find.byKey(const Key('open_gate')));
    await settle(tester);

    expect(started, isTrue);
    expect(find.byKey(const Key('timeboxed_gate_stop')), findsNothing);
  });

  testWidgets('a passed limit asks before the Sprint starts', (tester) async {
    await makeTimeboxed();
    await logTime(const Duration(minutes: 50));
    var started = false;
    await tester.pumpWidget(harness(onStart: () => started = true));

    await tester.tap(find.byKey(const Key('open_gate')));
    await settle(tester);

    expect(started, isFalse);
    expect(find.byKey(const Key('timeboxed_gate_stop')), findsOneWidget);
    expect(find.text('The limit has run its course, sir.'), findsOneWidget);
    expect(find.byType(TimeboxedLimitStrip), findsOneWidget);
    expect(find.text('Sprints past the limit so far: 0'), findsOneWidget);
  });

  testWidgets('"Right ho" starts nothing and asks what is next', (tester) async {
    await makeTimeboxed();
    await logTime(const Duration(minutes: 50));
    var started = false;
    await tester.pumpWidget(harness(onStart: () => started = true));

    await tester.tap(find.byKey(const Key('open_gate')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('timeboxed_gate_stop')));
    await settle(tester);

    // The gate closes, the Sprint does not start, and the "Approach stopped"
    // sheet opens: the approach stops at its limit and the user is asked what
    // is next for the Outcome (issue #49).
    expect(started, isFalse);
    expect(find.byKey(const Key('timeboxed_gate_stop')), findsNothing);
    expect(find.text('Approach stopped'), findsOneWidget);
    expect(find.text('Outcome achieved'), findsOneWidget);
    expect(find.text('More to do…'), findsOneWidget);
  });

  testWidgets('"Another sprint, regardless" asks once more, then starts', (
    tester,
  ) async {
    await makeTimeboxed();
    await logTime(const Duration(minutes: 50));
    var started = false;
    await tester.pumpWidget(harness(onStart: () => started = true));

    await tester.tap(find.byKey(const Key('open_gate')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('timeboxed_gate_regardless')));
    await settle(tester);

    // Asked once more: the Sprint has still not started.
    expect(started, isFalse);
    expect(find.byKey(const Key('timeboxed_gate_confirm')), findsOneWidget);
    expect(find.text('Once more, sir, to be certain.'), findsOneWidget);
    expect(find.text('Yes, another sprint'), findsOneWidget);

    await tester.tap(find.byKey(const Key('timeboxed_gate_confirm')));
    await settle(tester);

    expect(started, isTrue);
  });

  testWidgets('carrying on regardless leaves the estimate as it is', (
    tester,
  ) async {
    await makeTimeboxed();
    await logTime(const Duration(minutes: 50));
    await tester.pumpWidget(harness(onStart: () {}));

    await tester.tap(find.byKey(const Key('open_gate')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('timeboxed_gate_regardless')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('timeboxed_gate_confirm')));
    await settle(tester);

    expect(await storedEstimate(), 30);
  });

  testWidgets('"Never mind" at the second ask does not start the Sprint', (
    tester,
  ) async {
    await makeTimeboxed();
    await logTime(const Duration(minutes: 50));
    var started = false;
    await tester.pumpWidget(harness(onStart: () => started = true));

    await tester.tap(find.byKey(const Key('open_gate')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('timeboxed_gate_regardless')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('timeboxed_gate_cancel')));
    await settle(tester);

    expect(started, isFalse);
    expect(find.byKey(const Key('timeboxed_gate_confirm')), findsNothing);
  });

  testWidgets('"Raise the estimate…" opens the estimate sheet on the first '
      'step above the time logged', (tester) async {
    await makeTimeboxed();
    await logTime(const Duration(minutes: 50));
    await tester.pumpWidget(harness(onStart: () {}));

    await tester.tap(find.byKey(const Key('open_gate')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('timeboxed_gate_raise')));
    await settle(tester);

    expect(find.byKey(const Key('estimate_sheet_value')), findsOneWidget);
    // 50 minutes are logged, so the sheet opens on the step above that — not
    // on the step above the 30 minute estimate.
    expect(
      tester.widget<Text>(find.byKey(const Key('estimate_sheet_value'))).data,
      '1h',
    );
    expect(find.text('Logged so far: 50m, breaks included'), findsOneWidget);
  });

  testWidgets('ten hours logged is the top of the ladder, and cannot be '
      'raised past', (tester) async {
    await makeTimeboxed();
    await logTime(const Duration(hours: 10));
    await tester.pumpWidget(harness(onStart: () {}));

    await tester.tap(find.byKey(const Key('open_gate')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('timeboxed_gate_raise')));
    await settle(tester);

    // Ten hours is the top of the ladder, so there is no step above it: the
    // sheet opens on the top of the ladder and cannot be saved.
    expect(
      tester.widget<Text>(find.byKey(const Key('estimate_sheet_value'))).data,
      '10h',
    );
    expect(find.text('Logged so far: 10h, breaks included'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byKey(const Key('estimate_sheet_save')))
          .onPressed,
      isNull,
    );
    // There is nowhere to step up to either.
    expect(
      tester.widget<IconButton>(find.byKey(const Key('estimate_sheet_more')))
          .onPressed,
      isNull,
    );
    expect(
      find.text('Must be more than the 10h already logged.'),
      findsOneWidget,
    );

    // Cancel is the only way out of the sheet.
    await tester.tap(find.byKey(const Key('estimate_sheet_cancel')));
    await settle(tester);

    expect(find.byKey(const Key('estimate_sheet_value')), findsNothing);
    expect(find.byKey(const Key('timeboxed_gate_stop')), findsOneWidget);
    expect(await storedEstimate(), 30);
  });

  testWidgets('cancelling the estimate sheet returns to the gate', (
    tester,
  ) async {
    await makeTimeboxed();
    await logTime(const Duration(minutes: 50));
    var started = false;
    await tester.pumpWidget(harness(onStart: () => started = true));

    await tester.tap(find.byKey(const Key('open_gate')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('timeboxed_gate_raise')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('estimate_sheet_cancel')));
    await settle(tester);

    // Back at the gate, with the estimate untouched and no Sprint started.
    expect(find.byKey(const Key('timeboxed_gate_stop')), findsOneWidget);
    expect(find.byKey(const Key('estimate_sheet_value')), findsNothing);
    expect(await storedEstimate(), 30);
    expect(started, isFalse);
  });

  testWidgets('a raised estimate that is still short asks again, and does '
      'not start', (tester) async {
    await makeTimeboxed();
    await logTime(const Duration(minutes: 50));
    var started = false;
    await tester.pumpWidget(harness(onStart: () => started = true));

    await tester.tap(find.byKey(const Key('open_gate')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('timeboxed_gate_raise')));
    await settle(tester);
    // The sheet opened on the step above the 50 minutes logged: 60, which is
    // enough.
    expect(
      tester.widget<Text>(find.byKey(const Key('estimate_sheet_value'))).data,
      '1h',
    );

    // More work is logged while the sheet is up — a peer, or a stint that
    // ran on. The 60 minutes chosen a moment ago are short of it now.
    await tester.runAsync(() async {
      final now = DateTime.now().toUtc();
      await db.timeLogDao.openLog(
        taskId: 't1',
        userId: _userId,
        now: now.subtract(const Duration(minutes: 20)),
      );
      await db.timeLogDao.closeLog(taskId: 't1', now: now);
    });

    await tester.tap(find.byKey(const Key('estimate_sheet_save')));
    await settle(tester);

    expect(await storedEstimate(), 60);
    expect(started, isFalse);
    // The gate asks again, with the figures as they now stand.
    expect(find.byKey(const Key('timeboxed_gate_stop')), findsOneWidget);
    expect(find.text('Sprints past the limit so far: 0'), findsOneWidget);
  });

  testWidgets('a raised estimate that clears the limit starts the Sprint', (
    tester,
  ) async {
    await makeTimeboxed();
    await logTime(const Duration(minutes: 50));
    var started = false;
    await tester.pumpWidget(harness(onStart: () => started = true));

    await tester.tap(find.byKey(const Key('open_gate')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('timeboxed_gate_raise')));
    await settle(tester);
    // The sheet opened on the step above the 50 minutes logged: 60, and 50
    // minutes are logged — the limit is no longer passed.
    await tester.tap(find.byKey(const Key('estimate_sheet_save')));
    await settle(tester);

    expect(await storedEstimate(), 60);
    expect(started, isTrue);
  });

  testWidgets('the second Sprint past the limit is firmer', (tester) async {
    await makeTimeboxed();
    await logTime(const Duration(minutes: 50));
    await recordSprintPastLimit();
    var started = false;
    await tester.pumpWidget(harness(onStart: () => started = true));

    await tester.tap(find.byKey(const Key('open_gate')));
    await settle(tester);

    expect(started, isFalse);
    expect(
      find.text('That would be the second past the limit, sir.'),
      findsOneWidget,
    );
    expect(find.text('Sprints past the limit so far: 1'), findsOneWidget);
  });

  testWidgets('a sheet that goes without a choice leaves the gate open', (
    tester,
  ) async {
    await makeTimeboxed();
    await logTime(const Duration(minutes: 50));
    await tester.pumpWidget(harness(onStart: () {}));

    await tester.tap(find.byKey(const Key('open_gate')));
    await settle(tester);
    expect(find.byKey(const Key('timeboxed_gate_stop')), findsOneWidget);

    // The sheet goes without a choice — the screen is left, as it is when the
    // user walks away from it. The screen is taken down first, so the sheet
    // really goes: pumping the same harness again would leave it up, and the
    // assertion below would be about that sheet rather than a new one.
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
    expect(find.byKey(const Key('timeboxed_gate_stop')), findsNothing);

    // The gate asks again: a sheet that was never answered is not a gate that
    // has been shut.
    await tester.pumpWidget(harness(onStart: () {}));
    await tester.tap(find.byKey(const Key('open_gate')));
    await settle(tester);
    expect(find.byKey(const Key('timeboxed_gate_stop')), findsOneWidget);
  });

  testWidgets('a screen that has gone does not start the Sprint', (
    tester,
  ) async {
    var started = false;
    BuildContext? gateContext;
    WidgetRef? gateRef;
    await tester.pumpWidget(harness(
      onStart: () => started = true,
      capture: (context, ref) {
        gateContext = context;
        gateRef = ref;
      },
    ));

    // The screen is left while the gate is at work: the guard is asked from a
    // screen that is no longer there.
    await tester.pumpWidget(const SizedBox.shrink());

    await guardSprintPastLimit(
      gateContext!,
      gateRef!,
      outcomeId: 't1',
      start: () async => started = true,
    );

    // The Sprint does not start: the screen that would have started it is
    // gone, and a start would reach through a screen that is no longer there.
    expect(started, isFalse);
  });

  List<CarriedOnSprint> carriedOn(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byKey(const Key('open_gate'))))
          .read(carriedOnSprintsProvider);

  group('remembering a Sprint carried on past the limit', () {
    testWidgets('"regardless", confirmed, records one carry-on', (tester) async {
      await makeTimeboxed();
      await logTime(const Duration(minutes: 50));
      await tester.pumpWidget(harness(onStart: () {}));

      await tester.tap(find.byKey(const Key('open_gate')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('timeboxed_gate_regardless')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('timeboxed_gate_confirm')));
      await settle(tester);

      final recorded = carriedOn(tester);
      expect(recorded, hasLength(1));
      expect(recorded.single.outcomeId, 't1');
      expect(recorded.single.carriedOnAt, _fixedNow);
    });

    testWidgets('a saved raise that starts the Sprint records one carry-on', (
      tester,
    ) async {
      await makeTimeboxed();
      await logTime(const Duration(minutes: 50));
      await tester.pumpWidget(harness(onStart: () {}));

      await tester.tap(find.byKey(const Key('open_gate')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('timeboxed_gate_raise')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('estimate_sheet_more')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('estimate_sheet_save')));
      await settle(tester);

      expect(carriedOn(tester), hasLength(1));
    });

    testWidgets('"Right ho" and "Never mind" record nothing', (tester) async {
      await makeTimeboxed();
      await logTime(const Duration(minutes: 50));
      await tester.pumpWidget(harness(onStart: () {}));

      await tester.tap(find.byKey(const Key('open_gate')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('timeboxed_gate_stop')));
      await settle(tester);
      expect(carriedOn(tester), isEmpty);

      // "Right ho" opens the "Approach stopped" sheet; dismissing it without
      // a choice closes it and leaves everything as it was.
      expect(find.text('Approach stopped'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
      expect(find.text('Approach stopped'), findsNothing);

      await tester.tap(find.byKey(const Key('open_gate')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('timeboxed_gate_regardless')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('timeboxed_gate_cancel')));
      await settle(tester);
      expect(carriedOn(tester), isEmpty);
    });

    testWidgets('a start that throws records nothing', (tester) async {
      await makeTimeboxed();
      await logTime(const Duration(minutes: 50));
      BuildContext? gateContext;
      WidgetRef? gateRef;
      await tester.pumpWidget(harness(
        onStart: () {},
        capture: (context, ref) {
          gateContext = context;
          gateRef = ref;
        },
      ));

      // Called directly, so the error reaches this test rather than the zone.
      Object? error;
      unawaited(guardSprintPastLimit(
        gateContext!,
        gateRef!,
        outcomeId: 't1',
        start: () async => throw StateError('another Outcome is running'),
      ).catchError((Object e) {
        error = e;
        return null;
      }));
      await settle(tester);
      await tester.tap(find.byKey(const Key('timeboxed_gate_regardless')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('timeboxed_gate_confirm')));
      await settle(tester);

      expect(error, isA<StateError>());
      expect(carriedOn(tester), isEmpty);
    });

    testWidgets('a Sprint inside its limit records nothing', (tester) async {
      await makeTimeboxed();
      await tester.pumpWidget(harness(onStart: () {}));

      await tester.tap(find.byKey(const Key('open_gate')));
      await settle(tester);

      expect(carriedOn(tester), isEmpty);
    });
  });
}
