/// The time page (issue #55).
///
/// Every Outcome that carries a time is listed here, hidden or not: the
/// Outcomes the clock is holding back are off Next, and here they are not.
library;

import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/project_placement.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/models/time_window_hours.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/gtd_lists_provider.dart';
import 'package:jeeves/providers/location_source_provider.dart';
import 'package:jeeves/providers/nudge_clock_provider.dart';
import 'package:jeeves/providers/time_window_provider.dart';
import 'package:jeeves/services/location_source.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:jeeves/screens/task_detail/task_detail_screen.dart';
import 'package:jeeves/screens/time_page/time_page_screen.dart';

import '../helpers/fake_location_source.dart';
import '../test_helpers.dart';

const _userId = 'local';

/// The point of the Places the away Outcomes are at.
const GeoPoint _place = (
  latitudeDegrees: 52.3702,
  longitudeDegrees: 4.8952,
);

/// A point about 50 km from it — nowhere near those Places.
const GeoPoint _elsewhere = (
  latitudeDegrees: 52.0800,
  longitudeDegrees: 4.3000,
);

final _workHours = <int, DayHours>{
  for (var day = 1; day <= 5; day++)
    day: (startMinute: 9 * 60, endMinute: 17 * 60),
};

final _storeHours = <int, DayHours>{
  for (var day = 1; day <= 5; day++)
    day: (startMinute: 11 * 60, endMinute: 20 * 60),
};

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<String> _seedOutcome(GtdDatabase db, String id) async {
  final now = DateTime.now();
  await db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value('Outcome $id'),
        intent: const Value('next'),
        userId: const Value(_userId),
        createdAt: Value(now),
        updatedAt: Value(now),
      ));
  await seedCurrentAction(
      db, outcomeId: id, text: 'work on $id', userId: _userId);
  return (await db.actionDao.getCurrentAction(id))!.id;
}

