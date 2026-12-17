import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/action_place_and_time_window.dart'
    show PlaceHours;
import 'package:jeeves/models/day_timeline.dart';
import 'package:jeeves/models/shutdown_settings.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/models/time_window_hours.dart';
import 'package:jeeves/providers/calendar_timeline_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/shutdown_settings_provider.dart';
import 'package:jeeves/services/calendar/calendar_types.dart';
import 'package:jeeves/widgets/day_timeline/day_timeline.dart';

/// A Friday at 09:00, so a weekly window on another day is not today.
final _origin = DateTime(2030, 3, 15, 9);

/// A Time context on Fridays only, from [startMinute] to [endMinute].
TimeContext _fridayWindow(int startMinute, int endMinute) =>
    TimeContext.create(
        days: {5}, startMinute: startMinute, endMinute: endMinute)!;

DayTimelineEntry _entry(
  String id,
  int minutes, {
  DateTime? pinned,
  TimeContext? timeContext,
  TimeWindowHours? timeWindowHours,
  PlaceHours? placeHours,
  bool isDone = false,
  bool isRunning = false,
  bool isTimeboxed = false,
}) =>
    DayTimelineEntry(
      outcomeId: id,
      title: 'Title $id',
      estimateMinutes: minutes,
      pinnedStartAt: pinned,
      timeContext: timeContext,
      timeWindowHours: timeWindowHours,
      placeHours: placeHours,
      isDone: isDone,
      isRunning: isRunning,
      isEngaged: isDone || isRunning,
      isTimeboxed: isTimeboxed,
    );

/// The hours of a Place, read on the phone's clock.
PlaceHours _placeHours(TimeWindowHours hours) => (
      timeWindowId: null,
      timeWindowName: null,
      hours: hours,
      location: null,
    );

/// The limit edge drawn over a tile's bottom, or null when the tile has none.
Container? _limitEdge(WidgetTester tester, String outcomeId) {
  final finder = find.byKey(Key('day_timeline_limit_edge_${outcomeId}_1'));
  if (finder.evaluate().isEmpty) return null;
  return tester.widget<Container>(finder);
}

/// Whether the tile's own border is uniform: every side the same colour and
/// width. A rounded box border paints only when it is.
bool _borderIsUniform(WidgetTester tester, String outcomeId) {
  final container = tester.widget<Container>(
    find.byKey(Key('day_timeline_tile_${outcomeId}_1')),
  );
  final decoration = container.decoration! as BoxDecoration;
  final border = decoration.border! as Border;
  return border.top == border.bottom &&
      border.top == border.left &&
      border.top == border.right;
}

class _Calls {
  final pins = <(String, DateTime?)>[];
}

/// A Sprint recorded on [outcomeId], at [startedAt] local time.
TileSprintMark _sprint(
  String id,
  String outcomeId, {
  DateTime? startedAt,
  DateTime? endedAt,
}) =>
    TileSprintMark(
      id: id,
      outcomeId: outcomeId,
      startedAt: startedAt ?? DateTime(2030, 3, 15, 9, 10),
      endedAt: endedAt,
    );

/// A calendar that already holds today's events.
class _StubCalendarNotifier extends CalendarTimelineNotifier {
  _StubCalendarNotifier(this.events);

  final List<CalendarEvent> events;

  @override
  CalendarTimelineState build() => CalendarTimelineState(
        // A calendar with no events is a calendar that is not connected, which
        // is what the real one reads before the user switches it on.
        status: events.isEmpty
            ? CalendarTimelineStatus.notConnected
            : CalendarTimelineStatus.ready,
        events: events,
      );

  @override
  Future<void> refresh() async {}
}

/// The Evening Shutdown settings, read without a database.
class _StubShutdownNotifier extends ShutdownSettingsNotifier {
  @override
  ShutdownSettings build() => const ShutdownSettings();
}

