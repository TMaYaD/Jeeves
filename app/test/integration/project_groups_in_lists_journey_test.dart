/// A Project's Outcomes stand together on the lists (issue #1342).
///
/// The journey runs against a real database and the real screens, so it
/// covers the rows, the grouping and the live updates together: the Projects
/// stand in the order of their first Outcome, an edit moves a whole Project,
/// a filter takes a Project off the list, and a list that does not group
/// draws no name at all.
library;

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/outcome_priority.dart';
import 'package:jeeves/models/project_placement.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/providers/nudge_clock_provider.dart';
import 'package:jeeves/providers/outcome_filter_provider.dart';
import 'package:jeeves/screens/next/next_screen.dart';
import 'package:jeeves/screens/someday_maybe/someday_maybe_screen.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/widgets/outcome_row.dart';
import 'package:jeeves/widgets/project_group_frame.dart';

import '../helpers/fake_location_source.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// Seeds an Outcome with an Action, so the lists see it.
Future<void> _insertOutcome(
  GtdDatabase db, {
  required String id,
  required String title,
  int? priority,
  DateTime? dueDate,
  required String energyLevel,
  required DateTime createdAt,
  String intent = 'next',
  String? projectId,
}) async {
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title),
        priority: Value(priority),
        dueDate: Value(dueDate),
        energyLevel: Value(energyLevel),
        userId: const Value(_userId),
        intent: Value(intent),
        projectId: Value(projectId),
        createdAt: Value(createdAt),
      ));
  await seedCurrentAction(
    db,
    outcomeId: id,
    text: 'work on $title',
    userId: _userId,
  );
}

/// Let the real work happen: the lists are live Drift watches, so the frames
/// are pumped one at a time, never through `pumpAndSettle`.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}

