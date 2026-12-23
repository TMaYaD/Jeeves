/// Journey: the bulk add page — fill a Folder or a Label from one
/// searchable, filterable list of open Outcomes.
///
/// The real page inside a real router, over a real in-memory database and a
/// recording op-capture seam.
@TestOn('!browser')
library;

import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:jeeves/database/daos/tag_dao.dart' show todoTagIdFor;
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/ritual.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/nudge_provider.dart';
import 'package:jeeves/providers/outcome_filter_provider.dart';
import 'package:jeeves/providers/tag_filter_provider.dart';
import 'package:jeeves/services/bulk_add_service.dart';
import 'package:jeeves/screens/app_shell.dart';
import 'package:jeeves/screens/bulk_add/bulk_add_screen.dart';
import 'package:jeeves/screens/project/project_screen.dart';
import 'package:jeeves/screens/tag_management/tag_management_screen.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/domain_op_capture.dart';
import 'package:jeeves/widgets/active_filter_bar.dart';
import 'package:jeeves/widgets/app_title_bar/app_title_bar.dart';

import '../test_helpers.dart';

const _userId = 'local';

Future<void> _settle(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _untilFound(
  WidgetTester tester,
  Finder finder, {
  int rounds = 20,
}) async {
  for (var i = 0; i < rounds && finder.evaluate().isEmpty; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(configureSqliteForTests);

  late RecordingDomainOpCapture capture;
  late GtdDatabase db;
  late ProviderContainer container;
  late GoRouter router;

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    capture = RecordingDomainOpCapture();
    db = GtdDatabase(NativeDatabase.memory(), opCapture: capture);
    for (final (id, name, type) in const [
      ('proj', 'Garden', 'project'),
      ('other', 'Kitchen', 'project'),
      ('home', 'Home', 'context'),
      ('sam', 'Sam', 'person'),
    ]) {
      await db.tagDao.upsertTag(TagsCompanion(
        id: Value(id),
        name: Value(name),
        type: Value(type),
        userId: const Value(_userId),
      ));
    }
    final now = DateTime.utc(2026, 7, 28, 9);
    Future<void> outcome(
      String id,
      String title, {
      String intent = 'next',
      bool done = false,
      String? energyLevel,
    }) async {
      await db.into(db.todos).insert(TodosCompanion(
            id: Value(id),
            title: Value(title),
            intent: Value(intent),
            doneAt: Value(done ? '2026-07-28T10:00:00.000Z' : null),
            energyLevel: Value(energyLevel),
            userId: const Value(_userId),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
    }

    await outcome('o1', 'Paint the fence', energyLevel: 'low');
    await outcome('o2', 'Order the seeds', intent: 'maybe');
    await outcome('o3', 'Fix the tap');
    await outcome('o4', 'Old chore', intent: 'trash');
    await outcome('o5', 'Finished chore', done: true);
    // o2 sits in another Folder; o3 already sits in the target.
    await db.tagDao.assignTag('o2', 'other', _userId);
    await db.tagDao.assignTag('o3', 'proj', _userId);
    // o3 carries the Label too, so the Label page has one Outcome that is
    // already in its target.
    await db.tagDao.assignTag('o3', 'home', _userId);

    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        // The Nudge queue would otherwise reach into the Trigger chain and
        // build a second store; an empty queue keeps the shell quiet.
        nudgeQueueProvider.overrideWith((ref) => const <RitualId>[]),
      ],
    );
    addTearDown(container.dispose);
    router = GoRouter(
      initialLocation: '/projects/proj',
      routes: [
        ShellRoute(
          builder: (_, _, child) => AppShell(child: child),
          routes: [
            GoRoute(
              path: '/projects/:id',
              builder: (_, state) =>
                  ProjectScreen(projectTagId: state.pathParameters['id']!),
            ),
          ],
        ),
        // The bulk add page sits outside the shell, as in router.dart.
        GoRoute(
          path: '/bulk-add/:tagId',
          builder: (_, state) => BulkAddScreen(
            targetTagId: state.pathParameters['tagId']!,
          ),
        ),
        // The management lists, outside the shell as in router.dart.
        for (final kind in TagManagementKind.values)
          GoRoute(
            path: kind.routePath,
            builder: (_, _) => TagManagementScreen(kind: kind),
          ),
      ],
    );
    addTearDown(router.dispose);
    capture.clear();
  });
  tearDown(() async => db.close());

  Future<void> openApp(WidgetTester tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await _settle(tester);
  }

  /// Opens the bulk add page for [tagId] over the Folder page.
  Future<void> openPage(WidgetTester tester, {String tagId = 'proj'}) async {
    await openApp(tester);
    router.push('/bulk-add/$tagId');
    await _untilFound(tester, find.byKey(const Key('bulk_add_search')));
    await _settle(tester);
  }

  /// Closes the filter sidebar, which stays open over the list after a
  /// filter is chosen.
  Future<void> closeSidebar(WidgetTester tester) async {
    await tester.tapAt(const Offset(20, 300));
    await _settle(tester);
  }

  Future<Set<String>> tagIdsOf(String todoId) async {
    final rows = await (db.select(db.todoTags)
          ..where((tt) => tt.todoId.equals(todoId)))
        .get();
    return {for (final r in rows) r.tagId};
  }

  Future<Todo> row(String todoId) async =>
      (db.select(db.todos)..where((t) => t.id.equals(todoId))).getSingle();

  /// Opens the filter sidebar over the list.
  Future<void> openSidebar(WidgetTester tester) async {
    await tester.tap(find.byKey(appTitleBarFilterKey));
    await _settle(tester);
  }

  /// The Select all / Deselect all box in the bar.
  Finder selectAllBox() => find.descendant(
        of: find.byKey(const Key('bulk_add_select_all')),
        matching: find.byType(Checkbox),
      );

  /// The tick box of one row.
  Finder rowBox(String todoId) => find.descendant(
        of: find.byKey(Key('bulk_add_row_$todoId')),
        matching: find.byType(Checkbox),
      );

  /// The text [text] inside the active-filter strip.
  ///
  /// A Label's chip carries the key `tag_chip_<id>` in the sidebar and in the
  /// strip alike, so the strip is named by its widget rather than by a key the
  /// two share.
  Finder inStrip(String text) => find.descendant(
        of: find.byType(ActiveFilterBar),
        matching: find.text(text),
      );

  testWidgets('only the open Outcomes are listed', (tester) async {
    await openPage(tester);
    expect(find.text('Paint the fence'), findsOneWidget);
    expect(find.text('Order the seeds'), findsOneWidget);
    expect(find.text('Fix the tap'), findsOneWidget);
    expect(find.text('Old chore'), findsNothing);
    expect(find.text('Finished chore'), findsNothing);
  });

  testWidgets('an Outcome already in the target is marked and cannot be ticked',
      (tester) async {
    await openPage(tester);
    expect(find.text('Already in Garden'), findsOneWidget);
    final checkbox = tester.widget<Checkbox>(
      find.descendant(
        of: find.byKey(const Key('bulk_add_row_o3')),
        matching: find.byType(Checkbox),
      ),
    );
    expect(checkbox.value, isTrue);
    expect(checkbox.onChanged, isNull);
    // Tapping it changes nothing.
    await tester.tap(find.text('Fix the tap'));
    await _settle(tester);
    expect(find.text('0 selected'), findsOneWidget);
  });

  testWidgets('an Outcome in another Folder says it moves here',
      (tester) async {
    await openPage(tester);
    expect(find.text('In Kitchen · moves here'), findsOneWidget);
  });

  testWidgets('search narrows the list and keeps the selection', (tester) async {
    await openPage(tester);
    await tester.tap(find.text('Paint the fence'));
    await _settle(tester);
    expect(find.text('1 selected'), findsOneWidget);

    await tester.enterText(
        find.byKey(const Key('bulk_add_search')), 'seeds');
    await _settle(tester);
    expect(find.text('Order the seeds'), findsOneWidget);
    expect(find.text('Paint the fence'), findsNothing);
    // The Outcome that is out of view is still selected.
    expect(find.text('1 selected'), findsOneWidget);

    // Clearing the search brings it back, still selected.
    await tester.enterText(find.byKey(const Key('bulk_add_search')), '');
    await _settle(tester);
    expect(find.text('Paint the fence'), findsOneWidget);
    expect(find.text('1 selected'), findsOneWidget);
  });

  testWidgets('an energy filter narrows the list and keeps the selection',
      (tester) async {
    await openPage(tester);
    await tester.tap(find.text('Paint the fence'));
    await _settle(tester);
    expect(find.text('1 selected'), findsOneWidget);

    await tester.tap(find.byKey(appTitleBarFilterKey));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('energy_filter_low')));
    await _settle(tester);
    expect(container.read(energyFilterProvider), contains('low'));

    // Only the low-energy Outcome is left, and the selection survives.
    expect(find.text('Paint the fence'), findsOneWidget);
    expect(find.text('Order the seeds'), findsNothing);
    expect(find.text('1 selected'), findsOneWidget);
  });

  testWidgets('the strip names the Label that narrows the list, and Clear '
      'all brings the hidden tick back', (tester) async {
    await openPage(tester);
    await tester.tap(find.text('Paint the fence'));
    await _settle(tester);
    expect(find.text('1 selected'), findsOneWidget);

    // The Label is set the way another screen sets it, so the sidebar never
    // opens here and the strip is the only place the Label shows.
    container.read(tagFilterProvider.notifier).toggle('home');
    await _settle(tester);

    // The strip names the Label; the ticked row the Label hides keeps its
    // tick.
    expect(inStrip('@Home'), findsOneWidget);
    expect(find.text('Paint the fence'), findsNothing);
    expect(find.text('1 selected'), findsOneWidget);

    await tester.tap(find.byKey(const Key('active_filter_clear_all')));
    await _settle(tester);

    expect(find.text('Paint the fence'), findsOneWidget,
        reason: 'the row the Label hid is back');
    expect(tester.widget<Checkbox>(rowBox('o1')).value, isTrue,
        reason: 'and it is still ticked');
    expect(find.byKey(const Key('active_filter_clear_all')), findsNothing,
        reason: 'the strip is gone with the filter');
    expect(inStrip('@Home'), findsNothing);
  });

  testWidgets('back writes nothing', (tester) async {
    await openPage(tester);
    await tester.tap(find.text('Paint the fence'));
    await _settle(tester);
    expect(find.text('1 selected'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await _settle(tester);

    // The page left and the Folder page is showing again.
    expect(find.byKey(const Key('bulk_add_search')), findsNothing);
    expect(find.byKey(const Key('project_bulk_add')), findsOneWidget);

    expect(await tagIdsOf('o1'), isEmpty);
    expect(capture.forCollection(todoTagsCollection), isEmpty);
    expect(capture.forCollection(todosCollection), isEmpty);
  });

  testWidgets('another target starts with no selection', (tester) async {
    await openPage(tester);
    await tester.tap(find.text('Paint the fence'));
    await _settle(tester);
    expect(find.text('1 selected'), findsOneWidget);

    // The target changes while the page is open. The ticked Outcome was
    // picked for the old target, so it does not carry over.
    router.go('/bulk-add/other');
    await _settle(tester);

    expect(find.byKey(const Key('bulk_add_search')), findsOneWidget);
    expect(find.text('0 selected'), findsOneWidget);
  });

  testWidgets('a sheet above the page does not take the exit',
      (tester) async {
    await openPage(tester);
    await openSidebar(tester);

    // The Label sheet opens above the bulk add page.
    await tester.scrollUntilVisible(
      find.text('@Home (1)'),
      120,
      scrollable: find.descendant(
        of: find.byKey(const Key('filter_sidebar')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.longPress(find.text('@Home (1)'));
    await _settle(tester);
    expect(find.text('Rename'), findsOneWidget);

    // The target is gone while the sheet stands above the page. The exit must
    // not close the sheet: the page waits until it is the current route
    // again.
    await tester.runAsync(() => db.tagDao.deleteTag('proj'));
    await _settle(tester);
    expect(find.text('Rename'), findsOneWidget);
    expect(find.byKey(const Key('bulk_add_search')), findsOneWidget);

    // The sheet closes, and the page leaves then.
    await tester.tapAt(const Offset(5, 5));
    await _settle(tester);
    expect(find.byKey(const Key('bulk_add_search')), findsNothing);
  });

  testWidgets('Select all and Deselect all act only on the rows the filter shows',
      (tester) async {
    // Two more low-energy Outcomes, so the filter leaves three tickable rows.
    final created = DateTime.utc(2026, 7, 28, 10);
    for (final (id, title) in const [
      ('o6', 'Paint the shed'),
      ('o7', 'Paint the gate'),
    ]) {
      await db.into(db.todos).insert(TodosCompanion(
            id: Value(id),
            title: Value(title),
            intent: const Value('next'),
            energyLevel: const Value('low'),
            userId: const Value(_userId),
            createdAt: Value(created),
            updatedAt: Value(created),
          ));
    }

    await openPage(tester);

    // Two Outcomes are ticked: one the filter will hide (a) and one it will
    // leave on show (c).
    await tester.tap(find.text('Order the seeds'));
    await _settle(tester);
    await tester.tap(find.text('Paint the fence'));
    await _settle(tester);
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.byKey(appTitleBarFilterKey));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('energy_filter_low')));
    await _settle(tester);
    await closeSidebar(tester);

    // The rows on show are b, c and d. The ticked one (a) is hidden.
    expect(find.text('Paint the shed'), findsOneWidget);
    expect(find.text('Paint the fence'), findsOneWidget);
    expect(find.text('Paint the gate'), findsOneWidget);
    expect(find.text('Order the seeds'), findsNothing);
    expect(find.text('Fix the tap'), findsNothing);

    // The box shows a dash: one of the three rows on show is ticked.
    expect(tester.widget<Checkbox>(selectAllBox()).value, isNull);
    expect(find.text('Select all'), findsOneWidget);
    expect(find.text('2 selected'), findsOneWidget);

    // Select all ticks the rows on show and leaves the hidden tick alone.
    await tester.tap(find.text('Select all'));
    await _settle(tester);
    expect(find.text('4 selected'), findsOneWidget);
    expect(tester.widget<Checkbox>(selectAllBox()).value, isTrue);
    expect(find.text('Deselect all'), findsOneWidget);
    expect(tester.widget<Checkbox>(rowBox('o6')).value, isTrue);
    expect(tester.widget<Checkbox>(rowBox('o7')).value, isTrue);

    // Deselect all unticks the rows on show and leaves the hidden tick alone.
    await tester.tap(find.text('Deselect all'));
    await _settle(tester);
    expect(find.text('1 selected'), findsOneWidget);
    expect(tester.widget<Checkbox>(selectAllBox()).value, isFalse);
    expect(find.text('Select all'), findsOneWidget);

    // The Add writes the hidden tick as well.
    await tester.tap(find.byKey(const Key('bulk_add_confirm')));
    await _settle(tester);
    expect(await tagIdsOf('o2'), {'proj'});
    expect(await tagIdsOf('o1'), isEmpty);
    expect(await tagIdsOf('o6'), isEmpty);
    expect(await tagIdsOf('o7'), isEmpty);
  });

  testWidgets('an Outcome already in the target is not counted by Select all',
      (tester) async {
    await openPage(tester);
    await tester.tap(find.text('Paint the fence'));
    await _settle(tester);
    await tester.tap(find.text('Order the seeds'));
    await _settle(tester);
    expect(find.text('2 selected'), findsOneWidget);

    // Every row on show that can be ticked is ticked, so the box says so.
    // The Outcome already in the target is not one of them: it cannot be
    // ticked, so it does not count.
    expect(tester.widget<Checkbox>(selectAllBox()).value, isTrue);
    expect(find.text('Deselect all'), findsOneWidget);

    await tester.tap(find.text('Deselect all'));
    await _settle(tester);
    expect(find.text('0 selected'), findsOneWidget);

    // The Outcome already in the target keeps its own tick.
    final already = tester.widget<Checkbox>(rowBox('o3'));
    expect(already.value, isTrue);
    expect(already.onChanged, isNull);
  });

  testWidgets('the Select all control is off when no row can be ticked',
      (tester) async {
    await openPage(tester);

    // A search that matches nothing leaves no row on show.
    await tester.enterText(
        find.byKey(const Key('bulk_add_search')), 'nothing matches this');
    await _settle(tester);
    expect(tester.widget<Checkbox>(selectAllBox()).onChanged, isNull);

    // The one row on show is already in the target, so none can be ticked.
    await tester.enterText(find.byKey(const Key('bulk_add_search')), 'tap');
    await _settle(tester);
    expect(find.text('Fix the tap'), findsOneWidget);
    expect(tester.widget<Checkbox>(selectAllBox()).onChanged, isNull);
  });

  testWidgets('a list that is loading takes no new tick', (tester) async {
    await openPage(tester);

    await tester.tap(find.byKey(appTitleBarFilterKey));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('energy_filter_low')));
    // One frame: the list is on its way to the new filter, and the rows of
    // the old filter are still on screen.
    await tester.pump();

    // Nothing new can be ticked until the new result arrives: a tick would
    // land on a row the new filter hides.
    final checkbox = tester.widget<Checkbox>(find.descendant(
      of: find.byKey(const Key('bulk_add_row_o2')),
      matching: find.byType(Checkbox),
    ));
    expect(checkbox.onChanged, isNull);
    // The Select all control is off for the same reason.
    expect(tester.widget<Checkbox>(selectAllBox()).onChanged, isNull);

    // The new result arrives, and the rows can be ticked again.
    await _settle(tester);
    expect(find.text('Order the seeds'), findsNothing);
    final ticked = tester.widget<Checkbox>(find.descendant(
      of: find.byKey(const Key('bulk_add_row_o1')),
      matching: find.byType(Checkbox),
    ));
    expect(ticked.onChanged, isNotNull);
    expect(tester.widget<Checkbox>(selectAllBox()).onChanged, isNotNull);
  });

  testWidgets('a page opened directly goes to the Inbox when Back is tapped',
      (tester) async {
    // The page is the first route, so there is nothing to pop.
    final directRouter = GoRouter(
      initialLocation: '/bulk-add/proj',
      routes: [
        GoRoute(
          path: '/bulk-add/:tagId',
          builder: (_, state) =>
              BulkAddScreen(targetTagId: state.pathParameters['tagId']!),
        ),
        GoRoute(
          path: '/inbox',
          builder: (_, _) => const Scaffold(body: Text('The Inbox')),
        ),
      ],
    );
    addTearDown(directRouter.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: directRouter),
      ),
    );
    await _untilFound(tester, find.byKey(const Key('bulk_add_search')));
    await _settle(tester);

    await tester.tap(find.byKey(appTitleBarLeadingKey));
    await _settle(tester);

    expect(find.text('The Inbox'), findsOneWidget);
  });

  testWidgets('a deleted target pops the page', (tester) async {
    await openPage(tester);
    expect(find.byKey(const Key('bulk_add_search')), findsOneWidget);

    await tester.runAsync(() => db.tagDao.deleteTag('proj'));
    await _settle(tester);

    expect(find.byKey(const Key('bulk_add_search')), findsNothing);
  });

  testWidgets('a target deleted while the sidebar is open still leaves the page',
      (tester) async {
    await openPage(tester);
    await openSidebar(tester);

    // The target is gone while the sidebar stands over the list. The page
    // must leave: a pop with the sidebar open closes the sidebar only, and
    // the page would be left standing with a dead Back.
    await tester.runAsync(() => db.tagDao.deleteTag('proj'));
    await _settle(tester);

    expect(find.byKey(const Key('bulk_add_search')), findsNothing);
  });

  testWidgets('a target deleted while the sidebar is half open still leaves '
      'the page', (tester) async {
    await openPage(tester);

    // The sidebar is dragged open but not all the way, so it does not report
    // itself as open. The route still holds a local history entry for it,
    // and a pop removes that entry instead of the page.
    final size = tester.getSize(find.byType(BulkAddScreen));
    final gesture = await tester.startGesture(
      Offset(size.width - 2, size.height / 2),
    );
    // The drag reports its pending movement on the move after it accepts the
    // gesture, so the sidebar needs a third move to open at all.
    await gesture.moveBy(const Offset(-10, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(-1, 0));
    await tester.pump();

    // The target is gone while the sidebar is half open. The page must
    // leave: a pop with the sidebar's history entry removes that entry and
    // closes the sidebar only, and the page would be left standing.
    await tester.runAsync(() => db.tagDao.deleteTag('proj'));
    await _settle(tester);
    await gesture.up();

    expect(find.byKey(const Key('bulk_add_search')), findsNothing);
  });

  testWidgets('the Back still works after a Back only closed the sidebar',
      (tester) async {
    await openPage(tester);
    await openSidebar(tester);

    // A system Back with the sidebar open closes the sidebar and leaves the
    // page standing. The title bar's Back must still leave the page.
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.byKey(const Key('bulk_add_search')), findsOneWidget);

    await tester.tap(find.byKey(appTitleBarLeadingKey));
    await _settle(tester);

    expect(find.byKey(const Key('bulk_add_search')), findsNothing);
  });

  testWidgets('a Back during a write in flight leaves the page once',
      (tester) async {
    // The write waits for a gate, so it is still in flight when the user
    // backs out.
    final gate = Completer<void>();
    final slowContainer = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        nudgeQueueProvider.overrideWith((ref) => const <RitualId>[]),
        bulkAddServiceProvider.overrideWith((ref) =>
            _GatedBulkAddService(ref.watch(databaseProvider), gate)),
      ],
    );
    addTearDown(slowContainer.dispose);
    final slowRouter = GoRouter(
      initialLocation: '/projects/proj',
      routes: [
        ShellRoute(
          builder: (_, _, child) => AppShell(child: child),
          routes: [
            GoRoute(
              path: '/projects/:id',
              builder: (_, state) =>
                  ProjectScreen(projectTagId: state.pathParameters['id']!),
            ),
          ],
        ),
        GoRoute(
          path: '/bulk-add/:tagId',
          builder: (_, state) =>
              BulkAddScreen(targetTagId: state.pathParameters['tagId']!),
        ),
      ],
    );
    addTearDown(slowRouter.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: slowContainer,
        child: MaterialApp.router(routerConfig: slowRouter),
      ),
    );
    await _settle(tester);
    slowRouter.push('/bulk-add/proj');
    await _untilFound(tester, find.byKey(const Key('bulk_add_search')));
    await _settle(tester);

    await tester.tap(find.text('Paint the fence'));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('bulk_add_confirm')));
    await tester.pump();

    // The user backs out while the write is in flight.
    await tester.binding.handlePopRoute();
    // The route has been popped, but the frame that removes it has not run
    // yet, so the page is still mounted. The write has to finish before that
    // frame: then the page is still there when it asks to leave, and its
    // "I have left" latch is what stops the second pop.
    final pageStillMounted = find
        .byType(BulkAddScreen, skipOffstage: false)
        .evaluate()
        .isNotEmpty;

    gate.complete();
    // The write finishes before any frame runs, so the page is still
    // mounted when it comes back.
    await tester.runAsync(() => pumpEventQueue(times: 50));
    expect(pageStillMounted, isTrue);
    expect(capture.forCollection(todoTagsCollection), isNotEmpty);

    await tester.pump();
    await _settle(tester);

    // The page left once. The caller's page is still there: a second pop
    // would have closed it.
    expect(find.byKey(const Key('bulk_add_search')), findsNothing);
    expect(find.byKey(const Key('project_bulk_add')), findsOneWidget);
  });

  testWidgets('the Folder page offers Bulk add, and it fills the Folder',
      (tester) async {
    await openApp(tester);
    await _untilFound(tester, find.byKey(const Key('project_bulk_add')));
    final before = await row('o1');

    await tester.tap(find.byKey(const Key('project_bulk_add')));
    await _untilFound(tester, find.byKey(const Key('bulk_add_search')));
    await _settle(tester);

    await tester.tap(find.text('Paint the fence'));
    await _settle(tester);
    await tester.tap(find.text('Order the seeds'));
    await _settle(tester);
    expect(find.text('2 selected'), findsOneWidget);

    // The search term and the filter hide one of the ticked Outcomes, and
    // the selection survives both.
    await tester.enterText(find.byKey(const Key('bulk_add_search')), 'fence');
    await _settle(tester);
    expect(find.text('Paint the fence'), findsOneWidget);
    expect(find.text('Order the seeds'), findsNothing);
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.byKey(appTitleBarFilterKey));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('energy_filter_low')));
    await _settle(tester);
    expect(container.read(energyFilterProvider), contains('low'));
    await closeSidebar(tester);

    await tester.tap(find.byKey(const Key('bulk_add_confirm')));
    await _settle(tester);

    // The page is gone, and the Folder lists both Outcomes.
    expect(find.byKey(const Key('bulk_add_search')), findsNothing);
    expect(find.text('Paint the fence'), findsOneWidget);
    expect(find.text('Order the seeds'), findsOneWidget);

    // The moved Outcome left its old Folder.
    expect(await tagIdsOf('o2'), {'proj'});
    expect(await tagIdsOf('o1'), {'proj'});
    // The Outcome already in the Folder was not written again.
    expect(capture.forCollection(todoTagsCollection).where(
        (op) => op.entityId == todoTagIdFor('o3', 'proj')),
        isEmpty);

    // Organising stamps nothing.
    expect((await row('o1')).lastClarifiedAt, before.lastClarifiedAt);
    expect(capture.forCollection(todosCollection), isEmpty);

    // One write per added Outcome, plus the tombstone of the moved link.
    final todoTagOps = capture.forCollection(todoTagsCollection);
    expect(todoTagOps.where((op) => !op.tombstone).map((op) => op.entityId),
        {todoTagIdFor('o1', 'proj'), todoTagIdFor('o2', 'proj')});
    expect(todoTagOps.where((op) => op.tombstone).map((op) => op.entityId),
        {todoTagIdFor('o2', 'other')});
  });

  testWidgets("a Label's sheet offers Bulk add, and it fills the Label",
      (tester) async {
    await openApp(tester);
    router.go('/manage/tags');
    await _untilFound(tester, find.byKey(const Key('tag_management_row_home')));
    await _settle(tester);
    // One Outcome carries the Label already.
    expect(
        find.descendant(
            of: find.byKey(const Key('tag_management_row_home')),
            matching: find.text('1')),
        findsOneWidget);

    await tester.tap(find.byKey(const Key('tag_management_row_home')));
    await _settle(tester);
    expect(find.byKey(const Key('tag_bulk_add')), findsOneWidget);

    await tester.tap(find.byKey(const Key('tag_bulk_add')));
    await _untilFound(tester, find.byKey(const Key('bulk_add_search')));
    await _settle(tester);

    // The Outcome that already carries the Label is marked, and a Label
    // never moves an Outcome.
    expect(find.text('Already in Home'), findsOneWidget);
    expect(find.text('In Kitchen'), findsOneWidget);

    await tester.tap(find.text('Paint the fence'));
    await _settle(tester);
    await tester.tap(find.text('Order the seeds'));
    await _settle(tester);
    expect(find.text('2 selected'), findsOneWidget);

    // The search term and the filter hide one of the ticked Outcomes, and
    // the selection survives both.
    await tester.enterText(find.byKey(const Key('bulk_add_search')), 'fence');
    await _settle(tester);
    expect(find.text('Paint the fence'), findsOneWidget);
    expect(find.text('Order the seeds'), findsNothing);
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.byKey(appTitleBarFilterKey));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('energy_filter_low')));
    await _settle(tester);
    expect(container.read(energyFilterProvider), contains('low'));
    await closeSidebar(tester);

    final before = await row('o1');
    capture.clear();
    await tester.tap(find.byKey(const Key('bulk_add_confirm')));
    await _settle(tester);

    // The page is gone, and the Label's count rose by two.
    expect(find.byKey(const Key('bulk_add_search')), findsNothing);
    expect(
        find.descendant(
            of: find.byKey(const Key('tag_management_row_home')),
            matching: find.text('3')),
        findsOneWidget);

    expect(await tagIdsOf('o1'), {'home'});
    expect(await tagIdsOf('o2'), {'other', 'home'});
    // The Outcome already in the Label was not written again.
    expect(await tagIdsOf('o3'), {'proj', 'home'});
    // Neither Outcome's Folder changed.
    expect(await tagIdsOf('o2'), contains('other'));
    expect((await row('o1')).lastClarifiedAt, before.lastClarifiedAt);
    expect(capture.forCollection(todosCollection), isEmpty);

    // One write per added Outcome, and no tombstone: a Label joins.
    final todoTagOps = capture.forCollection(todoTagsCollection);
    expect(todoTagOps.where((op) => !op.tombstone).map((op) => op.entityId),
        {todoTagIdFor('o1', 'home'), todoTagIdFor('o2', 'home')});
    expect(todoTagOps.where((op) => op.tombstone), isEmpty);
  });

  testWidgets('a search that matches nothing says so', (tester) async {
    await openPage(tester);
    await tester.enterText(
        find.byKey(const Key('bulk_add_search')), 'nothing matches this');
    await _settle(tester);
    expect(find.text('No Outcomes match the search and filters'), findsOneWidget);
    expect(find.text('No open Outcomes'), findsNothing);
  });

  testWidgets('a ticked Outcome that stops being open is not written',
      (tester) async {
    await openPage(tester);
    await tester.tap(find.text('Paint the fence'));
    await _settle(tester);
    expect(find.text('1 selected'), findsOneWidget);

    // A sync completes the Outcome while the page is open.
    await tester.runAsync(
        () => (db.update(db.todos)..where((t) => t.id.equals('o1'))).write(
              TodosCompanion(
                doneAt: const Value('2026-07-28T10:00:00.000Z'),
              ),
            ));
    await _settle(tester);

    await tester.tap(find.byKey(const Key('bulk_add_confirm')));
    await _settle(tester);

    // The user is told that nothing was added.
    expect(find.text('Nothing was added'), findsOneWidget);
    expect(find.byKey(const Key('bulk_add_search')), findsNothing);
    expect(await tagIdsOf('o1'), isEmpty);
    expect(capture.forCollection(todoTagsCollection), isEmpty);
  });

  testWidgets('the Folders and People sheets offer no Bulk add',
      (tester) async {
    await openApp(tester);
    router.go('/manage/projects');
    await _untilFound(tester, find.byKey(const Key('tag_management_row_proj')));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('tag_management_row_proj')));
    await _settle(tester);
    expect(find.text('Rename'), findsOneWidget);
    expect(find.byKey(const Key('tag_bulk_add')), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await _settle(tester);

    router.go('/manage/people');
    await _untilFound(tester, find.byKey(const Key('tag_management_row_sam')));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('tag_management_row_sam')));
    await _settle(tester);
    expect(find.text('Rename'), findsOneWidget);
    expect(find.byKey(const Key('tag_bulk_add')), findsNothing);
  });
}

/// A write path that waits for a gate before it writes, so a test can hold a
/// write in flight.
class _GatedBulkAddService extends BulkAddService {
  _GatedBulkAddService(super.db, this._gate);

  final Completer<void> _gate;

  @override
  Future<Set<String>> addOutcomes({
    required Set<String> selectedIds,
    required String targetTagId,
    required String targetType,
    required String userId,
  }) async {
    await _gate.future;
    return super.addOutcomes(
      selectedIds: selectedIds,
      targetTagId: targetTagId,
      targetType: targetType,
      userId: userId,
    );
  }
}