Widget _app(
  List<DayTimelineEntry> entries, {
  Key? key,
  int availableMinutes = 240,
  DateTime? now,
  _Calls? calls,
  String scope = 'test',
  List<TileSprintMark> sprints = const [],
  List<CalendarEvent> calendarEvents = const [],
  double pixelsPerMinute = dayTimelinePhonePixelsPerMinute,
  double textScale = 1.0,
}) {
  return ProviderScope(
    key: key,
    overrides: [
      clockProvider.overrideWithValue(() => now ?? _origin),
      calendarTimelineProvider
          .overrideWith(() => _StubCalendarNotifier(calendarEvents)),
      shutdownSettingsProvider.overrideWith(() => _StubShutdownNotifier()),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: DayTimeline(
                scope: scope,
                entries: entries,
                flowOrigin: _origin,
                availableMinutes: availableMinutes,
                chunkUnitMinutes: 23,
                sprintMarks: sprints,
                pixelsPerMinute: pixelsPerMinute,
                onSetPinnedStart: (id, startAt) async =>
                    calls?.pins.add((id, startAt)),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Whether two rectangles overlap.
bool _overlaps(Rect a, Rect b) =>
    a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom;

/// The hour labels in the gutter, top to bottom: the hours the window draws.
List<String> _hourLabels(WidgetTester tester) => [
      for (final text in tester.widgetList<Text>(find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            RegExp(r'^\d{1,2}:\d{2} (AM|PM)$').hasMatch(widget.data ?? ''),
      )))
        text.data!,
    ];

void main() {
  testWidgets('a short and a long estimate each draw one tile, no sub-blocks',
      (tester) async {
    await tester.pumpWidget(_app([_entry('short', 15), _entry('long', 180)]));

    expect(find.byKey(const Key('day_timeline_tile_short_1')), findsOneWidget);
    expect(find.byKey(const Key('day_timeline_tile_long_1')), findsOneWidget);
    expect(find.byKey(const Key('day_timeline_tile_long_2')), findsNothing);
    expect(find.byKey(const Key('day_timeline_tray')), findsNothing);
  });

  testWidgets('an entry split around a set time is drawn as part 1 and part 2',
      (tester) async {
    // The set time leaves two 30-minute gaps; 50 minutes fits neither whole.
    await tester.pumpWidget(_app([
      _entry('blocker', 60, pinned: DateTime(2030, 3, 15, 9, 30)),
      _entry('split', 50),
    ], availableMinutes: 120));

    expect(find.byKey(const Key('day_timeline_tile_split_1')), findsOneWidget);
    expect(find.byKey(const Key('day_timeline_tile_split_2')), findsOneWidget);
    expect(find.textContaining('part 1'), findsOneWidget);
    expect(find.textContaining('part 2'), findsOneWidget);
    expect(find.byKey(const Key('day_timeline_tray')), findsNothing);
  });

  testWidgets('an entry that cannot be wholly placed is listed in the tray',
      (tester) async {
    await tester.pumpWidget(_app([
      _entry('blocker', 60, pinned: DateTime(2030, 3, 15, 9, 30)),
      _entry('big', 100),
    ], availableMinutes: 120));

    expect(find.byKey(const Key('day_timeline_tray')), findsOneWidget);
    expect(find.text('Not wholly placed'), findsOneWidget);
    expect(find.byKey(const Key('day_timeline_tray_set_time_big')),
        findsOneWidget);
    // Whatever fit is still drawn.
    expect(find.byKey(const Key('day_timeline_tile_big_1')), findsOneWidget);
  });

  testWidgets('an Outcome whose Time context allows no time today is flagged',
      (tester) async {
    final notToday = TimeContext.tryParse(jsonEncode({
      'days': [6]
    }))!;
    await tester.pumpWidget(_app([
      _entry('later', 30, timeContext: notToday),
    ]));

    expect(find.byKey(const Key('day_timeline_tray')), findsOneWidget);
    expect(find.text('Its time context allows no time today.'),
        findsOneWidget);
    expect(find.byKey(const Key('day_timeline_tile_later_1')), findsNothing);
  });

  testWidgets('an Outcome whose named time window does not open today says '
      'so by its own name', (tester) async {
    // The window opens on Saturdays only, and today is a Friday.
    final saturdayOnly = TimeWindowHours.create(
        {6: (startMinute: 11 * 60, endMinute: 20 * 60)})!;
    await tester.pumpWidget(_app([
      _entry('later', 30, timeWindowHours: saturdayOnly),
    ]));

    expect(find.byKey(const Key('day_timeline_tray')), findsOneWidget);
    expect(find.text('Its time window does not open today.'), findsOneWidget);
    expect(find.text('Its time context allows no time today.'), findsNothing);
    expect(find.byKey(const Key('day_timeline_tile_later_1')), findsNothing);
  });

  testWidgets('Set the time from the tray hands the chosen start back',
      (tester) async {
    final calls = _Calls();
    await tester.pumpWidget(_app([
      _entry('blocker', 60, pinned: DateTime(2030, 3, 15, 9, 30)),
      _entry('big', 100),
    ], availableMinutes: 120, calls: calls));

    await tester.tap(find.byKey(const Key('day_timeline_tray_set_time_big')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('set_time_value')), findsOneWidget);

    await tester.tap(find.byKey(const Key('set_time_later')));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('set_time_confirm')));
    await tester.tap(find.byKey(const Key('set_time_confirm')));
    await tester.pumpAndSettle();

    expect(calls.pins, hasLength(1));
    expect(calls.pins.single.$1, 'big');
    expect(calls.pins.single.$2, isNotNull);
  });

  testWidgets('tapping a tile opens the sheet, and a set time can be cleared',
      (tester) async {
    final calls = _Calls();
    await tester.pumpWidget(_app(
        [_entry('a', 30, pinned: DateTime(2030, 3, 15, 10))],
        calls: calls));

    await tester.tap(find.byKey(const Key('day_timeline_tile_a_1')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('set_time_clear')));
    await tester.tap(find.byKey(const Key('set_time_clear')));
    await tester.pumpAndSettle();

    expect(calls.pins, [('a', null)]);
  });

  testWidgets('a tile with no set time offers no way to clear one',
      (tester) async {
    await tester.pumpWidget(_app([_entry('a', 30)]));

    await tester.tap(find.byKey(const Key('day_timeline_tile_a_1')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('set_time_clear')), findsNothing);
  });

  testWidgets('dropping a tile on the timeline opens the sheet', (tester) async {
    await tester.pumpWidget(_app([_entry('a', 30), _entry('b', 30)]));

    final gesture = await tester
        .startGesture(tester.getCenter(find.byKey(const Key('day_timeline_tile_a_1'))));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(0, 90));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('set_time_value')), findsOneWidget);
  });

  testWidgets('planning more than the free time shows the overbooked notice',
      (tester) async {
    await tester.pumpWidget(
        _app([_entry('a', 60), _entry('b', 60)], availableMinutes: 90));

    expect(find.byKey(const Key('day_timeline_overbooked_notice')),
        findsOneWidget);
    expect(find.textContaining('Over by 30m'), findsOneWidget);
  });

  testWidgets('a plan inside the free time shows no overbooked notice',
      (tester) async {
    await tester.pumpWidget(_app([_entry('a', 60)], availableMinutes: 120));

    expect(find.byKey(const Key('day_timeline_overbooked_notice')),
        findsNothing);
    expect(find.textContaining('1h planned of 2h free'), findsOneWidget);
  });

  testWidgets('tile states: done, running and past-and-not-started',
      (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_app([
      _entry('done', 60, isDone: true),
      _entry('running', 60, isRunning: true),
      _entry('missed', 60),
      _entry('ahead', 60),
    ], now: DateTime(2030, 3, 15, 12, 30)));

    // A done tile carries a check and a running one a live dot; each says so
    // to a screen reader.
    expect(find.bySemanticsLabel('Done'), findsOneWidget);
    expect(find.bySemanticsLabel('Running'), findsOneWidget);
    // 'missed' sits at 11:00-12:00, after done and running; now is 12:30.
    expect(find.textContaining('Not started'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('a Timeboxed Outcome draws a heavier bottom edge', (tester) async {
    // The tile of a Timeboxed Action carries the limit edge (issue #923);
    // every other tile keeps the ordinary one.
    await tester.pumpWidget(_app([
      _entry('bounded', 30, isTimeboxed: true),
      _entry('open', 30),
    ]));

    expect(_limitEdge(tester, 'bounded'), isNotNull);
    expect(
      tester.getSize(find.byKey(const Key('day_timeline_limit_edge_bounded_1'))).height,
      4,
      reason: 'the limit edge is heavier than the tile\'s one-pixel border',
    );
    expect(_limitEdge(tester, 'open'), isNull);
    // The tile's own border stays uniform: a rounded box border paints only
    // when every side is the same colour, and the limit edge is the one side
    // that changes.
    expect(_borderIsUniform(tester, 'bounded'), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a Sprint is drawn in the lane and counted on its tile',
      (tester) async {
    await tester.pumpWidget(_app([
      _entry('a', 60),
    ], sprints: [
      _sprint('s1', 'a',
          startedAt: DateTime(2030, 3, 15, 9, 10),
          endedAt: DateTime(2030, 3, 15, 9, 33)),
    ]));

    expect(find.byKey(const Key('day_timeline_sprint_lane')), findsOneWidget);
    expect(find.byKey(const Key('day_timeline_sprint_s1')), findsOneWidget);
    expect(find.textContaining('1 sprint · 23m'), findsOneWidget);
  });

  testWidgets('two Sprints on one Outcome are counted as two', (tester) async {
    await tester.pumpWidget(_app([
      _entry('a', 60),
    ], sprints: [
      _sprint('s1', 'a',
          startedAt: DateTime(2030, 3, 15, 9, 10),
          endedAt: DateTime(2030, 3, 15, 9, 33)),
      _sprint('s2', 'a',
          startedAt: DateTime(2030, 3, 15, 9, 40),
          endedAt: DateTime(2030, 3, 15, 10, 3)),
    ]));

    expect(find.byKey(const Key('day_timeline_sprint_s1')), findsOneWidget);
    expect(find.byKey(const Key('day_timeline_sprint_s2')), findsOneWidget);
    expect(find.textContaining('2 sprints · 46m'), findsOneWidget);
  });

  testWidgets('a Sprint that ran outside the planned window is still drawn',
      (tester) async {
    // The plan is 09:00-10:00; the Sprint ran 10:10-10:33, past it.
    await tester.pumpWidget(_app([
      _entry('a', 60),
    ], availableMinutes: 60, sprints: [
      _sprint('s1', 'a',
          startedAt: DateTime(2030, 3, 15, 10, 10),
          endedAt: DateTime(2030, 3, 15, 10, 33)),
    ]));

    final lane =
        tester.getRect(find.byKey(const Key('day_timeline_sprint_lane')));
    final mark =
        tester.getRect(find.byKey(const Key('day_timeline_sprint_s1')));

    // The window grew to hold the Sprint: 09:00 to 11:00, not 09:00 to 10:00.
    expect(lane.height, 120 * dayTimelinePhonePixelsPerMinute);
    // The bar is inside the lane, so it is drawn rather than clipped away.
    expect(mark.top, greaterThanOrEqualTo(lane.top));
    expect(mark.bottom, lessThanOrEqualTo(lane.bottom));
  });

  testWidgets('a Sprint that arrives late grows the window, and the plan '
      'stays where it was', (tester) async {
    await tester.pumpWidget(_app([_entry('a', 60)], availableMinutes: 60));

    final laneBefore =
        tester.getRect(find.byKey(const Key('day_timeline_sprint_lane')));
    expect(laneBefore.height, 60 * dayTimelinePhonePixelsPerMinute);

    // The Sprint arrives by sync, after the timeline was drawn.
    await tester.pumpWidget(_app([_entry('a', 60)], availableMinutes: 60, sprints: [
      _sprint('s1', 'a',
          startedAt: DateTime(2030, 3, 15, 10, 10),
          endedAt: DateTime(2030, 3, 15, 10, 33)),
    ]));

    final lane =
        tester.getRect(find.byKey(const Key('day_timeline_sprint_lane')));
    final mark =
        tester.getRect(find.byKey(const Key('day_timeline_sprint_s1')));
    expect(lane.height, 120 * dayTimelinePhonePixelsPerMinute);
    expect(mark.bottom, lessThanOrEqualTo(lane.bottom));

    // The plan did not move: the tile still starts at the window's start and
    // is still the length it was. A record never re-flows a plan.
    final tile = tester.getRect(find.byKey(const Key('day_timeline_tile_a_1')));
    expect(tile.top, lane.top);
    expect(tile.height, 60 * dayTimelinePhonePixelsPerMinute - 2);
  });

  testWidgets('a running Sprint counts the time since it started',
      (tester) async {
    await tester.pumpWidget(_app([
      _entry('a', 60),
    ], now: DateTime(2030, 3, 15, 9, 40), sprints: [
      _sprint('s1', 'a', startedAt: DateTime(2030, 3, 15, 9, 10)),
    ]));

    expect(find.textContaining('1 sprint · 30m'), findsOneWidget);
  });

  testWidgets('a Sprint recorded in UTC is framed on the phone\'s clock',
      (tester) async {
    // The Sprint ran 90 minutes before the day started, and it was recorded
    // in UTC: the same instant, spelled on a different clock.
    final startedAt = _origin.toUtc().subtract(const Duration(minutes: 90));
    await tester.pumpWidget(_app([
      _entry('a', 60),
    ], availableMinutes: 60, sprints: [
      _sprint('s1', 'a', startedAt: startedAt),
    ]));

    // The hour lines are the phone's hours, so the first is the hour the
    // Sprint started in, read on the local clock.
    expect(_hourLabels(tester).first, '7:00 AM');
  });

  testWidgets('a Sprint of another day is not part of this day',
      (tester) async {
    await tester.pumpWidget(_app([
      _entry('a', 60),
    ], sprints: [
      _sprint('s1', 'a',
          startedAt: DateTime(2030, 3, 14, 9, 10),
          endedAt: DateTime(2030, 3, 14, 9, 33)),
    ]));

    expect(find.byKey(const Key('day_timeline_sprint_s1')), findsNothing);
    expect(find.textContaining('sprint'), findsNothing);
  });

  testWidgets('a Sprint on an Outcome with no tile is not drawn',
      (tester) async {
    await tester.pumpWidget(_app([
      _entry('a', 60),
    ], sprints: [
      _sprint('s1', 'other',
          startedAt: DateTime(2030, 3, 15, 9, 10),
          endedAt: DateTime(2030, 3, 15, 9, 33)),
    ]));

    expect(find.byKey(const Key('day_timeline_sprint_s1')), findsNothing);
    expect(find.textContaining('sprint'), findsNothing);
  });

  testWidgets('an Outcome that ran no Sprint counts none', (tester) async {
    await tester.pumpWidget(_app([_entry('a', 60)]));

    expect(find.byKey(const Key('day_timeline_sprint_lane')), findsOneWidget);
    expect(find.textContaining('sprint'), findsNothing);
  });

  testWidgets('a split Outcome counts its Sprints once', (tester) async {
    // The set time leaves two 30-minute gaps; 50 minutes fits neither whole.
    await tester.pumpWidget(_app([
      _entry('blocker', 60, pinned: DateTime(2030, 3, 15, 9, 30)),
      _entry('split', 50),
    ], availableMinutes: 120, sprints: [
      _sprint('s1', 'split',
          startedAt: DateTime(2030, 3, 15, 9, 10),
          endedAt: DateTime(2030, 3, 15, 9, 33)),
    ]));

    expect(find.byKey(const Key('day_timeline_tile_split_1')), findsOneWidget);
    expect(find.byKey(const Key('day_timeline_tile_split_2')), findsOneWidget);
    // The count is the Outcome's: it is on the piece that opens the tiles,
    // and on the other piece it is not.
    expect(find.textContaining('1 sprint · 23m'), findsOneWidget);
  });

  group('the day is drawn as part of the page', () {
    testWidgets('a tile is as tall as its time at the day\'s scale',
        (tester) async {
      await tester.pumpWidget(_app([_entry('a', 60)]));

      final tile = tester.getRect(find.byKey(const Key('day_timeline_tile_a_1')));
      expect(tile.height, 60 * dayTimelinePhonePixelsPerMinute - 2);
    });

    testWidgets('the wide layout draws the day at its larger scale',
        (tester) async {
      await tester.pumpWidget(_app([_entry('a', 60)],
          pixelsPerMinute: dayTimelineWidePixelsPerMinute));

      final tile = tester.getRect(find.byKey(const Key('day_timeline_tile_a_1')));
      expect(tile.height, 60 * dayTimelineWidePixelsPerMinute - 2);
    });

    testWidgets('the day is not a scroll box of its own', (tester) async {
      await tester.pumpWidget(_app([_entry('a', 60)]));

      expect(find.byKey(const Key('day_timeline_canvas')), findsOneWidget);
      final canvas = find.byKey(const Key('day_timeline_canvas'));
      expect(
        find.descendant(of: canvas, matching: find.byType(Scrollable)),
        findsNothing,
        reason: 'the day scrolls with the page, not inside a box of its own',
      );
    });

    testWidgets('the now line says the time it is at', (tester) async {
      await tester.pumpWidget(_app([_entry('a', 60)],
          now: DateTime(2030, 3, 15, 11, 34)));

      expect(find.byKey(const Key('day_timeline_now_label')), findsOneWidget);
      expect(find.text('Now 11:34 AM'), findsOneWidget);
    });

    testWidgets('the now line is not drawn outside the day', (tester) async {
      await tester.pumpWidget(_app([_entry('a', 60)],
          now: DateTime(2030, 3, 14, 11, 34)));

      expect(find.byKey(const Key('day_timeline_now_label')), findsNothing);
    });

    testWidgets('the now label does not cover the line at twice the text size',
        (tester) async {
      await tester.pumpWidget(_app([_entry('a', 60)],
          now: DateTime(2030, 3, 15, 11, 34), textScale: 2.0));

      final label =
          tester.getRect(find.byKey(const Key('day_timeline_now_label')));
      final line =
          tester.getRect(find.byKey(const Key('day_timeline_now_line')));

      expect(label.bottom, lessThanOrEqualTo(line.top),
          reason: 'the label sits above the line: the label is $label and the '
              'line is $line');
    });
  });

  group('overlapping tiles', () {
    testWidgets('three tiles the user set over each other sit side by side',
        (tester) async {
      await tester.pumpWidget(_app([
        _entry('one', 30, pinned: DateTime(2030, 3, 15, 9)),
        _entry('two', 30, pinned: DateTime(2030, 3, 15, 9, 15)),
        _entry('three', 30, pinned: DateTime(2030, 3, 15, 9, 30)),
      ]));

      final one =
          tester.getRect(find.byKey(const Key('day_timeline_tile_one_1')));
      final two =
          tester.getRect(find.byKey(const Key('day_timeline_tile_two_1')));
      final three =
          tester.getRect(find.byKey(const Key('day_timeline_tile_three_1')));

      expect(_overlaps(one, two), isFalse,
          reason: 'the two tiles the user set over each other do not overlap');
      expect(_overlaps(one, three), isFalse);
      expect(_overlaps(two, three), isFalse);
    });

    testWidgets('two tiles kept at the same window and the tile they cover '
        'take a lane each', (tester) async {
      // A window of 11:00 to 12:00, too short for a two-hour Outcome. Both
      // Outcomes are kept at its start, over the tile pinned there.
      final tooShort = _fridayWindow(11 * 60, 12 * 60);
      await tester.pumpWidget(_app([
        _entry('plain', 30, pinned: DateTime(2030, 3, 15, 11)),
        _entry('kept1', 120, timeContext: tooShort),
        _entry('kept2', 120, timeContext: tooShort),
      ]));

      final plain =
          tester.getRect(find.byKey(const Key('day_timeline_tile_plain_1')));
      final kept1 =
          tester.getRect(find.byKey(const Key('day_timeline_tile_kept1_1')));
      final kept2 =
          tester.getRect(find.byKey(const Key('day_timeline_tile_kept2_1')));

      expect(_overlaps(plain, kept1), isFalse);
      expect(_overlaps(plain, kept2), isFalse);
      expect(_overlaps(kept1, kept2), isFalse);
      expect(kept1.left, greaterThanOrEqualTo(plain.right),
          reason: 'the kept tiles are on the right of the tile they cover');
      expect(kept2.left, greaterThanOrEqualTo(plain.right));
    });
  });

  group('calendar events', () {
    testWidgets('an event is drawn in a column of its own, beside the tiles',
        (tester) async {
      await tester.pumpWidget(_app([
        _entry('a', 60, pinned: DateTime(2030, 3, 15, 10)),
      ], calendarEvents: [
        CalendarEvent(
          id: 'standup',
          title: 'Standup',
          start: DateTime(2030, 3, 15, 9, 30),
          end: DateTime(2030, 3, 15, 10),
        ),
      ]));

      final event =
          tester.getRect(find.byKey(const Key('day_timeline_event_standup')));
      final tile =
          tester.getRect(find.byKey(const Key('day_timeline_tile_a_1')));

      expect(event.right, lessThanOrEqualTo(tile.left),
          reason: 'the event is in the column beside the tiles');
      expect(_overlaps(event, tile), isFalse);
    });

    testWidgets('two events over each other sit side by side', (tester) async {
      await tester.pumpWidget(_app([
        _entry('a', 60, pinned: DateTime(2030, 3, 15, 11)),
      ], calendarEvents: [
        CalendarEvent(
          id: 'one',
          title: 'One',
          start: DateTime(2030, 3, 15, 9, 30),
          end: DateTime(2030, 3, 15, 10, 30),
        ),
        CalendarEvent(
          id: 'two',
          title: 'Two',
          start: DateTime(2030, 3, 15, 10),
          end: DateTime(2030, 3, 15, 10, 45),
        ),
      ]));

      final one =
          tester.getRect(find.byKey(const Key('day_timeline_event_one')));
      final two =
          tester.getRect(find.byKey(const Key('day_timeline_event_two')));

      expect(_overlaps(one, two), isFalse,
          reason: 'the two events the calendar holds over each other do not '
              'overlap');
    });

    testWidgets('a tile the user set over an event says so', (tester) async {
      await tester.pumpWidget(_app([
        _entry('a', 60, pinned: DateTime(2030, 3, 15, 9, 45)),
      ], calendarEvents: [
        CalendarEvent(
          id: 'standup',
          title: 'Standup',
          start: DateTime(2030, 3, 15, 9, 30),
          end: DateTime(2030, 3, 15, 10),
        ),
      ]));

      expect(find.text('Overlaps Standup'), findsOneWidget);
    });

    testWidgets('with no event the tiles take the whole column',
        (tester) async {
      await tester.pumpWidget(
          _app([_entry('a', 60)], key: const ValueKey('no-event')));
      final withoutEvent =
          tester.getRect(find.byKey(const Key('day_timeline_tile_a_1')));

      await tester.pumpWidget(_app([_entry('a', 60)],
          key: const ValueKey('event'),
          calendarEvents: [
            CalendarEvent(
              id: 'one',
              title: 'One',
              start: DateTime(2030, 3, 15, 9, 30),
              end: DateTime(2030, 3, 15, 10, 30),
            ),
          ]));
      final withEvent =
          tester.getRect(find.byKey(const Key('day_timeline_tile_a_1')));

      expect(withoutEvent.width, greaterThan(withEvent.width),
          reason: 'the event takes a column of its own, so the tile is '
              'narrower');
      expect(withEvent.left, greaterThan(withoutEvent.left),
          reason: 'the tiles start after the column the event stands in');
    });

    testWidgets('a short tile the user set over an event says so',
        (tester) async {
      final semantics = tester.ensureSemantics();
      // Ten minutes is too short for the chip that names the event.
      await tester.pumpWidget(_app([
        _entry('a', 10, pinned: DateTime(2030, 3, 15, 12, 15)),
      ], calendarEvents: [
        CalendarEvent(
          id: 'lunch',
          title: 'Lunch',
          start: DateTime(2030, 3, 15, 12),
          end: DateTime(2030, 3, 15, 13),
        ),
      ]));

      expect(find.bySemanticsLabel('Overlaps Lunch'), findsOneWidget);
      expect(find.text('Overlaps Lunch'), findsNothing,
          reason: 'the tile has no room for the chip that names the event');
      semantics.dispose();
    });
  });

  group('the states a tile is drawn in', () {
    // The colours of the states live in docs/DESIGN.md § Timeline tile, and
    // the tile draws them by construction: a test says which state a tile is
    // in and what it shows, not what colour it is (docs/TESTING.md).
    testWidgets('a done tile carries a check that says so', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(_app([_entry('a', 60, isDone: true)]));

      expect(find.bySemanticsLabel('Done'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('a running tile carries a dot that says so', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(_app([_entry('a', 60, isRunning: true)]));

      expect(find.bySemanticsLabel('Running'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('a tile that was not started says so in its line',
        (tester) async {
      // The tile ran from 11:00 to 12:00 and now is 12:30, so it was never
      // started. The one after it is still to come.
      await tester.pumpWidget(_app([
        _entry('missed', 60, pinned: DateTime(2030, 3, 15, 11)),
        _entry('ahead', 60, pinned: DateTime(2030, 3, 15, 12)),
      ], now: DateTime(2030, 3, 15, 12, 30)));

      expect(find.textContaining('Not started'), findsOneWidget);
    });

    testWidgets('a tile that was not started is drawn with a dashed border, '
        'not a filled-in one', (tester) async {
      await tester.pumpWidget(_app([
        _entry('missed', 60, pinned: DateTime(2030, 3, 15, 11)),
        _entry('ahead', 60, pinned: DateTime(2030, 3, 15, 12)),
      ], now: DateTime(2030, 3, 15, 12, 30)));

      final container = tester.widget<Container>(
          find.byKey(const Key('day_timeline_tile_missed_1')));
      final decoration = container.decoration! as BoxDecoration;

      expect(decoration.border, isNull,
          reason: 'a dashed border is drawn, not filled in');
      expect(find.byType(CustomPaint), findsWidgets);
    });
  });

  group('an Outcome kept at the start of its window', () {
    // A window of 11:00 to 12:00, too short for a two-hour Outcome.
    final tooShort = _fridayWindow(11 * 60, 12 * 60);

    testWidgets('the tile says the window is too short', (tester) async {
      await tester.pumpWidget(_app([
        _entry('kept', 120, timeContext: tooShort),
      ]));

      expect(find.byKey(const Key('day_timeline_tile_kept_1')), findsOneWidget);
      expect(find.byKey(const Key('day_timeline_tile_kept_2')), findsNothing);
      expect(find.textContaining('Window too short'), findsOneWidget);
      // It stays in the Plan: nothing is dropped into the tray.
      expect(find.byKey(const Key('day_timeline_tray')), findsNothing);
    });

    testWidgets('a short tile says it on its one line too', (tester) async {
      // 45 minutes in a 30-minute window: kept whole, and too short to
      // draw a detail line of its own.
      await tester.pumpWidget(_app([
        _entry('kept', 45, timeContext: _fridayWindow(11 * 60, 11 * 60 + 30)),
      ]));

      expect(find.textContaining('Window too short'), findsOneWidget);
    });

    testWidgets('the plan says why, in words', (tester) async {
      await tester.pumpWidget(_app([
        _entry('kept', 120, timeContext: tooShort),
      ]));

      expect(
        find.byKey(const Key('day_timeline_window_nudge_kept')),
        findsOneWidget,
      );
      expect(
        find.text('"Title kept" needs 2h, more than its window gives. '
            'It stays in your Plan, at 11:00 AM.'),
        findsOneWidget,
      );
    });

    testWidgets('a window that is already full says so', (tester) async {
      // The plan is full from 11:00 to 12:00, and the Outcome's window is
      // that hour.
      await tester.pumpWidget(_app([
        _entry('blocker', 60, pinned: DateTime(2030, 3, 15, 11)),
        _entry('kept', 60, timeContext: tooShort),
      ]));

      expect(find.textContaining('Window full'), findsOneWidget);
      expect(
        find.text('"Title kept"\'s window is already full. It stays in your '
            'Plan, at 11:00 AM, over what is there.'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('day_timeline_tray')), findsNothing);
    });

    testWidgets('the kept tile and the tile it overlaps sit side by side',
        (tester) async {
      await tester.pumpWidget(_app([
        _entry('plain', 30),
        _entry('blocker', 60, pinned: DateTime(2030, 3, 15, 11)),
        _entry('kept', 60, timeContext: tooShort),
      ]));

      final plain =
          tester.getRect(find.byKey(const Key('day_timeline_tile_plain_1')));
      final blocker =
          tester.getRect(find.byKey(const Key('day_timeline_tile_blocker_1')));
      final kept =
          tester.getRect(find.byKey(const Key('day_timeline_tile_kept_1')));

      expect(kept.left, closeTo(blocker.right, 1),
          reason: 'the kept tile is in the right half');
      expect(blocker.width, closeTo(plain.width / 2, 1),
          reason: 'the overlapped tile is in the left half');
      expect(kept.width, closeTo(plain.width / 2, 1),
          reason: 'the kept tile is in the right half');
    });

    testWidgets('a kept tile drawn over another tile sits beside it',
        (tester) async {
      // The kept tile is 15 minutes long, but it needs a line of its own to
      // say why, so it is drawn taller than its time: it reaches past
      // 11:15, over the tile that starts there. The two times do not
      // overlap, but the two tiles do.
      await tester.pumpWidget(_app([
        _entry('kept', 15, timeContext: _fridayWindow(11 * 60, 11 * 60 + 10)),
        _entry('plain', 30, pinned: DateTime(2030, 3, 15, 11, 15)),
      ]));

      final plain =
          tester.getRect(find.byKey(const Key('day_timeline_tile_plain_1')));
      final kept =
          tester.getRect(find.byKey(const Key('day_timeline_tile_kept_1')));

      expect(kept.left, closeTo(plain.right, 1),
          reason: 'the kept tile is in the right half');
      expect(kept.width, closeTo(plain.width, 1),
          reason: 'the tile it is drawn over is in the left half');
    });

    testWidgets('tapping the left half reaches the tile underneath',
        (tester) async {
      await tester.pumpWidget(_app([
        _entry('blocker', 60, pinned: DateTime(2030, 3, 15, 11)),
        _entry('kept', 60, timeContext: tooShort),
      ]));

      final blocker =
          tester.getRect(find.byKey(const Key('day_timeline_tile_blocker_1')));
      await tester.tapAt(Offset(blocker.left + 8, blocker.center.dy));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('set_time_value')), findsOneWidget);
      // The sheet is open for the tile underneath: its title is on the sheet
      // as well as on the tile behind it.
      expect(find.text('Title blocker'), findsNWidgets(2));
      expect(find.text('Title kept'), findsOneWidget);
    });

    testWidgets('a kept tile that overlaps nothing keeps the whole column',
        (tester) async {
      await tester.pumpWidget(_app([
        _entry('plain', 30),
        _entry('kept', 120, timeContext: tooShort),
      ]));

      final plain =
          tester.getRect(find.byKey(const Key('day_timeline_tile_plain_1')));
      final kept =
          tester.getRect(find.byKey(const Key('day_timeline_tile_kept_1')));

      expect(kept.width, closeTo(plain.width, 1),
          reason: 'a tile that overlaps nothing keeps the whole column');
    });

    testWidgets('the kept tile says why on a line of its own', (tester) async {
      // The kept tile is in the right half, beside the entry it overlaps. The
      // reason has a line of its own, so the narrow column cannot crowd it
      // out of the tile.
      await tester.pumpWidget(_app([
        _entry('blocker', 30, pinned: DateTime(2030, 3, 15, 11)),
        _entry('kept', 120, timeContext: tooShort),
      ]));

      final reason = find.text('Window too short');
      expect(reason, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(reason);
      expect(paragraph.didExceedMaxLines, isFalse,
          reason: 'the reason is not cut off');
    });

    testWidgets('a window that is already full says so on its own line too',
        (tester) async {
      await tester.pumpWidget(_app([
        _entry('blocker', 60, pinned: DateTime(2030, 3, 15, 11)),
        _entry('kept', 60, timeContext: tooShort),
      ]));

      final reason = find.text('Window full');
      expect(reason, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(reason);
      expect(paragraph.didExceedMaxLines, isFalse,
          reason: 'the reason is not cut off');
    });

    testWidgets('a short tile in a half column keeps its title in the tile',
        (tester) async {
      // A narrow screen: the tile beside the kept one has half the lane, and
      // its one line holds the title and the metadata together.
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_app([
        _entry('plain', 30, pinned: DateTime(2030, 3, 15, 11)),
        _entry('kept', 60, timeContext: tooShort),
      ], sprints: [
        _sprint('s1', 'plain',
            startedAt: DateTime(2030, 3, 15, 11, 5),
            endedAt: DateTime(2030, 3, 15, 11, 20)),
      ]));

      final plain =
          tester.getRect(find.byKey(const Key('day_timeline_tile_plain_1')));
      final kept =
          tester.getRect(find.byKey(const Key('day_timeline_tile_kept_1')));
      final title = tester.getRect(find.text('Title plain'));

      expect(plain.right, closeTo(kept.left, 1),
          reason: 'the short tile is in the left half');
      expect(title.right, lessThanOrEqualTo(plain.right),
          reason: 'the metadata does not push the title out of the tile');
      expect(title.width, greaterThan(0));
    });

    testWidgets('a kept tile near the end of the day is not cut off',
        (tester) async {
      // The day runs 09:00 to 17:00. The Outcome is kept at 16:40, and its
      // tile is drawn taller than its fifteen minutes, because it carries a
      // line of its own to say why. The canvas has to be tall enough to hold
      // it, or the reason is cut off at the bottom of the day.
      await tester.pumpWidget(_app([
        _entry('kept', 15,
            timeContext: _fridayWindow(16 * 60 + 40, 16 * 60 + 50)),
      ], availableMinutes: 480));

      final tile = find.byKey(const Key('day_timeline_tile_kept_1'));
      final canvas = find.byKey(const Key('day_timeline_canvas'));

      final tileRect = tester.getRect(tile);
      final canvasRect = tester.getRect(canvas);

      expect(tileRect.bottom, lessThanOrEqualTo(canvasRect.bottom + 0.01),
          reason: 'the tile is drawn inside the day');
      expect(find.text('Window too short'), findsOneWidget);
    });
  });

  group('an Outcome whose place\'s hours govern', () {
    // The user never set a window on this Outcome: the words say "place" and
    // "hours", not "window".
    final tooShort = TimeWindowHours.create(
        {5: (startMinute: 11 * 60, endMinute: 12 * 60)})!;

    testWidgets('the tray says the place does not open today', (tester) async {
      // The place opens on Saturdays only, and today is a Friday.
      final saturdayOnly = TimeWindowHours.create(
          {6: (startMinute: 11 * 60, endMinute: 20 * 60)})!;
      await tester.pumpWidget(_app([
        _entry('later', 30, placeHours: _placeHours(saturdayOnly)),
      ]));

      expect(find.byKey(const Key('day_timeline_tray')), findsOneWidget);
      expect(find.text('Its place does not open today.'), findsOneWidget);
      expect(find.text('Its time window does not open today.'), findsNothing);
      expect(find.text('Its time context allows no time today.'), findsNothing);
    });

    testWidgets('a tile kept whole says the hours are too short',
        (tester) async {
      await tester.pumpWidget(_app([
        _entry('kept', 120, placeHours: _placeHours(tooShort)),
      ]));

      expect(find.text('Hours too short'), findsOneWidget);
      expect(find.text('Window too short'), findsNothing);
      expect(
        find.text('"Title kept" needs 2h, more than its place\'s hours give. '
            'It stays in your Plan, at 11:00 AM.'),
        findsOneWidget,
      );
      expect(
        find.textContaining('more than its window gives'),
        findsNothing,
      );
    });

    testWidgets('a tile kept over a full hour says the hours are full',
        (tester) async {
      await tester.pumpWidget(_app([
        _entry('blocker', 60, pinned: DateTime(2030, 3, 15, 11)),
        _entry('kept', 60, placeHours: _placeHours(tooShort)),
      ]));

      expect(find.text('Hours full'), findsOneWidget);
      expect(find.text('Window full'), findsNothing);
      expect(
        find.text('"Title kept"\'s place hours are already full. It stays in '
            'your Plan, at 11:00 AM, over what is there.'),
        findsOneWidget,
      );
      expect(find.textContaining('window is already full'), findsNothing);
    });
  });
}
