import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart' hide Intent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/intent.dart';
import 'package:jeeves/models/project_placement.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/screens/folder/folder_screen.dart';
import 'package:jeeves/widgets/project_group_frame.dart';
import '../helpers/record_surface_test_helpers.dart';
import '../helpers/settle.dart';
import '../test_helpers.dart';

Future<void> _tag(GtdDatabase db, String todoId, String tagId,
    {String type = 'project'}) async {
  await db.into(db.tags).insertOnConflictUpdate(TagsCompanion(
        id: Value(tagId),
        name: Value(tagId),
        type: Value(type),
        userId: const Value('local'),
      ));
  await db.into(db.todoTags).insert(TodoTagsCompanion(
        id: Value('tt-$tagId-$todoId'),
        todoId: Value(todoId),
        tagId: Value(tagId),
        userId: const Value('local'),
      ));
}

void main() {
  setUpAll(configureSqliteForTests);

  group('FolderScreen', () {
    late GtdDatabase db;

    setUp(() => db = openInMemoryDb());
    tearDown(() async => db.close());

    Widget buildScreen() => buildRecordSurfaceApp(db,
        path: '/folders/proj',
        screen: const FolderScreen(folderTagId: 'proj'),
        // The shell hosts a Folder unfiltered: no funnel, no sidebar, no strip.
        filtered: false);

    testWidgets(
        'lists every active Outcome in the folder — Next, Maybe and '
        'actionless person-blocked — and nothing else', (tester) async {
      await insertClarifiedTodo(db, id: 'n', title: 'Next outcome');
      await _tag(db, 'n', 'proj');
      await insertClarifiedTodo(db, id: 'm', title: 'Maybe outcome');
      await db.todoDao.setIntent('m', Intent.maybe);
      await _tag(db, 'm', 'proj');
      await insertClarifiedTodo(db, id: 'w', title: 'Waiting outcome');
      await _tag(db, 'w', 'proj');
      await _tag(db, 'w', 'alice', type: 'person');
      await insertClarifiedTodo(db, id: 'd', title: 'Done outcome');
      await _tag(db, 'd', 'proj');
      await db.todoDao.markDone('d');
      await insertClarifiedTodo(db, id: 't', title: 'Trashed outcome');
      await _tag(db, 't', 'proj');
      await db.todoDao.setIntent('t', Intent.trash);
      await insertClarifiedTodo(db, id: 'u', title: 'Untagged outcome');
      await insertClarifiedTodo(db, id: 'o', title: 'Other folder outcome');
      await _tag(db, 'o', 'other');

      await tester.pumpWidget(buildScreen());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Next outcome'), findsOneWidget);
      expect(find.text('Maybe outcome'), findsOneWidget);
      expect(find.text('Waiting outcome'), findsOneWidget);
      expect(find.text('Done outcome'), findsNothing);
      expect(find.text('Trashed outcome'), findsNothing);
      expect(find.text('Untagged outcome'), findsNothing);
      expect(find.text('Other folder outcome'), findsNothing);

      await disposeScreen(tester);
    });

    testWidgets("a Project's Outcomes stand together on the Folder's page",
        (tester) async {
      // One Outcome is on Next and one waits for a Person: the Folder's page
      // shows both, and the Project has to hold them together (#1342).
      await insertClarifiedTodo(db, id: 'n', title: 'Next outcome');
      await _tag(db, 'n', 'proj');
      await insertClarifiedTodo(db, id: 'w', title: 'Waiting outcome');
      await _tag(db, 'w', 'proj');
      await _tag(db, 'w', 'alice', type: 'person');
      await insertClarifiedTodo(db, id: 'o', title: 'Loose outcome');
      await _tag(db, 'o', 'proj');

      final made = await db.projectDao.putOutcomeInNewProject(
        outcomeId: 'n',
        name: 'Move house',
        userId: 'local',
      );
      final projectId = (made as Placed).change.projectId!;
      await db.projectDao.putOutcomeInProject(
        outcomeId: 'w',
        projectId: projectId,
      );

      await tester.pumpWidget(buildScreen());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Move house'), findsOneWidget);
      final next = tester.getTopLeft(find.text('Next outcome'));
      final waiting = tester.getTopLeft(find.text('Waiting outcome'));
      final loose = tester.getTopLeft(find.text('Loose outcome'));
      expect(next.dy, lessThan(waiting.dy));
      expect(waiting.dy, lessThan(loose.dy));
      // The rule parts the Project from the Outcome with no Project.
      expect(find.byKey(projectGroupRuleKey), findsOneWidget);

      await disposeScreen(tester);
    });

    testWidgets('a Folder opens at the top, not where the last one was read',
        (tester) async {
      // Two Folders, each with enough Outcomes to scroll past.
      for (final folder in ['proj', 'other']) {
        for (var i = 0; i < 30; i++) {
          await insertClarifiedTodo(db,
              id: '$folder-$i', title: 'Outcome $folder $i');
          await _tag(db, '$folder-$i', folder);
        }
      }

      // The app's own route, so a Folder is reached the way the drawer
      // reaches it: by its path parameter, and one route serves them all.
      final router = GoRouter(
        initialLocation: '/folders/proj',
        routes: [
          GoRoute(
            path: '/folders/:id',
            builder: (context, state) =>
                FolderScreen(folderTagId: state.pathParameters['id']!),
          ),
          GoRoute(
            path: '/next-actions',
            builder: (_, _) => const Scaffold(body: Text('Next Actions page')),
          ),
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [databaseProvider.overrideWithValue(db)],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await pumpUntilFound(tester, find.text('Outcome proj 0'));

      // The user reads down the first Folder.
      await tester.drag(find.byType(ListView), const Offset(0, -380));
      await tester.pumpAndSettle();
      final read =
          tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels;
      expect(read, greaterThan(0));

      // The other Folder opens at the top: it is another list, and the one
      // the user was reading does not lend it its place.
      router.go('/folders/other');
      await pumpUntilFound(tester, find.text('Outcome other 0'));

      expect(find.text('Outcome other 0'), findsOneWidget);
      expect(
        tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
        0,
      );

      await disposeScreen(tester);
    });

    testWidgets('shows the empty state for a folder with no Outcomes',
        (tester) async {
      await db.tagDao.upsertTag(const TagsCompanion(
          id: Value('proj'),
          name: Value('proj'),
          type: Value('project'),
          userId: Value('local')));
      await tester.pumpWidget(buildScreen());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('No Outcomes in this folder'), findsOneWidget);
      expect(find.text('Assign an Outcome to this folder to see it here.'),
          findsOneWidget);

      await disposeScreen(tester);
    });

    // The shared harness has no Next Actions route, so a redirect would have
    // nowhere to land. This one does, and the assertions name the destination.
    Widget buildScreenWithNextActions() {
      final router = GoRouter(
        initialLocation: '/folders/proj',
        routes: [
          GoRoute(
            path: '/folders/proj',
            builder: (_, _) => const FolderScreen(folderTagId: 'proj'),
          ),
          GoRoute(
            path: '/next-actions',
            builder: (_, _) => const Scaffold(body: Text('Next Actions page')),
          ),
        ],
      );
      return ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp.router(routerConfig: router),
      );
    }

    testWidgets('leaves for Next Actions when its folder does not exist',
        (tester) async {
      // No `proj` tag row: the folder was merged away or deleted elsewhere.
      await tester.pumpWidget(buildScreenWithNextActions());
      await settleWithRealAsync(tester, rounds: 2);

      expect(find.text('Next Actions page'), findsOneWidget);
      expect(find.text('No Outcomes in this folder'), findsNothing);

      await disposeScreen(tester);
    });

    testWidgets('leaves for Next Actions when its folder is deleted while '
        'the page is open', (tester) async {
      await db.tagDao.upsertTag(const TagsCompanion(
          id: Value('proj'),
          name: Value('proj'),
          type: Value('project'),
          userId: Value('local')));
      await tester.pumpWidget(buildScreenWithNextActions());
      await settleWithRealAsync(tester, rounds: 2);
      expect(find.text('No Outcomes in this folder'), findsOneWidget);
      expect(find.text('Next Actions page'), findsNothing);

      await tester.runAsync(() => db.tagDao.deleteTag('proj'));
      await settleWithRealAsync(tester, rounds: 2);

      expect(find.text('Next Actions page'), findsOneWidget);

      await disposeScreen(tester);
    });
  });
}
