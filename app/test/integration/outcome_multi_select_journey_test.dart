/// Journey: long-press an Outcome on a list page, select several, and apply a
/// bulk Project, Tag and status change — against a real database and a
/// recording op-capture seam.
@TestOn('!browser')
library;

import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Action;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:jeeves/database/daos/tag_dao.dart' show todoTagIdFor;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/routing_kind.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/screens/done/done_screen.dart';
import 'package:jeeves/screens/next/next_screen.dart';
import 'package:jeeves/screens/trash/trash_screen.dart';
import 'package:jeeves/screens/waiting_for/waiting_for_screen.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/widgets/dotted_add_button.dart';
import 'package:jeeves/widgets/outcome_multi_select.dart';
import 'package:jeeves/widgets/tag_text.dart';
import 'package:jeeves/sync/domain_op_capture.dart';

import '../test_helpers.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}

/// A Drift query awaited directly inside `testWidgets` waits on a clock that
/// never ticks (docs/TESTING.md), so reads go through a real-async turn.
Future<T> _real<T>(WidgetTester tester, Future<T> Function() body) async =>
    (await tester.runAsync(body)) as T;

/// The `home` chip inside the Labels sheet's tag cloud.
final _homeChipInCloud = find.descendant(
    of: find.byKey(const Key('context_tag_picker_cloud')),
    matching: find.byKey(const Key('tag_chip_home')));

/// The state of the selection bar's own box: unchecked, the dash or ticked.
bool? _barBoxValue(WidgetTester tester) => tester
    .widget<Checkbox>(find.descendant(
        of: find.byKey(const Key('selection_bar_select_all')),
        matching: find.byType(Checkbox)))
    .value;

