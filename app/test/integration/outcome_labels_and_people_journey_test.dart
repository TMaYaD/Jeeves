/// Journey: the Labels of an Outcome and the people it waits on, drawn by one
/// widget on Task detail and on the Daily Planning peek (#1505).
///
/// Real routes against a real in-memory database — no stubbed streams — so
/// the test pumps fixed durations rather than `pumpAndSettle` (TESTING.md).
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/screens/common/gtd_list_screen.dart';
import 'package:jeeves/screens/planning/steps/plan_summary_step.dart';
import 'package:jeeves/screens/task_detail/task_detail_screen.dart';
import 'package:jeeves/widgets/outcome_labels_and_people.dart';

import '../test_helpers.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}

/// The app's clock, and the day the Follow-up is seeded as due.
final _now = DateTime(2026, 11, 23, 12);

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    await db.into(db.todos).insert(TodosCompanion(
          id: const Value('o1'),
          title: const Value('Ship the release'),
          intent: const Value('next'),
          userId: const Value('local'),
          createdAt: Value(DateTime.now()),
          updatedAt: Value(DateTime.now()),
        ));
    // An Outcome that waits on a Person stays off Next until its Follow-up
    // falls due, so the current Action carries one due today. That is what
    // puts this Outcome on the Next list and in the plan, where a user meets
    // it and opens it.
    await seedCurrentAction(
      db,
      outcomeId: 'o1',
      text: 'Chase the release',
      userId: 'local',
    );
    await db.actionDao.setTimeContext(
      'action-o1',
      TimeContext.create(fromDate: _now)!,
    );
    // Zoe's tag and link come first, so the order the rows arrive in reads
    // "Zoe, Adam". The shared widget has to correct that to alphabetical.
    await db.tagDao.upsertTag(const TagsCompanion(
      id: Value('person-zoe'),
      name: Value('Zoe'),
      type: Value('person'),
      userId: Value('local'),
    ));
    await db.tagDao.assignTag('o1', 'person-zoe', 'local');
    await db.tagDao.upsertTag(const TagsCompanion(
      id: Value('person-adam'),
      name: Value('Adam'),
      type: Value('person'),
      userId: Value('local'),
    ));
    await db.tagDao.assignTag('o1', 'person-adam', 'local');
  });
  tearDown(() async => db.close());

  testWidgets('Task detail draws the shared block and hints Title',
      (tester) async {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => GtdListScreen(provider: nextProvider),
        ),
        GoRoute(
          path: '/task/:id',
          builder: (_, state) =>
              TaskDetailScreen(todoId: state.pathParameters['id']!),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          clockProvider.overrideWithValue(() => _now),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    try {
      await _settle(tester);
      await tester.tap(find.text('Ship the release'));
      await _settle(tester);

      expect(find.byType(TaskDetailScreen), findsOneWidget);
      expect(find.byType(OutcomeLabelsAndPeople), findsOneWidget);
      expect(find.text('LABELS'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('task_detail_delegates')),
          matching: find.text('Adam, Zoe'),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('task_detail_title')))
            .decoration
            ?.hintText,
        'Title',
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      await _settle(tester);
      router.dispose();
    }
  });

  testWidgets('the peek draws the shared block and hints Title', (tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          clockProvider.overrideWithValue(() => _now),
        ],
        child: const MaterialApp(home: Scaffold(body: PlanSummaryStep())),
      ),
    );
    await _settle(tester);
    await tester.tap(find.text('Ship the release'));
    await _settle(tester);

    expect(find.byType(OutcomeLabelsAndPeople), findsOneWidget);
    expect(find.text('LABELS'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('outcome_peek_delegates')),
        matching: find.text('Adam, Zoe'),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('outcome_peek_title')))
          .decoration
          ?.hintText,
      'Title',
    );

    // Unmount inside the body so Drift's stream-close timers fire here.
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 100));
  });
}