/// The titles of the rows on the list, in the order they are drawn.
List<String> _drawnTitles(WidgetTester tester) {
  final rows = find.byType(OutcomeRow);
  final drawn = <(double, String)>[
    for (var i = 0; i < rows.evaluate().length; i++)
      (
        tester.getTopLeft(rows.at(i)).dy,
        tester.widget<OutcomeRow>(rows.at(i)).title,
      ),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final row in drawn) row.$2];
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late FakeLocationSource location;
  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    // No location and no permission: nothing is hidden by place.
    location = FakeLocationSource();
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      locationSourceProvider.overrideWithValue(location),
      clockProvider.overrideWith((ref) => () => DateTime(2026, 11, 11, 10)),
      nudgeBoundaryTickProvider.overrideWithValue(0),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
    ]);
  });

  tearDown(() async {
    await location.dispose();
    await db.close();
  });

  testWidgets("a Project's Outcomes stay together on Next, and the list "
      'follows the edits', (tester) async {
    final now = DateTime.now();
    final created = DateTime(now.year, now.month, now.day, 9);

    // Project A's first Outcome is Low.
    await _insertOutcome(
      db,
      id: 'a1',
      title: 'Mow the lawn',
      priority: OutcomePriority.low.storedRank,
      energyLevel: 'low',
      createdAt: created,
    );
    // Project B's first Outcome is High, and its second carries no Priority.
    await _insertOutcome(
      db,
      id: 'b1',
      title: 'Pack the boxes',
      priority: OutcomePriority.high.storedRank,
      energyLevel: 'high',
      createdAt: created.add(const Duration(minutes: 1)),
    );
    await _insertOutcome(
      db,
      id: 'b2',
      title: 'Lift the sofa',
      energyLevel: 'high',
      createdAt: created.add(const Duration(minutes: 2)),
    );
    // Two Outcomes with no Project, one of them High.
    await _insertOutcome(
      db,
      id: 'n1',
      title: 'Pay the invoice',
      priority: OutcomePriority.high.storedRank,
      energyLevel: 'high',
      createdAt: created.add(const Duration(minutes: 3)),
    );
    await _insertOutcome(
      db,
      id: 'n2',
      title: 'Call the plumber',
      energyLevel: 'high',
      createdAt: created.add(const Duration(minutes: 4)),
    );

    final madeA = await db.projectDao.putOutcomeInNewProject(
      outcomeId: 'a1',
      name: 'Garden',
      userId: _userId,
    );
    expect(madeA, isA<Placed>());
    final projectA = (madeA as Placed).change.projectId!;
    final madeB = await db.projectDao.putOutcomeInNewProject(
      outcomeId: 'b1',
      name: 'Move house',
      userId: _userId,
    );
    expect(madeB, isA<Placed>());
    final projectB = (madeB as Placed).change.projectId!;
    final placedB2 = await db.projectDao.putOutcomeInProject(
      outcomeId: 'b2',
      projectId: projectB,
    );
    expect(placedB2, isA<Placed>());

    // An Outcome of Project A that waits in Someday/Maybe. Its row is
    // written by hand: putting it in a Project through the DAO would move it
    // to Next.
    await _insertOutcome(
      db,
      id: 's1',
      title: 'Buy a shed',
      energyLevel: 'low',
      createdAt: created.add(const Duration(minutes: 5)),
      intent: 'maybe',
      projectId: projectA,
    );

    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const NextScreen()),
        GoRoute(
          path: '/someday',
          builder: (_, _) => const SomedayMaybeScreen(),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    try {
      await _settle(tester);

      // B's first Outcome is High and A's is Low, so B stands first; A
      // follows; then the rule, then the two with no Project in today's
      // order.
      expect(_drawnTitles(tester), [
        'Pack the boxes',
        'Lift the sofa',
        'Mow the lawn',
        'Pay the invoice',
        'Call the plumber',
      ]);
      expect(find.text('Move house'), findsOneWidget);
      expect(find.text('Garden'), findsOneWidget);
      expect(find.byKey(projectGroupRuleKey), findsOneWidget);
      // The line ties B's two rows together, each drawing its part of it; A
      // has one row, so it has none.
      expect(find.byKey(projectGroupLineKey), findsNWidgets(2));

      // A's Outcome becomes High with an early due date, so it leads the
      // list: the whole Project moves above B.
      await tester.runAsync(() => db.todoDao.updateFields(
            'a1',
            priority: OutcomePriority.high,
            dueDate: DateTime(now.year, now.month, now.day)
                .add(const Duration(days: 1)),
          ));
      await _settle(tester);

      expect(_drawnTitles(tester), [
        'Mow the lawn',
        'Pack the boxes',
        'Lift the sofa',
        'Pay the invoice',
        'Call the plumber',
      ]);

      // A Project renamed shows its new name.
      await tester.runAsync(() => db.projectDao.renameProject(
            projectId: projectB,
            name: 'Move flat',
          ));
      await _settle(tester);

      expect(find.text('Move flat'), findsOneWidget);
      expect(find.text('Move house'), findsNothing);

      // A filter that hides every Outcome of A takes its name with it.
      container.read(energyFilterProvider.notifier).toggle('high');
      await _settle(tester);

      expect(find.text('Garden'), findsNothing);
      expect(find.text('Mow the lawn'), findsNothing);
      expect(find.text('Move flat'), findsOneWidget);

      // Clearing it brings both back.
      container.read(energyFilterProvider.notifier).clear();
      await _settle(tester);

      expect(find.text('Garden'), findsOneWidget);
      expect(find.text('Mow the lawn'), findsOneWidget);

      // An Outcome taken out of its Project drops below the rule, into
      // today's order among the Outcomes with no Project.
      await tester.runAsync(
          () => db.projectDao.takeOutcomeOut(outcomeId: 'b2'));
      await _settle(tester);

      expect(_drawnTitles(tester), [
        'Mow the lawn',
        'Pack the boxes',
        'Pay the invoice',
        'Lift the sofa',
        'Call the plumber',
      ]);

      // Someday/Maybe does not group: an Outcome of a Project is listed
      // there with no name and no rule.
      router.go('/someday');
      await _settle(tester);

      expect(find.text('Buy a shed'), findsOneWidget);
      expect(find.text('Garden'), findsNothing);
      expect(find.text('Move flat'), findsNothing);
      expect(find.byKey(projectGroupRuleKey), findsNothing);
      expect(find.byKey(projectGroupLineKey), findsNothing);
    } finally {
      // The tree comes down first, so the watchers let go of the store, and
      // the container goes in the real zone, where the store's own teardown
      // can finish.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(() async => container.dispose());
      router.dispose();
    }
  }, timeout: const Timeout(Duration(seconds: 180)));
}
