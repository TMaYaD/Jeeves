/// Shared harness for driving "Add to Today's Plan" over a real [GtdDatabase].
///
/// The screen is mounted through the real router over a real in-memory store,
/// so a test sees the wiring the screen does and not a hand-built stand-in.
/// The provider container is disposed before the store is closed: the
/// container holds the drift watchers, and closing the store while they are
/// live waits for queries nobody will read.
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/current_location_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/day_timeline_provider.dart';
import 'package:jeeves/screens/add_to_plan/add_to_plan_screen.dart';
import 'package:jeeves/screens/focus_screen.dart';
import 'package:jeeves/screens/task_detail/new_outcome_screen.dart';
import 'package:jeeves/services/notification_service.dart';

import '../test_helpers.dart';
import 'fake_location_source.dart';
import 'settle.dart';

/// The user these tests run as.
const addToPlanUserId = 'local';

/// The instant the session opens: 08:00 on a fixed day, so the time left is
/// exact.
final addToPlanSessionStart = DateTime.utc(2026, 11, 16, 8, 0);

/// Creates the Label [name] — a context tag — and returns its id.
///
/// The id is the chip's key in the sidebar, so a test that selects the Label
/// needs it. The Label is found or created, so calling this twice for one
/// name yields one Label.
Future<String> addToPlanLabel(GtdDatabase db, String name) =>
    db.tagDao.findOrCreateTag(name, 'context', addToPlanUserId);

/// Seeds an Outcome with its current Action — the grain the app reads for
/// "what is this Outcome's next move?".
///
/// [label] names a Label the Outcome carries, and [labels] names several, so
/// a test can seed an Outcome that carries more than one; [personBlocked]
/// makes it wait on a Person, which keeps it off Next; [intent] of `maybe`
/// makes it a Someday. [energyLevel] and [timeEstimate] are the Outcome's own,
/// and the Action inherits them by the D2 read rule.
Future<Todo> insertAddToPlanOutcome(
  GtdDatabase db, {
  required String id,
  String? title,
  String intent = 'next',
  String? label,
  List<String>? labels,
  String? energyLevel,
  int? timeEstimate,
  bool personBlocked = false,
}) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title ?? 'Outcome $id'),
        intent: Value(intent),
        energyLevel: Value(energyLevel),
        timeEstimate: Value(timeEstimate),
        userId: const Value(addToPlanUserId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  await seedCurrentAction(db,
      outcomeId: id, text: 'work on $id', userId: addToPlanUserId);
  if (label != null) {
    final tagId = await addToPlanLabel(db, label);
    await db.tagDao.assignTag(id, tagId, addToPlanUserId);
  }
  for (final name in labels ?? const <String>[]) {
    await db.tagDao.assignTag(
        id, await addToPlanLabel(db, name), addToPlanUserId);
  }
  if (personBlocked) {
    await db.into(db.tags).insert(TagsCompanion(
          id: Value('person-$id'),
          name: Value('Person $id'),
          type: const Value('person'),
          userId: const Value(addToPlanUserId),
        ));
    await db.into(db.todoTags).insert(TodoTagsCompanion(
          id: Value('tt-$id'),
          todoId: Value(id),
          tagId: Value('person-$id'),
          userId: const Value(addToPlanUserId),
        ));
  }
  return (await db.todoDao.getTodo(id))!;
}

/// The mounted app: the router, the provider container and the store behind
/// them.
class AddToPlanApp {
  AddToPlanApp(this.db, {DateTime? now}) : now = now ?? addToPlanSessionStart;

  final GtdDatabase db;

  /// The instant the clock reads, so "time left" is exact.
  final DateTime now;

  ProviderContainer? container;
  GoRouter? router;

  /// Mounts the app and walks to "Add to Today's Plan".
  ///
  /// [before] runs once the container exists and before the screen is
  /// pushed, so a test can set the app-wide filter state the way another
  /// screen would have set it.
  Future<void> open(WidgetTester tester,
      {void Function(ProviderContainer container)? before}) async {
    SharedPreferences.setMockInitialValues({});
    container = ProviderContainer(
      overrides: [
        nowTimelineExtrasProvider.overrideWithValue(const NowTimelineExtras()),
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
        notificationServiceProvider
            .overrideWithValue(StubNotificationService()),
        // The Next list reads the location. The phone has not answered here,
        // so the location is unknown and no Place gate hides anything.
        currentLocationProvider.overrideWith(
          () => FixedLocationNotifier(const LocationUnknown()),
        ),
      ],
    );
    router = GoRouter(
      initialLocation: '/focus',
      routes: [
        GoRoute(path: '/focus', builder: (_, _) => const FocusScreen()),
        GoRoute(
            path: '/add-to-plan', builder: (_, _) => const AddToPlanScreen()),
        NewOutcomeScreen.route,
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container!,
        child: MaterialApp.router(routerConfig: router!),
      ),
    );
    await pumpUntilFound(tester, find.byType(FocusScreen));
    await drainRealAsync(tester);

    before?.call(container!);

    final context = tester.element(find.byType(FocusScreen));
    GoRouter.of(context).push('/add-to-plan');
    await pumpUntilFound(tester, find.byType(AddToPlanScreen));
    await drainRealAsync(tester);
  }

  /// Unmounts the widget tree and disposes the container, in that order.
  ///
  /// It runs in the test body's `finally` rather than in a tear-down, because
  /// a failed assertion must not skip it: the tear-down closes the database
  /// while the container still owns its drift subscriptions.
  Future<void> release(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      container?.dispose();
      await pumpEventQueue();
    });
    router?.dispose();
    router = null;
  }
}
