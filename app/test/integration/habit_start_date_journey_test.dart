/// Journey: the start date of a Habit's repeat rule (#1303).
///
/// The real Habit screens inside the real app shell, over a real in-memory
/// database: a start date picked in the Repeat sheet reaches the commitment
/// it is written on, and the days before it keep the rule they had.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/daos/habit_dao.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/habit_commitment.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/current_location_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/screens/habits/habit_detail_pane.dart';
import 'package:jeeves/screens/habits/habits_screen.dart';

import '../helpers/fake_location_source.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// The user is somewhere else: far outside every Place in this test.
const _elsewhere = (latitudeDegrees: 52.0, longitudeDegrees: 4.0);

/// A Monday, so the calendar weeks and the picked week are easy to read.
final _now = DateTime(2026, 11, 16, 9);
final _today = habitDayKey(_now);

Future<void> _settle(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;
  late GoRouter router;
  late FakeLocationSource location;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    location = FakeLocationSource()..freshPoint = _elsewhere;
  });

  tearDown(() async {
    router.dispose();
    await location.dispose();
    await db.close();
  });

  Future<String> seed(
    String title, {
    HabitCommitmentDraft commitment = defaultNewHabitCommitment,
    String? chosenOn,
  }) {
    final day = chosenOn ?? _today;
    return db.habitDao.createHabit(
      userId: _userId,
      title: title,
      today: day,
      now: DateTime.parse('${day}T09:00:00'),
      firstCommitment: commitment,
    );
  }

  /// A Check-in that counts for [day].
  Future<void> checkIn(WidgetTester tester, String id, String day) async {
    await tester.runAsync(
      () => db.habitDao.addCheckIn(
        habitId: id,
        userId: _userId,
        countsForDay: day,
        now: DateTime.parse('${day}T08:00:00'),
      ),
    );
  }

  Future<void> openApp(WidgetTester tester, {String initial = '/habits'}) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => _now),
        locationSourceProvider.overrideWithValue(location),
        currentLocationProvider.overrideWith(
          () => FixedLocationNotifier(const LocationKnown(_elsewhere)),
        ),
      ],
    );
    router = GoRouter(
      initialLocation: initial,
      routes: [
        ShellRoute(
          builder: (_, _, child) => AppShell(child: child),
          routes: [
            GoRoute(path: '/habits', builder: (_, _) => const HabitsScreen()),
            GoRoute(
              path: '/habits/new',
              builder: (_, _) => const HabitDetailScreen(habitId: null),
            ),
            GoRoute(
              path: '/habits/:id',
              builder: (_, state) => HabitDetailScreen(
                habitId: state.pathParameters['id']!,
                justCreated: state.uri.queryParameters['new'] == '1',
              ),
            ),
          ],
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _settle(tester);
  }

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => pumpEventQueue());
    container.dispose();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
  }

  /// Picks a day of November 2026 in the date picker of the sheet.
  Future<void> pickStartDate(WidgetTester tester, {int day = 20}) async {
    await tester.tap(find.byKey(const Key('repeat_starts_on')));
    await _settle(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(DatePickerDialog),
        matching: find.text('$day'),
      ),
    );
    await _settle(tester);
    await tester.tap(find.text('OK'));
    await _settle(tester);
  }

  testWidgets('a start date picked for an existing Habit is written on the '
      'new commitment', (tester) async {
    final id = await seed('Read');
    await openApp(tester);
    try {
      await tester.tap(find.byKey(Key('habit_row_$id')));
      await _settle(tester);

      await tester.tap(find.byKey(const Key('habit_row_repeat')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('repeat_times_per_week')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('repeat_count')), '3');
      await tester.pump();
      await pickStartDate(tester);
      await tester.tap(find.byKey(const Key('habit_sheet_done')));
      await _settle(tester);

      final commitments = await tester.runAsync(
        () => db.habitDao.commitmentsFor(id),
      );
      expect(commitments, hasLength(2));
      expect(commitments!.first.startsOn, isNull);
      expect(commitments.last.repeatKind, HabitRepeatKind.timesPerWeek);
      expect(commitments.last.startsOn, '2026-11-20');
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('a Habit without a start date keeps the rule it had', (
    tester,
  ) async {
    final id = await seed('Read');
    await openApp(tester);
    try {
      await tester.tap(find.byKey(Key('habit_row_$id')));
      await _settle(tester);

      await tester.tap(find.byKey(const Key('habit_row_repeat')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('repeat_times_per_week')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('repeat_count')), '3');
      await tester.pump();
      // The field is there, and empty: the Habit keeps counting from the
      // day the rule was chosen.
      expect(find.byKey(const Key('repeat_starts_on')), findsOneWidget);
      await tester.tap(find.byKey(const Key('habit_sheet_done')));
      await _settle(tester);

      final commitments = await tester.runAsync(
        () => db.habitDao.commitmentsFor(id),
      );
      expect(commitments, hasLength(2));
      expect(commitments!.last.startsOn, isNull);
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('a new Habit keeps the start date it was given', (tester) async {
    await openApp(tester);
    try {
      await tester.tap(find.byKey(const Key('habits_add')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('habit_title')), 'Stretch');

      await tester.tap(find.byKey(const Key('habit_row_repeat')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('repeat_every_n_days')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('repeat_count')), '5');
      await tester.pump();
      await pickStartDate(tester);
      await tester.tap(find.byKey(const Key('habit_sheet_done')));
      await _settle(tester);

      await tester.tap(find.byKey(const Key('habit_title')));
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester, 12);

      final commitments = await tester.runAsync(
        () => db.select(db.habitCommitments).get(),
      );
      expect(commitments, hasLength(1));
      expect(
        commitments!.single.repeatKind,
        HabitRepeatKind.everyNDays.storedValue,
      );
      expect(commitments.single.intervalDays, 5);
      expect(commitments.single.startsOn, '2026-11-20');
      expect(find.textContaining('from Fri 20 Nov'), findsOneWidget,
          reason: 'the Repeat row says which day the rule counts from');
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('the start date field is hidden for the daily kinds', (
    tester,
  ) async {
    final id = await seed('Read');
    await openApp(tester);
    try {
      await tester.tap(find.byKey(Key('habit_row_$id')));
      await _settle(tester);

      await tester.tap(find.byKey(const Key('habit_row_repeat')));
      await _settle(tester);
      expect(find.byKey(const Key('repeat_starts_on')), findsNothing);

      await tester.tap(find.byKey(const Key('repeat_chosen_weekdays')));
      await _settle(tester);
      expect(find.byKey(const Key('repeat_starts_on')), findsNothing);

      await tester.tap(find.byKey(const Key('repeat_every_n_days')));
      await _settle(tester);
      expect(find.byKey(const Key('repeat_starts_on')), findsOneWidget);
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('switching the rule to every day drops the start date', (
    tester,
  ) async {
    final id = await seed('Read');
    await openApp(tester);
    try {
      await tester.tap(find.byKey(Key('habit_row_$id')));
      await _settle(tester);

      await tester.tap(find.byKey(const Key('habit_row_repeat')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('repeat_every_n_days')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('repeat_count')), '5');
      await tester.pump();
      await pickStartDate(tester);
      await tester.tap(find.byKey(const Key('repeat_every_day')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('habit_sheet_done')));
      await _settle(tester);

      final commitments = await tester.runAsync(
        () => db.habitDao.commitmentsFor(id),
      );
      expect(commitments!.last.repeatKind, HabitRepeatKind.everyDay);
      expect(commitments.last.startsOn, isNull);
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('changing the Check-in kind keeps the start date', (
    tester,
  ) async {
    final id = await seed(
      'Read',
      commitment: HabitCommitmentDraft(
        repeatKind: HabitRepeatKind.everyNDays,
        intervalDays: 5,
        startsOn: '2026-11-20',
      ),
    );
    await openApp(tester);
    try {
      await tester.tap(find.byKey(Key('habit_row_$id')));
      await _settle(tester);

      await tester.tap(find.byKey(const Key('habit_row_checkin')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('habit_sheet_done')));
      await _settle(tester);

      final commitments = await tester.runAsync(
        () => db.habitDao.commitmentsFor(id),
      );
      expect(commitments, hasLength(2));
      expect(commitments!.last.startsOn, '2026-11-20');
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('a start date waits for its day, and the next edit keeps it', (
    tester,
  ) async {
    final id = await seed('Read');
    await openApp(tester);
    try {
      await tester.tap(find.byKey(Key('habit_row_$id')));
      await _settle(tester);

      await tester.tap(find.byKey(const Key('habit_row_repeat')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('repeat_times_per_week')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('repeat_count')), '3');
      await tester.pump();
      await pickStartDate(tester);
      await tester.tap(find.byKey(const Key('habit_sheet_done')));
      await _settle(tester);

      // The row shows the rule that waits, not the rule in force.
      expect(
        find.descendant(
          of: find.byKey(const Key('habit_row_repeat')),
          matching: find.textContaining('3 times a week'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('habit_row_repeat_note')),
        findsOneWidget,
        reason: 'the row says the rule waits for its start date',
      );

      // The old rule still governs today.
      var commitments = await tester.runAsync(
        () => db.habitDao.commitmentsFor(id),
      );
      expect(
        commitmentInForceOn(commitments!, '2026-11-16')?.startsOn,
        isNull,
      );

      // An edit before the start date keeps it.
      await tester.tap(find.byKey(const Key('habit_row_checkin')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('habit_sheet_done')));
      await _settle(tester);

      commitments = await tester.runAsync(
        () => db.habitDao.commitmentsFor(id),
      );
      expect(commitments, hasLength(3));
      expect(commitments!.last.startsOn, '2026-11-20');
      expect(commitments.last.repeatKind, HabitRepeatKind.timesPerWeek);
      // On its start date the rule in force is the one with the start date.
      expect(
        commitmentInForceOn(commitments, '2026-11-20')?.startsOn,
        '2026-11-20',
      );
      // The row still shows the rule that waits.
      expect(
        find.descendant(
          of: find.byKey(const Key('habit_row_repeat')),
          matching: find.textContaining('3 times a week'),
        ),
        findsOneWidget,
      );
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('a waiting rule can be cancelled, and it never governs', (
    tester,
  ) async {
    final id = await seed('Read');
    await openApp(tester);
    try {
      await tester.tap(find.byKey(Key('habit_row_$id')));
      await _settle(tester);

      // The user sets a start date: the rule waits for that day.
      await tester.tap(find.byKey(const Key('habit_row_repeat')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('repeat_times_per_week')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('repeat_count')), '3');
      await tester.pump();
      await pickStartDate(tester);
      await tester.tap(find.byKey(const Key('habit_sheet_done')));
      await _settle(tester);

      expect(
        find.byKey(const Key('habit_row_repeat_note')),
        findsOneWidget,
        reason: 'the row says the rule waits for its start date',
      );

      // Then the user changes their mind: every day after all.
      await tester.tap(find.byKey(const Key('habit_row_repeat')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('repeat_every_day')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('habit_sheet_done')));
      await _settle(tester);

      // The row shows the rule the user chose, and nothing waits any more.
      expect(
        find.descendant(
          of: find.byKey(const Key('habit_row_repeat')),
          matching: find.text('Every day'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('habit_row_repeat_note')), findsNothing);
      expect(find.textContaining('Applies from'), findsNothing);

      // The rule that was waiting never governs: on the day it would have
      // started, the Habit is held to every day.
      final commitments = await tester.runAsync(
        () => db.habitDao.commitmentsFor(id),
      );
      expect(
        commitmentInForceOn(commitments!, '2026-11-20')?.repeatKind,
        HabitRepeatKind.everyDay,
      );
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('a waiting rule can be moved to a later start date', (
    tester,
  ) async {
    final id = await seed('Read');
    await openApp(tester);
    try {
      await tester.tap(find.byKey(Key('habit_row_$id')));
      await _settle(tester);

      // The user sets a start date: the rule waits for that day.
      await tester.tap(find.byKey(const Key('habit_row_repeat')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('repeat_times_per_week')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('repeat_count')), '3');
      await tester.pump();
      await pickStartDate(tester);
      await tester.tap(find.byKey(const Key('habit_sheet_done')));
      await _settle(tester);

      // Then the user moves it: the rule waits for a later day.
      await tester.tap(find.byKey(const Key('habit_row_repeat')));
      await _settle(tester);
      await pickStartDate(tester, day: 25);
      await tester.tap(find.byKey(const Key('habit_sheet_done')));
      await _settle(tester);

      // The row shows the rule that waits, for its new day.
      expect(
        find.descendant(
          of: find.byKey(const Key('habit_row_repeat')),
          matching: find.textContaining('3 times a week'),
        ),
        findsOneWidget,
      );
      final note = tester.widget<Text>(
        find.byKey(const Key('habit_row_repeat_note')),
      );
      expect(note.data, contains('25 Nov'));

      final commitments = await tester.runAsync(
        () => db.habitDao.commitmentsFor(id),
      );
      expect(commitments, hasLength(3));
      // The rule that was waiting for the old day never governs: the rule
      // in force keeps governing until the new day.
      expect(
        commitmentInForceOn(commitments!, '2026-11-20')?.startsOn,
        isNull,
        reason: 'the rule in force is the one that had no start date',
      );
      expect(commitmentInForceOn(commitments, '2026-11-24')?.startsOn, isNull);
      // From the new day the moved rule governs.
      expect(
        commitmentInForceOn(commitments, '2026-11-25')?.startsOn,
        '2026-11-25',
      );
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('the Streak is the same before and after a start date is set', (
    tester,
  ) async {
    final id = await seed(
      'Read',
      commitment: HabitCommitmentDraft(
        repeatKind: HabitRepeatKind.timesPerWeek,
        timesPerPeriod: 3,
      ),
      chosenOn: '2026-11-02',
    );
    for (final day in const [
      '2026-11-02',
      '2026-11-04',
      '2026-11-06',
      '2026-11-09',
      '2026-11-11',
      '2026-11-13',
    ]) {
      await checkIn(tester, id, day);
    }
    await openApp(tester);
    try {
      await tester.tap(find.byKey(Key('habit_row_$id')));
      await _settle(tester);

      final before =
          tester.widget<Text>(find.byKey(const Key('habit_stat_streak')));
      expect(before.data, '2');

      await tester.tap(find.byKey(const Key('habit_row_repeat')));
      await _settle(tester);
      await pickStartDate(tester, day: 18);
      await tester.tap(find.byKey(const Key('habit_sheet_done')));
      await _settle(tester);

      final after =
          tester.widget<Text>(find.byKey(const Key('habit_stat_streak')));
      expect(after.data, before.data);
      expect(after.data, '2');

      // A second row is written; the first is untouched.
      final commitments = await tester.runAsync(
        () => db.habitDao.commitmentsFor(id),
      );
      expect(commitments, hasLength(2));
      expect(commitments!.first.startsOn, isNull);
      expect(commitments.last.startsOn, '2026-11-18');
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('a Habit that starts later says the day it begins', (
    tester,
  ) async {
    final id = await seed(
      'Read',
      commitment: HabitCommitmentDraft(
        repeatKind: HabitRepeatKind.timesPerWeek,
        timesPerPeriod: 3,
        startsOn: '2026-11-20',
      ),
    );
    await openApp(tester);
    try {
      await tester.tap(find.byKey(Key('habit_row_$id')));
      await _settle(tester);

      // No rule governs yet: the Habit waits for its start date.
      final commitments = await tester.runAsync(
        () => db.habitDao.commitmentsFor(id),
      );
      expect(commitmentInForceOn(commitments!, '2026-11-16'), isNull);

      // The weekly summary alone does not say when the Habit begins: it
      // names the weekdays the week runs, not the day it starts.
      expect(
        find.descendant(
          of: find.byKey(const Key('habit_row_repeat')),
          matching: find.textContaining('3 times a week'),
        ),
        findsOneWidget,
      );

      // The row says the day the Habit begins, and that nothing is due
      // before then: no rule is in force to stay.
      final note = tester.widget<Text>(
        find.byKey(const Key('habit_row_repeat_note')),
      );
      expect(note.data, contains('20 Nov'));
      expect(note.data, isNot(contains('the current rule stays')));
      expect(note.data, contains('Nothing is due before'));
    } finally {
      await closeApp(tester);
    }
  });

  testWidgets('the sheet\'s note follows the rule being chosen', (
    tester,
  ) async {
    final id = await seed(
      'Read',
      commitment: HabitCommitmentDraft(
        repeatKind: HabitRepeatKind.timesPerWeek,
        timesPerPeriod: 3,
        startsOn: '2026-11-20',
      ),
    );
    await openApp(tester);
    try {
      await tester.tap(find.byKey(Key('habit_row_$id')));
      await _settle(tester);

      await tester.tap(find.byKey(const Key('habit_row_repeat')));
      await _settle(tester);

      // The sheet opens on the rule that waits for its day.
      var note = tester.widget<Text>(
        find.byKey(const Key('habit_sheet_applies_note')),
      );
      expect(note.data, contains('20 Nov'));
      expect(note.data, isNot(contains('the current rule stays')));

      // The user moves the day: the note follows the tile.
      await pickStartDate(tester, day: 25);
      note = tester.widget<Text>(
        find.byKey(const Key('habit_sheet_applies_note')),
      );
      expect(note.data, contains('25 Nov'));
      expect(note.data, isNot(contains('20 Nov')));

      // The user clears the day: no day waits any more.
      await tester.tap(find.byKey(const Key('repeat_starts_on_clear')));
      await _settle(tester);
      note = tester.widget<Text>(
        find.byKey(const Key('habit_sheet_applies_note')),
      );
      expect(note.data, isNot(contains('25 Nov')));
      expect(note.data, isNot(contains('Nothing is due before')));

      // The user chooses another rule: the note names that rule's period.
      await tester.tap(find.byKey(const Key('repeat_every_day')));
      await _settle(tester);
      note = tester.widget<Text>(
        find.byKey(const Key('habit_sheet_applies_note')),
      );
      expect(note.data, contains('Applies from today'));
    } finally {
      await closeApp(tester);
    }
  });
}