/// The ids on the Next list, polled until the list has answered.
Future<Set<String>> _nextIds(
    WidgetTester tester, ProviderContainer container) async {
  final sub = container.listen(nextProvider, (_, _) {});
  addTearDown(sub.close);
  for (var i = 0; i < 100; i++) {
    final value = sub.read();
    if (value.hasValue) {
      return {for (final t in value.value ?? const <Todo>[]) t.id};
    }
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)));
  }
  return {};
}

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late FakeLocationSource location;
  late ProviderContainer container;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GtdDatabase(NativeDatabase.memory());
    // No location unless a test says otherwise: nothing is hidden by place.
    location = FakeLocationSource();
    // Wednesday 2026-11-11, 10:00: "Work hours" is open, "Store hours" is
    // not.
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

  testWidgets('every Outcome with a time is listed, hidden or not',
      (tester) async {
    final workId = await db.timeWindowDao.createTimeWindow(
      name: 'Work hours',
      hours: _workHours,
      userId: _userId,
    );
    final storeId = await db.timeWindowDao.createTimeWindow(
      name: 'Store hours',
      hours: _storeHours,
      userId: _userId,
    );
    expect(workId, isNotNull);
    expect(storeId, isNotNull);

    final workAction = await _seedOutcome(db, 'o1');
    final storeAction = await _seedOutcome(db, 'o2');
    final laterAction = await _seedOutcome(db, 'o3');
    await db.actionDao.setTimeWindow(workAction, workId);
    await db.actionDao.setTimeWindow(storeAction, storeId);
    await db.actionDao.setTimeContext(
      laterAction,
      TimeContext.create(fromDate: DateTime(2026, 11, 30)),
    );

    final router = GoRouter(
      initialLocation: '/time',
      routes: [
        GoRoute(path: '/time', builder: (_, _) => const TimePageScreen()),
        GoRoute(
          path: '/task/:id',
          builder: (_, state) =>
              TaskDetailScreen(todoId: state.pathParameters['id']!),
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

      // The three Outcomes are on the page.
      expect(find.text('Outcome o1'), findsOneWidget);
      expect(find.text('Outcome o2'), findsOneWidget);
      expect(find.text('Outcome o3'), findsOneWidget);

      // Under the right headers, with the hours in the header.
      expect(find.text('Work hours'), findsOneWidget);
      expect(find.text('Store hours'), findsOneWidget);
      expect(find.text('Mon–Fri 09:00–17:00'), findsOneWidget);
      expect(find.text('Mon–Fri 11:00–20:00'), findsOneWidget);
      expect(find.text('One-time'), findsOneWidget);

      // With the right markers.
      expect(find.text('On Next'), findsOneWidget);
      expect(find.text('opens 11:00'), findsOneWidget);
      expect(find.text('after Nov 30'), findsOneWidget);

      // The two whose time is closed are off Next; the open one is on it.
      expect(await _nextIds(tester, container), {'o1'});

      // Tapping a row opens the Outcome.
      await tester.tap(find.text('Outcome o2'));
      await _settle(tester);
      expect(find.byType(TaskDetailScreen), findsOneWidget);
    } finally {
      // The time boundary arms a timer; the container's disposal cancels it,
      // and the widget tree goes with it.
      container.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  }, timeout: const Timeout(Duration(seconds: 120)));

  testWidgets('a long window name lays out in the group header', (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // A name at the length the store allows: ninety-seven characters.
    final name = List.filled(7, 'Opening hours').join(' ');
    expect(name.length, lessThanOrEqualTo(100));
    final workId = await db.timeWindowDao.createTimeWindow(
      name: name,
      hours: _workHours,
      userId: _userId,
    );
    expect(workId, isNotNull);
    final workAction = await _seedOutcome(db, 'o1');
    await db.actionDao.setTimeWindow(workAction, workId);

    final router = GoRouter(
      initialLocation: '/time',
      routes: [
        GoRoute(path: '/time', builder: (_, _) => const TimePageScreen()),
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

      expect(find.text(name), findsOneWidget);
      expect(tester.takeException(), isNull,
          reason: 'the group header lays out clean at 320dp');
    } finally {
      container.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  }, timeout: const Timeout(Duration(seconds: 120)));

  testWidgets('place hours group Outcomes by place and show when it opens',
      (tester) async {
    // Create place with hours.
    final placeId = await db.placeDao.createNamedPlace(
      name: 'Hardware store',
      latitudeDegrees: 52.37,
      longitudeDegrees: 4.89,
      radiusMeters: 150,
      userId: _userId,
      now: DateTime.now(),
    );
    expect(placeId, isNotNull);
    await db.placeDao.setPlaceHours(
      placeId: placeId!,
      hours: TimeWindowHours.create(_storeHours),
      now: DateTime.now(),
    );

    // Create Outcome with place but no own time.
    final placeAction = await _seedOutcome(db, 'at-place');
    await db.actionDao.setNamedPlace(placeAction, placeId);

    // Create Outcome with own window (should not be grouped with place).
    final workId = await db.timeWindowDao.createTimeWindow(
      name: 'Work hours',
      hours: _workHours,
      userId: _userId,
    );
    expect(workId, isNotNull);
    final workAction = await _seedOutcome(db, 'at-work');
    await db.actionDao.setTimeWindow(workAction, workId);

    final router = GoRouter(
      initialLocation: '/time',
      routes: [
        GoRoute(path: '/time', builder: (_, _) => const TimePageScreen()),
        GoRoute(
          path: '/task/:id',
          builder: (_, state) =>
              TaskDetailScreen(todoId: state.pathParameters['id']!),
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

      // Both Outcomes are on the page.
      expect(find.text('Outcome at-place'), findsOneWidget);
      expect(find.text('Outcome at-work'), findsOneWidget);

      // Grouped separately: place group and work hours group.
      expect(find.text('Hardware store'), findsOneWidget);
      expect(find.text('Work hours'), findsOneWidget);

      // Place hours are shown in the header.
      expect(find.text('Mon–Fri 11:00–20:00'), findsOneWidget);

      // The place is closed now (10:00 is before 11:00), so marker shows opening.
      expect(find.text('opens 11:00'), findsOneWidget);
    } finally {
      container.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  }, timeout: const Timeout(Duration(seconds: 120)));

  testWidgets(
      'an Outcome at another Place is not marked On Next until the user arrives',
      (tester) async {
    // Two named Places at one point: one with no hours, one whose own hours
    // are open now.
    final placeId = await db.placeDao.createNamedPlace(
      name: 'Hardware store',
      latitudeDegrees: _place.latitudeDegrees,
      longitudeDegrees: _place.longitudeDegrees,
      radiusMeters: 150,
      userId: _userId,
    );
    final hoursPlaceId = await db.placeDao.createNamedPlace(
      name: 'Workshop',
      latitudeDegrees: _place.latitudeDegrees,
      longitudeDegrees: _place.longitudeDegrees,
      radiusMeters: 150,
      userId: _userId,
    );
    expect(placeId, isNotNull);
    expect(hoursPlaceId, isNotNull);
    await db.placeDao.setPlaceHours(
      placeId: hoursPlaceId!,
      hours: TimeWindowHours.create(_workHours),
    );

    final workId = await db.timeWindowDao.createTimeWindow(
      name: 'Work hours',
      hours: _workHours,
      userId: _userId,
    );
    final storeId = await db.timeWindowDao.createTimeWindow(
      name: 'Store hours',
      hours: _storeHours,
      userId: _userId,
    );
    expect(workId, isNotNull);
    expect(storeId, isNotNull);

    // Open now, at no Place: on Next wherever the user is.
    final hereAction = await _seedOutcome(db, 'here');
    await db.actionDao.setTimeWindow(hereAction, workId);
    // Open now, at a Place the user is away from.
    final awayOpenAction = await _seedOutcome(db, 'away-open');
    await db.actionDao.setTimeWindow(awayOpenAction, workId);
    await db.actionDao.setNamedPlace(awayOpenAction, placeId);
    // Closed now, at the same Place: the time holds it back.
    final awayClosedAction = await _seedOutcome(db, 'away-closed');
    await db.actionDao.setTimeWindow(awayClosedAction, storeId);
    await db.actionDao.setNamedPlace(awayClosedAction, placeId);
    // No time of its own: the hours of its Place are open now.
    final awayPlaceHoursAction = await _seedOutcome(db, 'away-place-hours');
    await db.actionDao.setNamedPlace(awayPlaceHoursAction, hoursPlaceId);

    // The user is 50 km away, and the phone lets Jeeves read where they are.
    location.permissionState = LocationPermission.whileInUse;
    location.freshPoint = _elsewhere;

    final router = GoRouter(
      initialLocation: '/time',
      routes: [
        GoRoute(path: '/time', builder: (_, _) => const TimePageScreen()),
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

      // Away from the Places: only the Outcome with no Place is on Next. The
      // two whose time is open are hidden by where the user is, so the page
      // says where they stand; the closed one still says when it opens.
      expect(find.text('On Next'), findsOneWidget);
      expect(find.text('Elsewhere'), findsNWidgets(2));
      expect(find.text('opens 11:00'), findsOneWidget);
      expect(await _nextIds(tester, container), {'here'});

      // The user arrives at the Place: the rows change without the page being
      // reopened.
      expect(location.calls, contains('whileOpen'));
      location.moveTo(_place);
      await _settle(tester);

      expect(find.text('On Next'), findsNWidgets(3));
      expect(find.text('Elsewhere'), findsNothing);
      expect(find.text('opens 11:00'), findsOneWidget);
      expect(await _nextIds(tester, container),
          {'here', 'away-open', 'away-place-hours'});
    } finally {
      container.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  }, timeout: const Timeout(Duration(seconds: 120)));

  testWidgets('a row whose time has just closed says when it opens',
      (tester) async {
    final workId = await db.timeWindowDao.createTimeWindow(
      name: 'Work hours',
      hours: _workHours,
      userId: _userId,
    );
    expect(workId, isNotNull);
    final action = await _seedOutcome(db, 'o1');
    await db.actionDao.setTimeWindow(action, workId);

    // One minute before the window closes.
    var now = DateTime(2026, 11, 11, 16, 59);

    // Next's answers, handed over by hand. This pins the state the page is in
    // while Next has not answered again since a time closed: Next re-reads by
    // filtering a stream the database has already answered, so its new answer
    // lands before the next frame and cannot be held open from the outside.
    final nextAnswers = StreamController<List<Todo>>.broadcast();
    container.dispose();
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      locationSourceProvider.overrideWithValue(location),
      clockProvider.overrideWith((ref) => () => now),
      nudgeBoundaryTickProvider.overrideWithValue(0),
      notificationServiceProvider.overrideWithValue(StubNotificationService()),
      nextProvider.overrideWith((_) => nextAnswers.stream),
    ]);

    final router = GoRouter(
      initialLocation: '/time',
      routes: [
        GoRoute(path: '/time', builder: (_, _) => const TimePageScreen()),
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
      // Next's answer from before the time closed, read from the store.
      final before =
          container.read(nextBeforeHidingProvider).value ?? const <Todo>[];
      expect(before.map((t) => t.id), ['o1']);
      nextAnswers.add(before);
      await _settle(tester);
      expect(find.text('On Next'), findsOneWidget);

      // The clock passes the window's close while the page is open: the
      // boundary signal fires, as its timer does in the app, and the page
      // re-reads the time. Next has not answered again.
      now = DateTime(2026, 11, 11, 17);
      container.invalidate(timeWindowBoundaryTickProvider);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('opens Thu 09:00'), findsOneWidget,
          reason: 'a closed time says when it opens, whatever Next last said');
      expect(find.text('On Next'), findsNothing);

      // Next answers: the Outcome is off it, and the row still says when its
      // time opens.
      nextAnswers.add(const []);
      await _settle(tester);
      expect(find.text('opens Thu 09:00'), findsOneWidget);
      expect(find.text('On Next'), findsNothing);
    } finally {
      container.dispose();
      await nextAnswers.close();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  }, timeout: const Timeout(Duration(seconds: 120)));

  testWidgets('one Project in two windows is named in both', (tester) async {
    final workId = await db.timeWindowDao.createTimeWindow(
      name: 'Work hours',
      hours: _workHours,
      userId: _userId,
    );
    final storeId = await db.timeWindowDao.createTimeWindow(
      name: 'Store hours',
      hours: _storeHours,
      userId: _userId,
    );
    expect(workId, isNotNull);
    expect(storeId, isNotNull);

    final workAction = await _seedOutcome(db, 'o1');
    final storeAction = await _seedOutcome(db, 'o2');
    await db.actionDao.setTimeWindow(workAction, workId);
    await db.actionDao.setTimeWindow(storeAction, storeId);

    // Both Outcomes are in one Project.
    final made = await db.projectDao.putOutcomeInNewProject(
      outcomeId: 'o1',
      name: 'Move house',
      userId: _userId,
    );
    expect(made, isA<Placed>());
    final placed = await db.projectDao.putOutcomeInProject(
      outcomeId: 'o2',
      projectId: (made as Placed).change.projectId!,
    );
    expect(placed, isA<Placed>());

    final router = GoRouter(
      initialLocation: '/time',
      routes: [
        GoRoute(path: '/time', builder: (_, _) => const TimePageScreen()),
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

      // The windows still lead, and each names the Project over its own row
      // of it.
      expect(find.text('Work hours'), findsOneWidget);
      expect(find.text('Store hours'), findsOneWidget);
      expect(find.text('Move house'), findsNWidgets(2));
      // The marks under the titles are the page's own, unchanged.
      expect(find.text('On Next'), findsOneWidget);
      expect(find.text('opens 11:00'), findsOneWidget);
    } finally {
      container.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  }, timeout: const Timeout(Duration(seconds: 120)));
}