void main() {
  setUpAll(configureSqliteForTests);

  late RecordingDomainOpCapture capture;
  late GtdDatabase db;
  late String lastRoute;
  late ProviderContainer appContainer;

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    capture = RecordingDomainOpCapture();
    db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
    final seedTime = DateTime.utc(2026, 7, 28, 9);
    for (final id in ['o1', 'o2', 'o3']) {
      await db.todoDao.insertOutcome(
          id: id, title: 'Outcome $id', userId: 'local', now: seedTime);
      await db.todoDao.applyRouting(id,
          to: RoutingKind.nextAction, now: seedTime);
    }
    await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('home'),
        name: Value('home'),
        type: Value('context'),
        userId: Value('local')));
    await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('proj'),
        name: Value('Garden'),
        type: Value('project'),
        userId: Value('local')));
    await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('sam'),
        name: Value('Sam'),
        type: Value('person'),
        userId: Value('local')));
    capture.clear();
  });
  tearDown(() async => db.close());

  Future<void> pumpApp(WidgetTester tester,
      {String start = '/next',
      bool shell = false,
      // The app's clock, for the test that asserts on today.
      DateTime Function()? clock}) async {
    lastRoute = start;
    final router = GoRouter(
      initialLocation: start,
      routes: [
        ShellRoute(
          builder: (_, _, child) =>
              shell ? Scaffold(body: child) : child,
          routes: [
            GoRoute(path: '/next', builder: (_, _) => const NextScreen()),
            GoRoute(path: '/done', builder: (_, _) => const DoneScreen()),
            GoRoute(path: '/trash', builder: (_, _) => const TrashScreen()),
            GoRoute(
                path: '/waiting-for',
                builder: (_, _) => const WaitingForScreen()),
          ],
        ),
        GoRoute(
          path: '/task/:id',
          builder: (_, state) {
            lastRoute = '/task/${state.pathParameters['id']}';
            return Scaffold(body: Text('detail ${state.pathParameters['id']}'));
          },
        ),
      ],
    );
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      if (clock != null) clockProvider.overrideWithValue(clock),
    ]);
    addTearDown(container.dispose);
    appContainer = container;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ));
    await _settle(tester);
  }

  Future<Set<String>> tagIdsOf(WidgetTester tester, String todoId) =>
      _real(tester, () async {
        final rows = await (db.select(db.todoTags)
              ..where((tt) => tt.todoId.equals(todoId)))
            .get();
        return {for (final r in rows) r.tagId};
      });

  Future<Todo> row(WidgetTester tester, String id) => _real(
      tester,
      () => (db.select(db.todos)..where((t) => t.id.equals(id))).getSingle());

  testWidgets('select, set Project, add and remove a Tag, set status Someday',
      (tester) async {
    await pumpApp(tester);
    final before = await row(tester, 'o1');

    // Long-press enters selection with that Outcome; a tap toggles another and
    // does not navigate.
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(find.text('Outcome o2'));
    await _settle(tester);
    expect(find.text('2 selected'), findsOneWidget);
    // Navigate is the place page's own action, not a bulk action of the bar.
    expect(find.text('Navigate'), findsNothing);
    expect(lastRoute, '/next');

    // Set Project.
    await tester.tap(find.text('Folder'));
    await _settle(tester);
    // The picker says "folder". "Project" is now its own action on the bar, so
    // that button is the only place the word may show.
    final projectText =
        find.textContaining(RegExp('project', caseSensitive: false));
    expect(projectText, findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(OutcomeSelectionBar), matching: projectText),
        findsOneWidget);
    await tester.tap(find.text('Garden'));
    await _settle(tester);
    expect(await tagIdsOf(tester, 'o1'), {'proj'});
    expect(await tagIdsOf(tester, 'o2'), {'proj'});
    expect(await tagIdsOf(tester, 'o3'), isEmpty);
    final afterOrganising = await row(tester, 'o1');
    expect(afterOrganising.lastClarifiedAt, before.lastClarifiedAt);
    expect(afterOrganising.updatedAt, before.updatedAt);
    expect(capture.forCollection(todosCollection), isEmpty);
    expect(find.text('2 selected'), findsOneWidget);

    // Add a Tag, then remove it.
    await tester.tap(find.text('Labels'));
    await _settle(tester);
    // The same sheet as for one Outcome: it opens straight onto the
    // searchable cloud, with no dotted + to tap first, under the one title.
    expect(find.text('Edit Labels'), findsOneWidget);
    expect(find.byKey(const Key('context_tag_picker_cloud')), findsOneWidget);
    expect(find.byKey(const Key('tag_cloud_find_field')), findsOneWidget);
    expect(find.byType(DottedAddButton), findsNothing);
    // Tapping a Tag in the cloud applies it to every selected Outcome; a
    // second tap there removes it.
    await tester.tap(_homeChipInCloud);
    await _settle(tester);
    expect(await tagIdsOf(tester, 'o1'), {'proj', 'home'});
    expect(await tagIdsOf(tester, 'o2'), {'proj', 'home'});
    await tester.tap(_homeChipInCloud);
    await _settle(tester);
    expect(await tagIdsOf(tester, 'o1'), {'proj'});
    final tombstone = capture
        .forCollection(todoTagsCollection)
        .where((op) => op.tombstone && op.entityId == todoTagIdFor('o1', 'home'));
    expect(tombstone, hasLength(1));
    expect(capture.forCollection(todosCollection), isEmpty);
    await tester.tapAt(const Offset(5, 5)); // dismiss the sheet
    await _settle(tester);

    // Set status Someday: one todos op per Outcome, o3 untouched.
    capture.clear();
    await tester.tap(find.text('Status'));
    await _settle(tester);
    await tester.tap(find.text('Someday'));
    await _settle(tester);
    expect((await row(tester, 'o1')).intent, 'maybe');
    expect((await row(tester, 'o2')).intent, 'maybe');
    expect((await row(tester, 'o3')).intent, 'next');
    expect(
        {for (final op in capture.forCollection(todosCollection)) op.entityId},
        {'o1', 'o2'});
    // Both left the Next list, so the mode is over.
    expect(find.textContaining('selected'), findsNothing);
    expect(find.text('Outcome o3'), findsOneWidget);
  });

  testWidgets('an Outcome completed while the Status sheet is open stays Done '
      '(#1568)', (tester) async {
    await pumpApp(tester);
    // Two selected: with one, the bar closes when it completes and nothing
    // would be written either way.
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    await tester.tap(find.text('Outcome o2'));
    await _settle(tester);
    await tester.tap(find.text('Status'));
    await _settle(tester);

    await _real(tester, () => db.todoDao.markDone('o1'));
    await _settle(tester);
    final completed = await row(tester, 'o1');
    await tester.tap(find.text('Someday'));
    await _settle(tester);

    final o1 = await row(tester, 'o1');
    expect(o1.doneAt, completed.doneAt);
    expect(o1.intent, completed.intent);
    expect((await row(tester, 'o2')).intent, 'maybe');
  });

  testWidgets('bulk Waiting For asks who the Outcome waits on, and offers '
      'a follow-up date', (tester) async {
    await pumpApp(tester);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    await tester.tap(find.text('Outcome o2'));
    await _settle(tester);
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.text('Status'));
    await _settle(tester);
    await tester.tap(find.text('Waiting For'));
    await _settle(tester);

    // The Waiting For picker is open: a Person is required, and the
    // follow-up date is on offer.
    expect(find.byKey(const Key('follow-up-from')), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Done'))
            .onPressed,
        isNull);

    // With nobody ticked, Done does nothing at all.
    await tester.tap(find.widgetWithText(FilledButton, 'Done'));
    await _settle(tester);
    expect(find.widgetWithText(FilledButton, 'Done'), findsOneWidget);
    expect((await row(tester, 'o1')).intent, 'next');
    expect(await tagIdsOf(tester, 'o1'), isEmpty);

    // Tick Sam, then confirm.
    await tester.tap(find.text('Sam'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Done'));
    await _settle(tester);

    final waiting = await _real(
        tester, () => db.todoDao.watchPersonTagged().first);
    expect(waiting.map((t) => t.id).toSet(), {'o1', 'o2'});
    expect(await tagIdsOf(tester, 'o1'), {'sam'});
    expect(await tagIdsOf(tester, 'o2'), {'sam'});
    expect(await tagIdsOf(tester, 'o3'), isEmpty);
  });

  testWidgets('a bulk Waiting For writes the follow-up date on every '
      'Outcome\'s current Action', (tester) async {
    final now = DateTime(2026, 11, 23, 12);
    await pumpApp(tester, clock: () => now);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    await tester.tap(find.text('Outcome o2'));
    await _settle(tester);

    await tester.tap(find.text('Status'));
    await _settle(tester);
    await tester.tap(find.text('Waiting For'));
    await _settle(tester);
    await tester.tap(find.text('Sam'));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('follow-up-from')));
    await _settle(tester);
    // The date picker opens on today; OK keeps it.
    await tester.tap(find.text('OK'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Done'));
    await _settle(tester);

    final day = DateTime(now.year, now.month, now.day);
    for (final id in ['o1', 'o2']) {
      final action = await _real(tester, () => db.actionDao.getCurrentAction(id));
      expect(action, isNotNull, reason: id);
      expect(TimeContext.tryParse(action!.timeContext)?.fromDate, day,
          reason: id);
    }
  });

  testWidgets('a bulk follow-up date no Action can carry says so and writes '
      'nothing', (tester) async {
    await pumpApp(tester);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    await tester.tap(find.text('Outcome o2'));
    await _settle(tester);

    // o2 loses its title while the selection is open, as a sync write from
    // another device leaves it. With no Action and no title there is nothing
    // to carry a follow-up date.
    await _real(tester, () async {
      await (db.update(db.todos)..where((t) => t.id.equals('o2')))
          .write(const TodosCompanion(title: Value('')));
    });
    await _settle(tester);
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.text('Status'));
    await _settle(tester);
    await tester.tap(find.text('Waiting For'));
    await _settle(tester);
    await tester.tap(find.text('Sam'));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('follow-up-from')));
    await _settle(tester);
    await tester.tap(find.text('OK'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Done'));
    await _settle(tester);

    expect(
        find.text('An Outcome has no Action and no title, so the follow-up '
            'date cannot be saved. Nothing was changed.'),
        findsOneWidget);

    // The batch rolled back: nobody waits on Sam and no Action was minted.
    for (final id in ['o1', 'o2']) {
      expect(await tagIdsOf(tester, id), isEmpty, reason: id);
      expect(await _real(tester, () => db.actionDao.getCurrentAction(id)),
          isNull,
          reason: id);
    }
    expect((await row(tester, 'o1')).intent, 'next');
  });

  /// Refuses any write to o2's row, so a batch that reaches it fails after
  /// o1 has already been routed.
  Future<void> failWritesToO2(WidgetTester tester) => _real(
      tester,
      () => db.customStatement(
          'CREATE TRIGGER todos_route_fails BEFORE UPDATE ON todos '
          "WHEN OLD.id = 'o2' "
          "BEGIN SELECT RAISE(ABORT, 'todos is unwritable'); END"));

  testWidgets('a bulk status change that fails to save says so, and can be '
      'chosen again', (tester) async {
    await pumpApp(tester);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    await tester.tap(find.text('Outcome o2'));
    await _settle(tester);
    await failWritesToO2(tester);

    await tester.tap(find.text('Status'));
    await _settle(tester);
    await tester.tap(find.text('Someday'));
    await _settle(tester);

    expect(
        find.text('Operation failed. Please try again.'), findsOneWidget);
    for (final id in ['o1', 'o2']) {
      expect((await row(tester, id)).intent, 'next', reason: id);
    }
    expect(find.text('2 selected'), findsOneWidget);

    await _real(tester,
        () => db.customStatement('DROP TRIGGER todos_route_fails'));
    await tester.tap(find.text('Status'));
    await _settle(tester);
    await tester.tap(find.text('Someday'));
    await _settle(tester);
    for (final id in ['o1', 'o2']) {
      expect((await row(tester, id)).intent, 'maybe', reason: id);
    }
  });

  testWidgets('a bulk Waiting For that fails to save keeps every Outcome\'s '
      'People', (tester) async {
    await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('kim'),
        name: Value('Kim'),
        type: Value('person'),
        userId: Value('local')));
    await db.tagDao.assignTag('o1', 'sam', 'local');
    await db.tagDao.assignTag('o2', 'sam', 'local');
    await pumpApp(tester, start: '/waiting-for');
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    await tester.tap(find.text('Outcome o2'));
    await _settle(tester);
    await failWritesToO2(tester);

    await tester.tap(find.text('Status'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(ListTile, 'Waiting For'));
    await _settle(tester);
    await tester.tap(find.text('Kim'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Done'));
    await _settle(tester);

    expect(
        find.text('Operation failed. Please try again.'), findsOneWidget);
    for (final id in ['o1', 'o2']) {
      expect(await tagIdsOf(tester, id), {'sam'}, reason: id);
      expect((await row(tester, id)).intent, 'next', reason: id);
    }
  });

  testWidgets('a bulk Waiting For for a Person deleted meanwhile asks to '
      'choose again', (tester) async {
    await pumpApp(tester);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    await tester.tap(find.text('Outcome o2'));
    await _settle(tester);
    await tester.tap(find.text('Status'));
    await _settle(tester);
    await tester.tap(find.text('Waiting For'));
    await _settle(tester);
    await tester.tap(find.text('Sam'));
    await _settle(tester);
    // Sync deletes the Person underneath the open picker.
    await _real(tester, () => db.tagDao.deleteTag('sam'));
    await _settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Done'));
    await _settle(tester);

    expect(find.text('That Person no longer exists. Choose again.'),
        findsOneWidget);
    expect(find.text('Operation failed. Please try again.'), findsNothing);
    for (final id in ['o1', 'o2']) {
      expect(await tagIdsOf(tester, id), isEmpty, reason: id);
    }
  });

  group('bulk Waiting For over named time windows (#1579)', () {
    final line = find.byKey(const Key('follow-up-replaces-time-window'));

    // Open all week, so the time gate never hides a row from the Next list.
    final allWeek = jsonEncode([
      for (var day = 1; day <= 7; day++)
        {'day': day, 'start': '00:00', 'end': '23:59'},
    ]);

    setUp(() async {
      await db.into(db.timeWindows).insert(TimeWindowsCompanion(
            id: const Value('always'),
            userId: const Value('local'),
            name: const Value('Any time'),
            hours: Value(allWeek),
            createdAt: Value(DateTime.utc(2026, 7, 1)),
          ));
      for (final id in ['o1', 'o2']) {
        await seedCurrentAction(db, outcomeId: id, text: id, userId: 'local');
      }
    });

    Future<void> attach(String outcomeId) => (db.update(db.actions)
          ..where((a) => a.outcomeId.equals(outcomeId)))
        .write(const ActionsCompanion(timeWindowId: Value('always')));

    Future<void> openSheet(WidgetTester tester, List<String> ids) async {
      await pumpApp(tester);
      await tester.longPress(find.text('Outcome ${ids.first}'));
      await _settle(tester);
      for (final id in ids.skip(1)) {
        await tester.tap(find.text('Outcome $id'));
        await _settle(tester);
      }
      await tester.tap(find.text('Status'));
      await _settle(tester);
      await tester.tap(find.text('Waiting For'));
      await _settle(tester);
      await tester.tap(find.text('Sam'));
      await _settle(tester);
    }

    Future<void> confirm(WidgetTester tester, {required bool withDate}) async {
      if (withDate) {
        await tester.tap(find.byKey(const Key('follow-up-from')));
        await _settle(tester);
        await tester.tap(find.text('OK'));
        await _settle(tester);
      }
      await tester.tap(find.widgetWithText(FilledButton, 'Done'));
      await _settle(tester);
    }

    Future<Action?> action(WidgetTester tester, String id) =>
        _real(tester, () => db.actionDao.getCurrentAction(id));

    /// A window still on a row keeps the Next list's boundary timer armed, and
    /// the test binding refuses a timer that outlives the test.
    Future<void> closeApp(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      appContainer.dispose();
      await _settle(tester);
    }

    testWidgets('the sheet counts them, and a date replaces them',
        (tester) async {
      await attach('o1');
      await attach('o2');
      await openSheet(tester, ['o1', 'o2', 'o3']);
      expect(
          find.text('Setting a follow-up date replaces the time window on 2 '
              'of the selected Outcomes.'),
          findsOneWidget);

      await confirm(tester, withDate: true);

      for (final id in ['o1', 'o2', 'o3']) {
        final current = (await action(tester, id))!;
        expect(current.timeWindowId, isNull, reason: id);
        expect(TimeContext.tryParse(current.timeContext)?.fromDate, isNotNull,
            reason: id);
      }
      await closeApp(tester);
    });

    testWidgets('confirming without a date keeps them', (tester) async {
      await attach('o1');
      await attach('o2');
      await openSheet(tester, ['o1', 'o2', 'o3']);

      await confirm(tester, withDate: false);

      expect((await row(tester, 'o1')).intent, 'next');
      expect(await tagIdsOf(tester, 'o1'), {'sam'});
      for (final id in ['o1', 'o2']) {
        expect((await action(tester, id))!.timeWindowId, 'always', reason: id);
      }
      await closeApp(tester);
    });

    testWidgets('one selected Outcome: the line names the window',
        (tester) async {
      await attach('o1');
      await openSheet(tester, ['o1']);

      expect(
          find.text('Setting a follow-up date replaces the time window '
              '\u201cAny time\u201d.'),
          findsOneWidget);
      await closeApp(tester);
    });

    testWidgets('a window attached while the sheet is open changes nothing',
        (tester) async {
      await attach('o1');
      await openSheet(tester, ['o1', 'o2']);
      expect(line, findsOneWidget);
      await _real(tester, () => attach('o2'));

      await confirm(tester, withDate: true);

      expect(
          find.text('A time window changed on a selected Outcome. Nothing was '
              'changed. Choose again.'),
          findsOneWidget);
      for (final id in ['o1', 'o2']) {
        expect(await tagIdsOf(tester, id), isEmpty, reason: id);
        final current = (await action(tester, id))!;
        expect(current.timeWindowId, 'always', reason: id);
        expect(current.timeContext, isNull, reason: id);
      }
      expect(find.text('2 selected'), findsOneWidget);
      await closeApp(tester);
    });
  });

  group('bulk Waiting For over Outcomes that carry follow-up dates', () {
    // Future days: a follow-up date still to come keeps an Outcome off Next,
    // so these journeys start on Waiting For.
    final today = DateTime.now();
    final sooner = DateTime(today.year, today.month, today.day + 10);
    final later = DateTime(today.year, today.month, today.day + 20);

    /// Makes [id] wait on Sam, with a current Action carrying [date] — or, for
    /// a null [date], with no Action at all.
    Future<void> seedWait(String id, DateTime? date) async {
      await db.tagDao.assignTag(id, 'sam', 'local');
      if (date == null) return;
      await seedCurrentAction(db, outcomeId: id, text: id, userId: 'local');
      await db.actionDao
          .setTimeContext('action-$id', TimeContext.create(fromDate: date));
    }

    Future<DateTime?> followUpOf(WidgetTester tester, String id) async {
      final action =
          await _real(tester, () => db.actionDao.getCurrentAction(id));
      return TimeContext.tryParse(action?.timeContext)?.fromDate;
    }

    Future<void> openSheet(WidgetTester tester, List<String> ids) async {
      await pumpApp(tester, start: '/waiting-for');
      await tester.longPress(find.text('Outcome ${ids.first}'));
      await _settle(tester);
      for (final id in ids.skip(1)) {
        await tester.tap(find.text('Outcome $id'));
        await _settle(tester);
      }
      await tester.tap(find.text('Status'));
      await _settle(tester);
      // The screen behind says 'Waiting For' and 'Sam' too.
      await tester.tap(find.widgetWithText(ListTile, 'Waiting For'));
      await _settle(tester);
    }

    Finder onFollowUpRow(String label) => find.descendant(
        of: find.byKey(const Key('follow-up-from')),
        matching: find.text(label));

    Future<void> confirmWithSam(WidgetTester tester) async {
      await tester.tap(find.widgetWithText(CheckboxListTile, 'Sam'));
      await _settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Done'));
      await _settle(tester);
    }

    testWidgets('one Outcome with a date shows it', (tester) async {
      await seedWait('o1', sooner);
      await openSheet(tester, ['o1']);

      final localizations = MaterialLocalizations.of(
          tester.element(find.byKey(const Key('follow-up-from'))));
      expect(
          onFollowUpRow(
              'Follow up from ${localizations.formatShortMonthDay(sooner)}'),
          findsOneWidget);
    });

    testWidgets('different dates are said to differ and are left alone',
        (tester) async {
      await seedWait('o1', sooner);
      await seedWait('o2', later);
      await openSheet(tester, ['o1', 'o2']);

      expect(onFollowUpRow('Follow-up dates differ'), findsOneWidget);
      await confirmWithSam(tester);

      expect(await followUpOf(tester, 'o1'), sooner);
      expect(await followUpOf(tester, 'o2'), later);
      expect(find.textContaining('selected'), findsNothing);
    });

    testWidgets('clearing removes every date and mints no Action',
        (tester) async {
      await seedWait('o1', sooner);
      await seedWait('o2', later);
      await seedWait('o3', null);
      await openSheet(tester, ['o1', 'o2', 'o3']);

      await tester.tap(find.byKey(const Key('follow-up-clear')));
      await _settle(tester);
      await confirmWithSam(tester);

      expect(await followUpOf(tester, 'o1'), isNull);
      expect(await followUpOf(tester, 'o2'), isNull);
      expect(await _real(tester, () => db.actionDao.getCurrentAction('o3')),
          isNull);
    });

    testWidgets('clearing differing dates keeps a named time window',
        (tester) async {
      await db.into(db.timeWindows).insert(TimeWindowsCompanion(
            id: const Value('always'),
            userId: const Value('local'),
            name: const Value('Any time'),
            hours: Value(jsonEncode([
              for (var day = 1; day <= 7; day++)
                {'day': day, 'start': '00:00', 'end': '23:59'},
            ])),
            createdAt: Value(DateTime.utc(2026, 7, 1)),
          ));
      await seedWait('o1', sooner);
      await seedWait('o2', null);
      await seedCurrentAction(db, outcomeId: 'o2', text: 'o2', userId: 'local');
      await db.actionDao.setTimeWindow('action-o2', 'always');
      await openSheet(tester, ['o1', 'o2']);

      expect(onFollowUpRow('Follow-up dates differ'), findsOneWidget);
      expect(
          find.text('Setting a follow-up date replaces the time window '
              'on 1 of the selected Outcomes.'),
          findsOneWidget);

      await tester.tap(find.byKey(const Key('follow-up-clear')));
      await _settle(tester);
      await confirmWithSam(tester);

      expect(await followUpOf(tester, 'o1'), isNull);
      final windowed =
          await _real(tester, () => db.actionDao.getCurrentAction('o2'));
      expect(windowed!.timeWindowId, 'always');
      expect(windowed.timeContext, isNull);
      expect(find.text('2 selected'), findsNothing);

      // A window still on a row keeps a boundary timer armed.
      await tester.pumpWidget(const SizedBox());
      appContainer.dispose();
      await _settle(tester);
    });

    testWidgets('a date changed while the sheet is open refuses the clear',
        (tester) async {
      await seedWait('o1', sooner);
      await seedWait('o2', sooner);
      await openSheet(tester, ['o1', 'o2']);

      // A sync write from another device lands behind the open sheet.
      await _real(
          tester,
          () => db.actionDao.setTimeContext(
              'action-o2', TimeContext.create(fromDate: later)));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('follow-up-clear')));
      await _settle(tester);
      await confirmWithSam(tester);

      expect(
          find.text('A follow-up date changed. Nothing was saved. '
              'Choose again.'),
          findsOneWidget);
      expect(await followUpOf(tester, 'o1'), sooner);
      expect(await followUpOf(tester, 'o2'), later);
      expect(find.text('2 selected'), findsOneWidget);
    });
  });

  testWidgets('deselecting the last Outcome exits; back exits', (tester) async {
    await pumpApp(tester);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(find.text('Outcome o1'));
    await _settle(tester);
    expect(find.textContaining('selected'), findsNothing);

    await tester.longPress(find.text('Outcome o2'));
    await _settle(tester);
    expect(find.text('1 selected'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.textContaining('selected'), findsNothing);
    expect(find.text('Outcome o2'), findsOneWidget);
  });

  testWidgets('the bar\'s box selects every listed row; Deselect all exits',
      (tester) async {
    await pumpApp(tester);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    expect(find.text('1 selected'), findsOneWidget);
    // One of three: the dash, offering to select the rest.
    expect(_barBoxValue(tester), isNull);
    expect(find.text('Select all'), findsOneWidget);

    await tester.tap(find.byKey(const Key('selection_bar_select_all')));
    await _settle(tester);
    expect(find.text('3 selected'), findsOneWidget);
    expect(find.text('Deselect all'), findsOneWidget);
    // Every row is ticked: the bar\'s own box and one box per row.
    final boxes = tester.widgetList<Checkbox>(find.byType(Checkbox)).toList();
    expect(boxes, hasLength(4));
    expect(boxes.map((box) => box.value), everyElement(isTrue));

    // Deselect all clears the selection, writes nothing and ends the mode.
    capture.clear();
    await tester.tap(find.byKey(const Key('selection_bar_select_all')));
    await _settle(tester);
    expect(find.textContaining('selected'), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
    expect(lastRoute, '/next');
    expect(capture.recorded, isEmpty);
  });

  testWidgets('long-press on a Waiting For row enters selection',
      (tester) async {
    await db.tagDao.assignTag('o1', 'sam', 'local');
    await pumpApp(tester, start: '/waiting-for');
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    expect(find.text('1 selected'), findsOneWidget);
  });

  testWidgets('back exits selection under a ShellRoute', (tester) async {
    await pumpApp(tester, shell: true);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    expect(find.text('1 selected'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.textContaining('selected'), findsNothing);
  });

  testWidgets('the bar keeps count and all actions usable at 320 px',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpApp(tester);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('1 selected'), findsOneWidget);
    for (final label in ['Folder', 'Labels', 'Status', 'Select all']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    // "Deselect all" is wider than "Select all", and the bar still fits.
    await tester.tap(find.byKey(const Key('selection_bar_select_all')));
    await _settle(tester);
    expect(find.text('3 selected'), findsOneWidget);
    expect(find.text('Deselect all'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a Label on one selected Outcome only is not shown as applied',
      (tester) async {
    await db.tagDao.assignTag('o1', 'home', 'local');
    await pumpApp(tester);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    await tester.tap(find.text('Outcome o2'));
    await _settle(tester);
    await tester.tap(find.text('Labels'));
    await _settle(tester);
    expect(find.text('Edit Labels'), findsOneWidget);

    bool homeChipSelected() => tester.widget<TagText>(_homeChipInCloud).selected;

    // o1 carries the Label and o2 does not, so it is not on every selected
    // Outcome and the cloud does not show it as applied.
    expect(homeChipSelected(), isFalse);

    // One tap gives it to both; the chip then shows as applied.
    await tester.tap(_homeChipInCloud);
    await _settle(tester);
    expect(await tagIdsOf(tester, 'o1'), {'home'});
    expect(await tagIdsOf(tester, 'o2'), {'home'});
    expect(homeChipSelected(), isTrue);

    // A second tap takes it from both.
    await tester.tap(_homeChipInCloud);
    await _settle(tester);
    expect(await tagIdsOf(tester, 'o1'), isEmpty);
    expect(await tagIdsOf(tester, 'o2'), isEmpty);
    expect(homeChipSelected(), isFalse);
  });

  testWidgets(
      'a Label stays applied when a selected Outcome is deleted under the open '
      'sheet', (tester) async {
    await db.tagDao.assignTag('o1', 'home', 'local');
    await db.tagDao.assignTag('o2', 'home', 'local');
    await pumpApp(tester);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    await tester.tap(find.text('Outcome o2'));
    await _settle(tester);
    await tester.tap(find.text('Labels'));
    await _settle(tester);

    bool homeChipSelected() => tester.widget<TagText>(_homeChipInCloud).selected;
    expect(homeChipSelected(), isTrue);

    // Sync removes one of the selected Outcomes underneath the open sheet.
    await _real(tester, () => db.todoDao.deleteOutcome('o2'));
    await _settle(tester);
    expect(homeChipSelected(), isTrue);

    // The tap reaches the remove path for the surviving Outcome.
    await tester.tap(_homeChipInCloud);
    await _settle(tester);
    expect(await tagIdsOf(tester, 'o1'), isEmpty);
    expect(homeChipSelected(), isFalse);
  });

  for (final (closed, close) in <(String, Future<void> Function())>[
    ('completed', () => db.todoDao.markDone('o2')),
    (
      'trashed',
      () => db.todoDao.applyRouting('o2',
          to: RoutingKind.trash, now: DateTime.utc(2026, 7, 28, 10))
    ),
  ]) {
    testWidgets(
        'a Label can be added and removed after a selected Outcome is $closed '
        'under the open sheet', (tester) async {
      await pumpApp(tester);
      await tester.longPress(find.text('Outcome o1'));
      await _settle(tester);
      await tester.tap(find.text('Outcome o2'));
      await _settle(tester);
      await tester.tap(find.text('Labels'));
      await _settle(tester);

      bool homeChipSelected() =>
          tester.widget<TagText>(_homeChipInCloud).selected;

      // Sync closes one of the selected Outcomes underneath the open sheet.
      await _real(tester, close);
      await _settle(tester);

      await tester.tap(_homeChipInCloud);
      await _settle(tester);
      expect(await tagIdsOf(tester, 'o1'), {'home'});
      expect(await tagIdsOf(tester, 'o2'), isEmpty);
      expect(homeChipSelected(), isTrue);

      await tester.tap(_homeChipInCloud);
      await _settle(tester);
      expect(await tagIdsOf(tester, 'o1'), isEmpty);
      expect(homeChipSelected(), isFalse);
    });
  }

  testWidgets(
      'a selected Outcome completed under the open sheet keeps the Label it '
      'already carried', (tester) async {
    await db.tagDao.assignTag('o2', 'home', 'local');
    await pumpApp(tester);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    await tester.tap(find.text('Outcome o2'));
    await _settle(tester);
    await tester.tap(find.text('Labels'));
    await _settle(tester);

    bool homeChipSelected() => tester.widget<TagText>(_homeChipInCloud).selected;
    expect(homeChipSelected(), isFalse);

    await _real(tester, () => db.todoDao.markDone('o2'));
    await _settle(tester);

    await tester.tap(_homeChipInCloud);
    await _settle(tester);
    expect(await tagIdsOf(tester, 'o1'), {'home'});
    expect(homeChipSelected(), isTrue);

    await tester.tap(_homeChipInCloud);
    await _settle(tester);
    expect(await tagIdsOf(tester, 'o1'), isEmpty);
    expect(await tagIdsOf(tester, 'o2'), {'home'});
    expect(homeChipSelected(), isFalse);
  });

  testWidgets('a Labels sheet outliving its selection writes nothing',
      (tester) async {
    await pumpApp(tester);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    await tester.tap(find.text('Labels'));
    await _settle(tester);
    // Sync removes the only selected Outcome underneath the open sheet.
    await _real(tester, () => db.todoDao.deleteOutcome('o1'));
    await _settle(tester);
    capture.clear();
    await tester.tap(_homeChipInCloud);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(await tagIdsOf(tester, 'o1'), isEmpty);
    expect(capture.recorded, isEmpty);
  });

  testWidgets('a Project picker outliving its selection writes nothing',
      (tester) async {
    await pumpApp(tester);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    await tester.tap(find.text('Folder'));
    await _settle(tester);
    // Sync removes the only selected Outcome underneath the open picker.
    await _real(tester, () => db.todoDao.deleteOutcome('o1'));
    await _settle(tester);
    capture.clear();
    await tester.tap(find.text('Garden'));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(await tagIdsOf(tester, 'o1'), isEmpty);
    expect(capture.recorded, isEmpty);
  });

  testWidgets('creating a New project after the selection vanished writes nothing',
      (tester) async {
    await pumpApp(tester);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    await tester.tap(find.text('Folder'));
    await _settle(tester);
    await tester.tap(find.text('New folder'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField), 'Fresh');
    // Sync removes the only selected Outcome, disposing the picker, while
    // the dialog is still open.
    await _real(tester, () => db.todoDao.deleteOutcome('o1'));
    await _settle(tester);
    capture.clear();
    await tester.tap(find.text('Create'));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(await tagIdsOf(tester, 'o1'), isEmpty);
    expect(capture.forCollection(todoTagsCollection), isEmpty);
  });

  testWidgets('navigating away while a status batch writes does not throw',
      (tester) async {
    await pumpApp(tester);
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    await tester.tap(find.text('Status'));
    await _settle(tester);
    await tester.tap(find.text('Someday'));
    await tester.pump();
    GoRouter.of(tester.element(find.byType(Scaffold).first)).go('/done');
    await _settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the Trash list offers no selection', (tester) async {
    await _real(tester, () => db.todoDao.applyRouting('o1',
        to: RoutingKind.trash, now: DateTime.utc(2026, 7, 29, 9)));
    await pumpApp(tester, start: '/trash');
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    expect(find.textContaining('selected'), findsNothing);
  });

  testWidgets('the Done list offers no selection', (tester) async {
    await _real(tester, () => db.todoDao.applyRouting('o1',
        to: RoutingKind.done, now: DateTime.utc(2026, 7, 29, 9)));
    await pumpApp(tester, start: '/done');
    await tester.longPress(find.text('Outcome o1'));
    await _settle(tester);
    expect(find.textContaining('selected'), findsNothing);
  });

  testWidgets('an Outcome under two people counts once', (tester) async {
    await db.tagDao.upsertTag(const TagsCompanion(
        id: Value('kim'),
        name: Value('Kim'),
        type: Value('person'),
        userId: Value('local')));
    await db.tagDao.assignTag('o1', 'sam', 'local');
    await db.tagDao.assignTag('o1', 'kim', 'local');
    await pumpApp(tester, start: '/waiting-for');
    await tester.longPress(find.text('Outcome o1').first);
    await _settle(tester);
    expect(find.text('1 selected'), findsOneWidget);
    // The one Outcome is the whole list, so the box is ticked and offers to
    // deselect.
    expect(_barBoxValue(tester), isTrue);
    expect(find.text('Deselect all'), findsOneWidget);
    await tester.tap(find.byKey(const Key('selection_bar_select_all')));
    await _settle(tester);
    expect(find.textContaining('selected'), findsNothing);
  });
}
