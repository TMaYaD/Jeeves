/// A change to a saved Habit that does not save is reported (issue #1558).
///
/// Over a real in-memory store whose triggers refuse the write, so the failure
/// is the store's own and the rows keep reading what is stored.
library;

import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/daos/habit_dao.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/habit_commitment.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/screens/habits/habit_copy.dart';
import 'package:jeeves/screens/habits/habit_detail_pane.dart';
import 'package:jeeves/widgets/tag_text.dart';

import '../helpers/fake_location_source.dart';
import '../test_helpers.dart';

/// Pumps bounded frames, letting the live store's real event loop answer
/// between them (docs/TESTING.md).
Future<void> _settle(WidgetTester tester, [int rounds = 6]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _settle(tester);
}

Future<void> _tapKey(WidgetTester tester, String key) =>
    _tap(tester, find.byKey(Key(key)));

/// What a field row reads: the title is the label, the trailing text the value.
String _rowValue(WidgetTester tester, String rowKey) {
  final texts = find.descendant(
    of: find.byKey(Key(rowKey)),
    matching: find.byType(Text),
  );
  return tester.widget<Text>(texts.last).data ?? '';
}

Finder _failedSave(String field) =>
    find.text("Couldn't save the $field. Try again.");

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late FakeLocationSource location;
  late String habitId;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    location = FakeLocationSource();
    final now = DateTime.now();
    habitId = await db.habitDao.createHabit(
      userId: 'local',
      title: 'Walk the dog',
      today: habitDayKey(now),
      now: now,
      firstCommitment: defaultNewHabitCommitment,
    );
  });

  tearDown(() async {
    await location.dispose();
    await db.close();
  });

  Future<void> seedArea(String id, String name) => db.into(db.tags).insert(
        TagsCompanion(
          id: Value(id),
          name: Value(name),
          type: const Value(habitAreaTagType),
          userId: const Value('local'),
        ),
      );

  /// What the Area picker reads.
  Finder areaReads(String name) => find.descendant(
        of: find.byKey(const Key('habit_area_picker')),
        matching: find.text(name),
      );

  /// Opens the saved Habit's detail, or a [draft]'s, and runs [body].
  Future<void> withDetail(
    WidgetTester tester,
    Future<void> Function() body, {
    bool draft = false,
  }) async {
    // Tall, so every row is on screen: a tap below the fold does nothing.
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      locationSourceProvider.overrideWithValue(location),
    ]);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: HabitDetailScreen(habitId: draft ? null : habitId),
        ),
      ),
    );
    try {
      await _settle(tester);
      await body();
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => pumpEventQueue());
      container.dispose();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  /// From here on the database refuses every [operation].
  Future<void> refuse(WidgetTester tester, String operation) =>
      tester.runAsync(
        () => db.customStatement(
          'CREATE TRIGGER refuse_write BEFORE $operation '
          "BEGIN SELECT RAISE(ABORT, 'the database is not writable'); END;",
        ),
      );

  /// From here on the database takes writes again.
  Future<void> allow(WidgetTester tester) => tester.runAsync(
        () => db.customStatement('DROP TRIGGER refuse_write'),
      );

  Future<Habit> stored(WidgetTester tester) async =>
      (await tester.runAsync(() => db.habitDao.habitById(habitId)))!;

  /// Past the life of one message, so a second one queued behind it would be
  /// on screen.
  Future<void> outlastMessage(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 5));
    await _settle(tester);
  }

  Future<void> submitTitle(WidgetTester tester, String title) async {
    await tester.enterText(find.byKey(const Key('habit_title')), title);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
  }

  Future<void> typeNotesAndLeaveField(WidgetTester tester, String notes) async {
    await tester.enterText(find.byKey(const Key('habit_notes')), notes);
    FocusManager.instance.primaryFocus?.unfocus();
    await _settle(tester);
  }

  testWidgets('a title that does not save is reported once', (tester) async {
    await withDetail(tester, () async {
      await refuse(tester, 'UPDATE ON habits');

      await submitTitle(tester, 'Walk both dogs');

      expect(_failedSave('title'), findsOneWidget);
      expect(find.text('Walk both dogs'), findsOneWidget);
      expect((await stored(tester)).title, 'Walk the dog');
      await outlastMessage(tester);
      expect(_failedSave('title'), findsNothing);

      await allow(tester);
      await tester.tap(find.byKey(const Key('habit_title')));
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
      expect((await stored(tester)).title, 'Walk both dogs');
      expect(_failedSave('title'), findsNothing);
    });
  });

  testWidgets('notes that do not save are reported', (tester) async {
    await withDetail(tester, () async {
      await refuse(tester, 'UPDATE ON habits');

      await typeNotesAndLeaveField(tester, 'Around the block');

      expect(_failedSave('notes'), findsOneWidget);
      expect(find.text('Around the block'), findsOneWidget);
      expect((await stored(tester)).notes, isNull);

      await allow(tester);
      await tester.tap(find.byKey(const Key('habit_notes')));
      await _settle(tester);
      FocusManager.instance.primaryFocus?.unfocus();
      await _settle(tester);
      expect((await stored(tester)).notes, 'Around the block');
    });
  });

  testWidgets('an empty title keeps its own message', (tester) async {
    await withDetail(tester, () async {
      await refuse(tester, 'UPDATE ON habits');

      await submitTitle(tester, '');

      expect(find.text(habitTitleEmptyMessage), findsOneWidget);
      expect(find.textContaining("Couldn't save"), findsNothing);
    });
  });

  Finder failedAction(String action) =>
      find.text("Couldn't $action. Try again.");

  Finder banner() => find.byKey(const Key('habit_flash_banner'));

  Future<List<HabitInactivePeriod>> inactivePeriods(WidgetTester tester) async =>
      (await tester.runAsync(
        () => db.select(db.habitInactivePeriods).get(),
      ))!;

  testWidgets('a pause that does not save is reported', (tester) async {
    await withDetail(tester, () async {
      await refuse(tester, 'INSERT ON habit_inactive_periods');

      await _tapKey(tester, 'habit_pause');
      await _tapKey(tester, 'habit_sheet_done');

      expect(failedAction('pause the Habit'), findsOneWidget);
      expect(banner(), findsNothing);
      expect(find.byKey(const Key('habit_pause')), findsOneWidget);
      expect(await inactivePeriods(tester), isEmpty);
    });
  });

  testWidgets('a resume that does not save is reported', (tester) async {
    final now = DateTime.now();
    await db.habitDao.pause(
      habitId: habitId,
      userId: 'local',
      today: habitDayKey(now),
      now: now,
    );
    await withDetail(tester, () async {
      await refuse(tester, 'UPDATE ON habit_inactive_periods');

      await _tapKey(tester, 'habit_resume');

      expect(failedAction('resume the Habit'), findsOneWidget);
      expect(banner(), findsNothing);
      expect(find.byKey(const Key('habit_resume')), findsOneWidget);
    });
  });

  testWidgets('an archive that does not save is reported', (tester) async {
    await withDetail(tester, () async {
      await refuse(tester, 'INSERT ON habit_inactive_periods');

      await _tapKey(tester, 'habit_archive');

      expect(failedAction('archive the Habit'), findsOneWidget);
      expect(banner(), findsNothing);
      expect(find.byKey(const Key('habit_archive')), findsOneWidget);
      expect(await inactivePeriods(tester), isEmpty);
    });
  });

  testWidgets('a restore that does not save is reported', (tester) async {
    final now = DateTime.now();
    await db.habitDao.archive(
      habitId: habitId,
      userId: 'local',
      today: habitDayKey(now),
      now: now,
    );
    await withDetail(tester, () async {
      await refuse(tester, 'UPDATE ON habit_inactive_periods');

      await _tapKey(tester, 'habit_restore');

      expect(failedAction('restore the Habit'), findsOneWidget);
      expect(banner(), findsNothing);
      expect(find.byKey(const Key('habit_restore')), findsOneWidget);
    });
  });

  testWidgets('a second tap on Archive is ignored, not reported', (
    tester,
  ) async {
    await withDetail(tester, () async {
      await tester.tap(find.byKey(const Key('habit_archive')));
      await tester.tap(find.byKey(const Key('habit_archive')));
      await _settle(tester);

      expect(await inactivePeriods(tester), hasLength(1));
      expect(find.byKey(const Key('habit_restore')), findsOneWidget);
      expect(find.textContaining("Couldn't"), findsNothing);
    });
  });

  testWidgets('Pause is ignored while an Archive is being saved', (
    tester,
  ) async {
    await withDetail(tester, () async {
      await tester.tap(find.byKey(const Key('habit_archive')));
      await tester.tap(find.byKey(const Key('habit_pause')));
      await _settle(tester);

      expect(find.byKey(const Key('habit_sheet_done')), findsNothing);
      expect(find.byKey(const Key('habit_restore')), findsOneWidget);
    });
  });

  Future<void> seedLabel() => db.into(db.tags).insert(
        const TagsCompanion(
          id: Value('ctx-errands'),
          name: Value('Errands'),
          type: Value('context'),
          userId: Value('local'),
        ),
      );

  Finder cloudTag(String name) =>
      find.byWidgetPredicate((w) => w is TagText && w.tag.name == name);

  /// The Labels message is on screen with nothing drawn over it, because the
  /// sheet that would hide it has closed.
  void expectFailedLabelsReported() {
    expect(_failedSave('Labels').hitTestable(), findsOneWidget);
    expect(find.text('Edit Labels'), findsNothing);
  }

  Future<void> createLabel(WidgetTester tester, String name) async {
    await _tapKey(tester, 'habit_row_labels');
    await tester.enterText(
      find.byKey(const Key('tag_cloud_find_field')),
      name,
    );
    await _settle(tester);
    await _tapKey(tester, 'tag_cloud_add_tag');
  }

  testWidgets('a Label that cannot be added is reported', (tester) async {
    await seedLabel();
    await withDetail(tester, () async {
      await refuse(tester, 'INSERT ON habit_tags');

      await _tapKey(tester, 'habit_row_labels');
      await _tap(tester, cloudTag('Errands'));

      expectFailedLabelsReported();
      expect(_rowValue(tester, 'habit_row_labels'), 'None');
    });
  });

  testWidgets('a Label that cannot be removed is reported', (tester) async {
    await seedLabel();
    await db.habitDao.assignLabel(
      habitId: habitId,
      userId: 'local',
      tagId: 'ctx-errands',
    );
    await withDetail(tester, () async {
      await refuse(tester, 'DELETE ON habit_tags');

      await _tapKey(tester, 'habit_row_labels');
      await _tap(tester, cloudTag('Errands'));

      expectFailedLabelsReported();
      expect(_rowValue(tester, 'habit_row_labels'), 'Errands');
    });
  });

  testWidgets('a new Label that cannot be created is reported', (tester) async {
    await withDetail(tester, () async {
      await refuse(tester, 'INSERT ON tags');

      await createLabel(tester, 'Garden');

      expectFailedLabelsReported();
      expect(_rowValue(tester, 'habit_row_labels'), 'None');
    });
  });

  testWidgets('a new Label that cannot be created for a draft is reported', (
    tester,
  ) async {
    await withDetail(tester, draft: true, () async {
      await refuse(tester, 'INSERT ON tags');

      await createLabel(tester, 'Garden');

      expectFailedLabelsReported();
      expect(_rowValue(tester, 'habit_row_labels'), 'None');
    });
  });

  testWidgets('a Label that cannot be added under the colour picker is reported',
      (tester) async {
    await seedLabel();
    await withDetail(tester, () async {
      await refuse(tester, 'INSERT ON habit_tags');
      await _tapKey(tester, 'habit_row_labels');

      // An open transaction keeps the Label write waiting.
      final release = Completer<void>();
      late Future<void> held;
      await tester.runAsync(() async {
        held = db.uncapturedTransaction(() => release.future);
      });
      await tester.tap(cloudTag('Errands'));
      await tester.pump();
      await tester.longPress(cloudTag('Errands'));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Color for @Errands'), findsOneWidget);

      await tester.runAsync(() async {
        release.complete();
        await held;
      });
      await _settle(tester);

      expect(find.text('Color for @Errands'), findsNothing);
      expectFailedLabelsReported();
      expect(find.byKey(const Key('habit_row_labels')), findsOneWidget);
    });
  });

  testWidgets('a repeat rule that does not save is reported', (tester) async {
    await withDetail(tester, () async {
      final before = _rowValue(tester, 'habit_row_repeat');
      await refuse(tester, 'UPDATE ON habits');

      await _tapKey(tester, 'habit_row_repeat');
      await _tapKey(tester, 'repeat_times_per_week');
      await tester.enterText(find.byKey(const Key('repeat_count')), '3');
      await _settle(tester);
      await _tapKey(tester, 'habit_sheet_done');

      expect(_failedSave('repeat rule'), findsOneWidget);
      expect(_rowValue(tester, 'habit_row_repeat'), before);
      final commitments = await tester.runAsync(
        () => db.habitDao.commitmentsFor(habitId),
      );
      expect(commitments, hasLength(1));
    });
  });

  testWidgets('a Check-in kind that does not save is reported', (tester) async {
    await withDetail(tester, () async {
      final before = _rowValue(tester, 'habit_row_checkin');
      await refuse(tester, 'UPDATE ON habits');

      await _tapKey(tester, 'habit_row_checkin');
      await _tapKey(tester, 'checkin_kind_measurable');
      await tester.enterText(find.byKey(const Key('checkin_unit')), 'pages');
      await tester.enterText(find.byKey(const Key('checkin_target')), '10');
      await _settle(tester);
      await _tapKey(tester, 'habit_sheet_done');

      expect(_failedSave('Check-in kind'), findsOneWidget);
      expect(_rowValue(tester, 'habit_row_checkin'), before);
    });
  });

  testWidgets('an Anchor that does not save is reported', (tester) async {
    await withDetail(tester, () async {
      await refuse(tester, 'UPDATE ON habits');

      await _tapKey(tester, 'habit_row_anchor');
      await _tapKey(tester, 'anchor_part_of_day');
      await _tapKey(tester, 'anchor_part_evening');
      await _tapKey(tester, 'habit_sheet_done');

      expect(_failedSave('Anchor'), findsOneWidget);
      expect(_rowValue(tester, 'habit_row_anchor'), 'None');
    });
  });

  testWidgets('a cancelled sheet reports nothing', (tester) async {
    await withDetail(tester, () async {
      await refuse(tester, 'UPDATE ON habits');

      await _tapKey(tester, 'habit_row_repeat');
      await _tapKey(tester, 'habit_sheet_cancel');

      expect(find.textContaining("Couldn't save"), findsNothing);
    });
  });

  testWidgets('an Area that does not save is reported', (tester) async {
    await seedArea('area-home', 'Home');
    await seedArea('area-work', 'Work');
    await db.habitDao.setArea(
      habitId: habitId,
      userId: 'local',
      areaTagId: 'area-home',
    );
    await withDetail(tester, () async {
      await refuse(tester, 'INSERT ON habit_tags');

      await _tapKey(tester, 'habit_area_picker');
      await _tap(tester, find.text('Work'));

      expect(_failedSave('Area'), findsOneWidget);
      expect(areaReads('Home'), findsOneWidget);
    });
  });

  testWidgets('a new Area that cannot be created is reported', (tester) async {
    await withDetail(tester, () async {
      await refuse(tester, 'INSERT ON tags');

      await _tapKey(tester, 'habit_area_picker');
      await _tap(tester, find.text('New Area'));
      await tester.enterText(find.byType(TextField).last, 'Garden');
      await _settle(tester);
      await _tap(tester, find.text('Create'));

      expect(_failedSave('Area'), findsOneWidget);
      expect(areaReads('Garden'), findsNothing);
    });
  });

  testWidgets('an energy level that does not save is reported', (tester) async {
    await withDetail(tester, () async {
      await refuse(tester, 'UPDATE ON habits');

      await _tapKey(tester, 'habit_row_energy');
      await _tap(tester, find.text('High'));

      expect(_failedSave('energy level'), findsOneWidget);
      expect(_rowValue(tester, 'habit_row_energy'), 'Not set');
    });
  });

  testWidgets('a time estimate that does not save is reported', (tester) async {
    await withDetail(tester, () async {
      await refuse(tester, 'UPDATE ON habits');

      await _tapKey(tester, 'habit_row_estimate');
      await _tapKey(tester, 'estimate_sheet_more');
      await _tapKey(tester, 'estimate_sheet_save');

      expect(_failedSave('time estimate'), findsOneWidget);
      // The sheet has closed, so the message is not hidden behind it.
      expect(find.byKey(const Key('estimate_sheet_save')), findsNothing);
      expect(_rowValue(tester, 'habit_row_estimate'), 'Not set');
    });
  });

  testWidgets('an estimate saved without being moved reports nothing', (
    tester,
  ) async {
    await withDetail(tester, () async {
      await refuse(tester, 'UPDATE ON habits');

      await _tapKey(tester, 'habit_row_estimate');
      await _tapKey(tester, 'estimate_sheet_save');

      expect(find.textContaining("Couldn't save"), findsNothing);
    });
  });
}
