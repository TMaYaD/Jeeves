import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/day_timeline.dart';
import 'package:jeeves/models/shutdown_settings.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/calendar_timeline_provider.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/shutdown_settings_provider.dart';
import 'package:jeeves/services/calendar/calendar_types.dart';
import 'package:jeeves/widgets/day_timeline/day_timeline.dart';
import 'package:jeeves/widgets/day_timeline/plan_and_timeline_layout.dart';
import 'package:jeeves/widgets/day_timeline/timeline_tile_body.dart';

/// A Friday at 09:00.
final _origin = DateTime(2030, 3, 15, 9);

TimeContext _fridayWindow(int startMinute, int endMinute) =>
    TimeContext.create(
        days: {5}, startMinute: startMinute, endMinute: endMinute)!;

DayTimelineEntry _entry(
  String id,
  int minutes, {
  DateTime? pinned,
  TimeContext? timeContext,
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
      isDone: isDone,
      isRunning: isRunning,
      isEngaged: isDone || isRunning,
      isTimeboxed: isTimeboxed,
    );

class _StubCalendarNotifier extends CalendarTimelineNotifier {
  _StubCalendarNotifier(this.events);

  final List<CalendarEvent> events;

  @override
  CalendarTimelineState build() => CalendarTimelineState(
        status: CalendarTimelineStatus.ready,
        events: events,
      );

  @override
  Future<void> refresh() async {}
}

class _StubShutdownNotifier extends ShutdownSettingsNotifier {
  @override
  ShutdownSettings build() => const ShutdownSettings();
}

/// The day's Plan, in the layout the Now page uses, so the day is drawn at
/// the scale the layout gives it.
Widget _app({
  required List<DayTimelineEntry> entries,
  List<CalendarEvent> events = const [],
  List<TileSprintMark> sprints = const [],
  DateTime? now,
  double textScale = 1.0,
}) {
  return ProviderScope(
    overrides: [
      clockProvider.overrideWithValue(() => now ?? _origin),
      if (events.isNotEmpty)
        calendarTimelineProvider
            .overrideWith(() => _StubCalendarNotifier(events)),
      shutdownSettingsProvider.overrideWith(() => _StubShutdownNotifier()),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: SingleChildScrollView(
              child: PlanAndTimelineLayout(
                timelineHeading: "Today's Schedule",
                timelineBuilder: (isWide) => DayTimeline(
                  scope: 'test',
                  entries: entries,
                  flowOrigin: _origin,
                  availableMinutes: 240,
                  chunkUnitMinutes: 23,
                  sprintMarks: sprints,
                  pixelsPerMinute: isWide
                      ? dayTimelineWidePixelsPerMinute
                      : dayTimelinePhonePixelsPerMinute,
                  onSetPinnedStart: (id, startAt) async {},
                ),
                planHeading: "Today's Tasks",
                planChildren: const [],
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

/// The keys of the tiles the day draws.
List<String> _tileKeys(WidgetTester tester) {
  final keys = find
      .byWidgetPredicate((widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith('day_timeline_tile_'))
      .evaluate()
      .map((element) => (element.widget.key! as ValueKey<String>).value)
      .toList()
    ..sort();
  return keys;
}

/// The rects of the tiles the day draws, by key.
Map<String, Rect> _tileRects(WidgetTester tester) {
  final rects = <String, Rect>{};
  for (final element in find
      .byWidgetPredicate((widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith('day_timeline_tile_'))
      .evaluate()) {
    final key = (element.widget.key! as ValueKey<String>).value;
    rects[key] = tester.getRect(find.byWidget(element.widget));
  }
  return rects;
}

/// The rects of the events the day draws, by key.
Map<String, Rect> _eventRects(WidgetTester tester) {
  final rects = <String, Rect>{};
  for (final element in find
      .byWidgetPredicate((widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>)
              .value
              .startsWith('day_timeline_event_'))
      .evaluate()) {
    final key = (element.widget.key! as ValueKey<String>).value;
    rects[key] = tester.getRect(find.byWidget(element.widget));
  }
  return rects;
}

/// The Outcome a tile belongs to: the key ends with the piece's number.
String _outcomeOf(String tileKey) {
  final withoutPrefix = tileKey.replaceFirst('day_timeline_tile_', '');
  final lastUnderscore = withoutPrefix.lastIndexOf('_');
  return lastUnderscore < 0
      ? withoutPrefix
      : withoutPrefix.substring(0, lastUnderscore);
}

/// Whether two lines of the tile are drawn on top of each other.
bool _tileTextOverlaps(WidgetTester tester, String tileKey) {
  final lines = find.descendant(
    of: find.byKey(ValueKey(tileKey)),
    matching: find.byType(RichText),
  );
  final rects = [
    for (final element in lines.evaluate())
      (element.renderObject! as RenderParagraph).localToGlobal(Offset.zero) &
          (element.renderObject! as RenderParagraph).size,
  ];
  for (var i = 0; i < rects.length; i++) {
    for (var j = i + 1; j < rects.length; j++) {
      if (rects[i].overlaps(rects[j])) return true;
    }
  }
  return false;
}

/// The state each tile is drawn in, by key.
Map<String, String> _tileStates(WidgetTester tester) {
  final states = <String, String>{};
  for (final key in _tileKeys(tester)) {
    final body = tester.widget<TimelineTileBody>(find.descendant(
      of: find.byKey(ValueKey(key)),
      matching: find.byType(TimelineTileBody),
    ));
    states[key] = body.state.name;
  }
  return states;
}

void main() {
  final crowded = [
    _entry('short1', 15),
    _entry('short2', 10),
    _entry('one', 30, pinned: DateTime(2030, 3, 15, 11)),
    _entry('two', 30, pinned: DateTime(2030, 3, 15, 11, 15)),
    _entry('three', 30, pinned: DateTime(2030, 3, 15, 11, 30)),
    _entry('kept', 120, timeContext: _fridayWindow(14 * 60, 15 * 60)),
    _entry('bounded', 30, isTimeboxed: true),
    _entry('blocker', 60, pinned: DateTime(2030, 3, 15, 12, 30)),
    _entry('split', 50, timeContext: _fridayWindow(12 * 60, 14 * 60)),
  ];
  final crowdedEvents = [
    CalendarEvent(
      id: 'standup',
      title: 'Standup',
      start: DateTime(2030, 3, 15, 9, 30),
      end: DateTime(2030, 3, 15, 10),
    ),
    CalendarEvent(
      id: 'call',
      title: 'Accountant call',
      start: DateTime(2030, 3, 15, 9, 45),
      end: DateTime(2030, 3, 15, 10, 30),
    ),
  ];
  final empty = <DayTimelineEntry>[];
  final emptyEvents = [
    CalendarEvent(
      id: 'one',
      title: 'Standup',
      start: DateTime(2030, 3, 15, 9, 30),
      end: DateTime(2030, 3, 15, 10),
    ),
  ];
  final running = [
    _entry('live', 60, pinned: DateTime(2030, 3, 15, 11), isRunning: true),
  ];
  final runningSprints = [
    TileSprintMark(
      id: 's1',
      outcomeId: 'live',
      startedAt: DateTime(2030, 3, 15, 11),
      endedAt: null,
    ),
  ];

  final widths = <(String, Size)>[
    ('a phone', Size(360, 800)),
    ('a wide screen', Size(1280, 900)),
  ];
  final scales = <(String, double)>[
    ('the usual text size', 1.0),
    ('twice the text size', 2.0),
  ];

  for (final (widthName, size) in widths) {
    for (final (scaleName, scale) in scales) {
      group('the day on $widthName at $scaleName', () {
        testWidgets('a crowded day is legible', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(_app(
            entries: crowded,
            events: crowdedEvents,
            textScale: scale,
          ));

          expect(tester.takeException(), isNull);

          final tiles = _tileRects(tester);
          final events = _eventRects(tester);
          expect(tiles, isNotEmpty);
          expect(events.length, 2);

          // No two tiles overlap, and no tile covers an event.
          final keys = tiles.keys.toList();
          for (var i = 0; i < keys.length; i++) {
            for (var j = i + 1; j < keys.length; j++) {
              expect(_overlaps(tiles[keys[i]]!, tiles[keys[j]]!), isFalse,
                  reason: '${keys[i]} and ${keys[j]} do not overlap');
            }
            for (final event in events.values) {
              expect(_overlaps(tiles[keys[i]]!, event), isFalse,
                  reason: '${keys[i]} does not cover an event');
            }
          }

          // Every title is drawn inside its own tile.
          for (final key in keys) {
            final outcome = _outcomeOf(key);
            // Scoped to the tile: the plan's own lines name the Outcomes too.
            final title = find.descendant(
              of: find.byKey(ValueKey(key)),
              matching: find.textContaining('Title $outcome'),
            );
            expect(title, findsWidgets);
            for (final element in title.evaluate()) {
              final rect = tester.getRect(find.byWidget(element.widget));
              expect(tiles[key]!.contains(rect.topLeft), isTrue,
                  reason: 'the title of $key is inside its tile: '
                      'the tile is ${tiles[key]} and the title is $rect');
              expect(tiles[key]!.contains(rect.bottomRight), isTrue,
                  reason: 'the title of $key is inside its tile: '
                      'the tile is ${tiles[key]} and the title is $rect');
            }
          }

          // A tile shorter than 40 pixels shows one line only.
          for (final key in keys) {
            if (tiles[key]!.height >= 40) continue;
            expect(
              find.descendant(
                  of: find.byKey(ValueKey(key)),
                  matching: find.textContaining('–')),
              findsNothing,
              reason: '$key is too short for a line of its own',
            );
          }

          // No two lines of a tile are drawn on top of each other.
          for (final key in keys) {
            expect(_tileTextOverlaps(tester, key), isFalse,
                reason: 'the lines of $key are drawn one under another');
          }
        });

        testWidgets('an empty day is legible', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(_app(
            entries: empty,
            events: emptyEvents,
            textScale: scale,
          ));

          expect(tester.takeException(), isNull);
          expect(_tileRects(tester), isEmpty);
          expect(_eventRects(tester).length, 1);
        });

        testWidgets('a day with a live Sprint is legible', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(_app(
            entries: running,
            sprints: runningSprints,
            now: DateTime(2030, 3, 15, 11, 30),
            textScale: scale,
          ));

          expect(tester.takeException(), isNull);
          expect(
              find.byKey(const Key('day_timeline_now_label')), findsOneWidget);
          expect(find.text('Now 11:30 AM'), findsOneWidget);
          expect(_tileRects(tester).length, 1);

          // No two lines of the tile are drawn on top of each other.
          for (final key in _tileKeys(tester)) {
            expect(_tileTextOverlaps(tester, key), isFalse,
                reason: 'the lines of $key are drawn one under another');
          }
        });
      });
    }
  }

  testWidgets('the same tiles are drawn at every width', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_app(entries: crowded, events: crowdedEvents));
    final narrow = _tileKeys(tester);
    final narrowStates = _tileStates(tester);

    tester.view.physicalSize = const Size(1280, 900);
    await tester.pumpWidget(_app(entries: crowded, events: crowdedEvents));
    final wide = _tileKeys(tester);

    expect(wide, narrow);
    expect(_tileStates(tester), narrowStates,
        reason: 'the same tiles are drawn in the same states at every width');
  });
}
