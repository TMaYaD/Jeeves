import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/autoflow.dart';
import '../../models/batch_suggestion.dart';
import '../../models/calendar_day.dart';
import '../../models/day_timeline.dart';
import '../../providers/calendar_timeline_provider.dart';
import '../../providers/clock_provider.dart';
import '../../providers/day_timeline_provider.dart';
import '../../providers/shutdown_settings_provider.dart';
import '../../services/calendar/calendar_types.dart';
import '../capacity_bar.dart';
import 'batch_suggestion_sheet.dart';
import 'set_time_sheet.dart';
import 'timeline_lanes.dart';
import 'timeline_tile_body.dart';

/// The pixels one minute of the day takes in the stacked layout, where the
/// timeline sits above the Plan's rows.
const double dayTimelinePhonePixelsPerMinute = 1.2;

/// The pixels one minute of the day takes in the two-pane layout, where the
/// timeline sits beside the Plan's rows and has the width to spend.
const double dayTimelineWidePixelsPerMinute = 1.5;

/// Today's Plan on a day timeline: a capacity bar, one tile per piece of each
/// Plan entry at its suggested time, the lane of Sprints done at the tiles'
/// right edge, and the "Not wholly placed" tray for entries Autoflow could not
/// wholly place.
///
/// The widget owns no stored data. Its caller supplies the entries, the flow
/// origin and the typed available minutes, the Sprints done ([sprintMarks]),
/// and receives the one thing the user can change: a time they set (or clear)
/// for an entry, through [onSetPinnedStart].
///
/// When a calendar is connected the widget reads today's events itself
/// ([calendarTimelineProvider]), draws them in their own column, lays the Plan
/// out around them, and ends the day at the Evening Shutdown time instead of
/// using the typed minutes. The events live in memory only; see that
/// provider.
class DayTimeline extends ConsumerStatefulWidget {
  const DayTimeline({
    super.key,
    required this.scope,
    required this.entries,
    required this.flowOrigin,
    required this.availableMinutes,
    required this.chunkUnitMinutes,
    required this.onSetPinnedStart,
    this.events = const [],
    this.sprintMarks = const [],
    this.carriedOnSprints = const [],
    this.onAcceptBatch,
    this.onDeclineBatch,
    this.pixelsPerMinute = dayTimelinePhonePixelsPerMinute,
  });

  /// What the layout belongs to: the planning draft, or one session. A layout
  /// remembered for another scope is not reused.
  final String scope;
  final List<DayTimelineEntry> entries;

  /// Nothing new is placed before this; the day window starts here.
  final DateTime flowOrigin;
  final int availableMinutes;

  /// One sprint plus its short break.
  final int chunkUnitMinutes;

  /// Called with the time the user chose, or null for "Let Jeeves move it".
  final Future<void> Function(String outcomeId, DateTime? startAt)
      onSetPinnedStart;
  final List<BusyInterval> events;

  /// The Sprints done, read from the Sprint record (#910). Each is drawn in
  /// the lane at the tile's right edge, at its real time, and counted in the
  /// tile it ran on.
  final List<TileSprintMark> sprintMarks;

  /// The Sprints the user carried on with past a Timeboxed limit. The day makes
  /// room for each, and the later suggested times that move are announced.
  final List<CarriedOnSprint> carriedOnSprints;

  /// The small-task suggestion (issue #407). Called with the start time of each
  /// accepted member; null on a timeline that stores nothing, which then shows
  /// no suggestion.
  final Future<void> Function(Map<String, DateTime> startByOutcomeId)?
      onAcceptBatch;

  /// Called with the Outcomes of a suggestion the user answered "Not today".
  final Future<void> Function(List<String> outcomeIds)? onDeclineBatch;

  /// The pixels one minute of the day takes. The stacked layout draws the
  /// day at [dayTimelinePhonePixelsPerMinute] and the two-pane layout at
  /// [dayTimelineWidePixelsPerMinute].
  final double pixelsPerMinute;

  @override
  ConsumerState<DayTimeline> createState() => _DayTimelineState();
}

/// Why suggested times moved, which chooses the notice's wording.
enum _MoveReason { calendar, carriedOn }

/// One suggested time that a re-flow moved, with where it was.
class _Move {
  const _Move(this.outcomeId, this.previousStart);
  final String outcomeId;
  final DateTime previousStart;
}

/// Where the columns of the day sit: the hour gutter at the left, the Sprint
/// lane at the right, and between them the events and the tiles.
class _Columns {
  const _Columns({
    required this.eventLeft,
    required this.eventWidth,
    required this.tileLeft,
    required this.tileWidth,
  });

  /// The left of the events' column.
  final double eventLeft;

  /// The width of the events' column.
  final double eventWidth;

  /// The left of the tiles' column.
  final double tileLeft;

  /// The width of the tiles' column.
  final double tileWidth;
}

class _DayTimelineState extends ConsumerState<DayTimeline>
    with WidgetsBindingObserver {
  static const _gutterWidth = 56.0;

  /// The lane at the tiles' right edge, where the Sprints done are drawn at
  /// their real times.
  static const _laneWidth = 14.0;

  /// The gap the design leaves between two tiles, so one tile's border does
  /// not touch the next one's.
  static const _tileGap = 2.0;

  /// The share of the area between the gutter and the lane that the events
  /// take when there are any; the tiles start after it.
  static const _eventColumnShare = 0.33;
  static const _tileColumnStart = 0.35;

  final _stackKey = GlobalKey();
  late DayLayout _layout;
  bool _layoutReady = false;
  List<BusyInterval> _previousEvents = const [];
  late String _inputsSignature;
  late String _sprintsSignature;
  late DateTime _windowStart;
  late DateTime _windowEnd;

  /// The events that block time and the day length actually used: the
  /// calendar's when one is connected, the typed minutes otherwise.
  List<BusyInterval> _events = const [];
  List<CalendarEvent> _calendarEvents = const [];
  int _availableMinutes = 0;
  bool _eventsChanged = false;
  bool _calendarWasReady = false;

  /// What the last re-flow did to suggested times, until the user answers.
  List<_Move> _moves = const [];
  _MoveReason _moveReason = _MoveReason.calendar;
  List<String> _conflictedPinnedIds = const [];
  Timer? _rereadTimer;

  /// The small-task suggestion for the current layout, worked out when the
  /// inputs change and not as time passes; null when there is none.
  BatchSuggestion? _batchSuggestion;

  static const _rereadInterval = Duration(minutes: 5);

  /// The pixels one minute of the day takes.
  double get _pixelsPerMinute => widget.pixelsPerMinute;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _applyCalendar(initial: true);
    _inputsSignature = _signatureOf();
    _sprintsSignature = _sprintsSignatureOf(widget);
    _recompute();
    _startCalendarReads();
  }

  /// Reads the calendar when the timeline opens and every five minutes while it
  /// is visible. A no-op while the switch is off.
  void _startCalendarReads() {
    final notifier = ref.read(calendarTimelineProvider.notifier);
    notifier.refresh();
    _rereadTimer = Timer.periodic(_rereadInterval, (_) {
      if (!mounted) return;
      if (ref.read(calendarTimelineProvider).isConnected) notifier.refresh();
    });
  }

  @override
  void dispose() {
    _rereadTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Time passing re-flows nothing; resuming moves the now line and re-reads
    // the calendar.
    if (state == AppLifecycleState.resumed && mounted) {
      ref.read(calendarTimelineProvider.notifier).refresh();
      setState(() {});
    }
  }

  /// Takes the calendar and the Evening Shutdown time into account, and
  /// re-flows when an input changed. Called from [build] after it has watched
  /// both providers, so a change in either arrives here.
  void _syncInputs() {
    _applyCalendar(initial: false);
    final signature = _signatureOf();
    if (signature != _inputsSignature) {
      _inputsSignature = signature;
      _recompute();
      return;
    }
    // The Sprints done are a record of the day, not a plan: a Sprint that
    // arrives late grows the window to hold it. The planned pieces stay where
    // they are — a record never re-flows a plan.
    final sprintsSignature = _sprintsSignatureOf(widget);
    if (sprintsSignature != _sprintsSignature) {
      _sprintsSignature = sprintsSignature;
      _computeWindow();
    }
  }

  void _applyCalendar({required bool initial}) {
    final calendar = ref.read(calendarTimelineProvider);
    // The Evening Shutdown time is read only once a calendar is connected, so a
    // screen with no calendar reads no extra setting.
    final dayEnd = calendar.status == CalendarTimelineStatus.ready
        ? calendarDayEnd(
            flowOrigin: widget.flowOrigin,
            shutdownTime: ref.read(shutdownSettingsProvider).shutdownTime)
        : null;
    final minutes = dayEnd != null
        ? dayEnd.difference(widget.flowOrigin).inMinutes
        : widget.availableMinutes;
    final windowEnd = widget.flowOrigin.add(Duration(minutes: minutes));
    final events = [
      ...widget.events,
      if (calendar.status == CalendarTimelineStatus.ready)
        ...busyIntervalsWithin(calendar.events, widget.flowOrigin, windowEnd),
    ];
    final eventsKey = _eventsKey(events);
    // The first read of the day is the calendar arriving, not the calendar
    // changing: only a change after that is announced.
    final isReady = calendar.status == CalendarTimelineStatus.ready;
    _eventsChanged =
        !initial && _calendarWasReady && eventsKey != _eventsKey(_events);
    _calendarWasReady = isReady;
    _events = events;
    _calendarEvents = calendar.status == CalendarTimelineStatus.ready
        ? timedEventsWithin(calendar.events, widget.flowOrigin, windowEnd)
        : const [];
    _availableMinutes = minutes;
  }

  static String _eventsKey(List<BusyInterval> events) => [
        for (final event in events)
          '${event.start.millisecondsSinceEpoch}-${event.end.millisecondsSinceEpoch}',
      ].join(',');

  String _signatureOf() => [
        widget.scope,
        widget.flowOrigin.millisecondsSinceEpoch,
        _availableMinutes,
        widget.chunkUnitMinutes,
        for (final entry in widget.entries) entry.layoutSignature,
        _eventsKey(_events),
        for (final sprint in widget.carriedOnSprints)
          '${sprint.outcomeId}@${sprint.carriedOnAt.millisecondsSinceEpoch}',
      ].join(';');

  void _recompute() {
    final previousStarts = {
      if (_layoutReady)
        for (final placement in _layout.entries)
          if (placement.pieces.isNotEmpty)
            placement.outcomeId: placement.pieces.first.start,
    };
    final previousConflicts = {
      if (_layoutReady)
        for (final placement in _layout.entries)
          for (final piece in placement.pieces)
            if (piece.isPinned && piece.overlapsEvent(_previousEvents))
              placement.outcomeId,
    };
    // The baseline for a carried-on Sprint is the shared last layout, not
    // [_layout]: the user may have carried on while this widget was not
    // mounted (in Focus Mode), and the change is still announced.
    final lastLayout = ref.read(dayTimelineLastLayoutProvider);
    final lastPieces = lastLayout.scope == widget.scope
        ? Map<String, List<PlacedPiece>>.of(lastLayout.pieces)
        : <String, List<PlacedPiece>>{};
    final lastStarts = {
      for (final entry in lastPieces.entries)
        if (entry.value.isNotEmpty) entry.key: entry.value.first.start,
    };
    final knownCarriedOnAts = {
      for (final pieces in lastPieces.values)
        for (final piece in pieces)
          if (piece.carriedOnAt != null) piece.carriedOnAt!,
    };
    _layout = flowDay(
      scope: widget.scope,
      last: lastLayout,
      now: ref.read(clockProvider)(),
      flowOrigin: widget.flowOrigin,
      availableMinutes: _availableMinutes,
      chunkUnitMinutes: widget.chunkUnitMinutes,
      entries: widget.entries,
      events: _events,
      carriedOn: widget.carriedOnSprints,
    );
    final newlyCarriedOnIds = {
      for (final placement in _layout.entries)
        for (final piece in placement.pieces)
          if (piece.carriedOnAt != null &&
              !knownCarriedOnAts.contains(piece.carriedOnAt))
            placement.outcomeId,
    };
    if (_eventsChanged && _layoutReady) {
      _moveReason = _MoveReason.calendar;
      _moves = [
        for (final placement in _layout.entries)
          if (placement.pieces.isNotEmpty &&
              previousStarts[placement.outcomeId] != null &&
              !placement.pieces.first.isPinned &&
              previousStarts[placement.outcomeId] !=
                  placement.pieces.first.start)
            _Move(placement.outcomeId, previousStarts[placement.outcomeId]!),
      ];
      _conflictedPinnedIds = [
        for (final placement in _layout.entries)
          for (final piece in placement.pieces)
            if (piece.isPinned &&
                piece.overlapsEvent(_events) &&
                !previousConflicts.contains(placement.outcomeId))
              placement.outcomeId,
      ];
    }
    // A carry-on in the same recompute wins the wording of the moved notice;
    // the calendar conflict detection above runs regardless.
    if (newlyCarriedOnIds.isNotEmpty) {
      _moveReason = _MoveReason.carriedOn;
      _moves = [
        for (final placement in _layout.entries)
          if (placement.pieces.isNotEmpty &&
              !newlyCarriedOnIds.contains(placement.outcomeId) &&
              lastStarts[placement.outcomeId] != null &&
              !placement.pieces.first.isPinned &&
              lastStarts[placement.outcomeId] != placement.pieces.first.start)
            _Move(placement.outcomeId, lastStarts[placement.outcomeId]!),
      ];
    }
    _batchSuggestion = _workOutBatchSuggestion();
    _layoutReady = true;
    _previousEvents = _events;
    _sprintsSignature = _sprintsSignatureOf(widget);
    _computeWindow();
  }

  BatchSuggestion? _workOutBatchSuggestion() {
    if (widget.onAcceptBatch == null) return null;
    final now = ref.read(clockProvider)();
    return nextBatchSuggestion(
      entries: widget.entries,
      layout: _layout,
      flowFrom: now.isAfter(widget.flowOrigin) ? now : widget.flowOrigin,
      dayEnd: widget.flowOrigin.add(Duration(minutes: _availableMinutes)),
    );
  }

  Future<void> _openBatchSheet() async {
    final suggestion = _batchSuggestion;
    if (suggestion == null) return;
    final addable = batchAddable(entries: widget.entries, suggestion: suggestion);
    final choice = await showBatchSuggestionSheet(
      context,
      suggestion: suggestion,
      titleFor: (id) => _entryFor(id).title,
      clock: _clock,
      addable: [
        for (final entry in addable)
          (
            outcomeId: entry.outcomeId,
            title: entry.title,
            minutes: entry.estimateMinutes,
          ),
      ],
    );
    if (choice == null) return;
    if (choice.isAccepted) {
      // Back to back from the gap's start, in Plan order, whoever was added or
      // removed.
      final chosen = [
        for (final entry in widget.entries)
          if (choice.memberIds.contains(entry.outcomeId)) entry,
      ];
      // The sheet was open for a while: the entries and the day may have
      // moved on, so check the answer against them as they stand now.
      if (!mounted) return;
      if (!_stillFits(suggestion.gapStart, chosen, suggestion.contextTagId)) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(
            content: Text('The day has changed, sir. Nothing was moved.')));
        return;
      }
      await widget.onAcceptBatch!(batchMemberStarts(suggestion.gapStart, chosen));
    } else {
      await widget.onDeclineBatch?.call(choice.memberIds);
    }
  }

  /// Whether [chosen], run back to back from [gapStart], are still all
  /// candidates and still land clear of every event and every other tile.
  bool _stillFits(
      DateTime gapStart, List<DayTimelineEntry> chosen, String contextTagId) {
    if (chosen.length < 2) return false;
    if (!chosen.every(
        (entry) => entry.contextTags.any((tag) => tag.id == contextTagId))) {
      return false;
    }
    if (!chosen.every((entry) => isBatchCandidate(entry))) return false;
    final end = gapStart.add(Duration(
        minutes: chosen.fold(0, (sum, entry) => sum + entry.estimateMinutes)));
    final chosenIds = {for (final entry in chosen) entry.outcomeId};
    bool overlaps(DateTime start, DateTime finish) =>
        start.isBefore(end) && finish.isAfter(gapStart);
    for (final event in _events) {
      if (overlaps(event.start, event.end)) return false;
    }
    // An entry left out of the batch that nobody has pinned is flexible: once
    // the chosen ones are pinned it re-flows out of the way, so it never blocks.
    final flexibleIds = {
      for (final entry in widget.entries)
        if (isBatchCandidate(entry)) entry.outcomeId,
    };
    for (final placement in _layout.entries) {
      if (chosenIds.contains(placement.outcomeId)) continue;
      if (flexibleIds.contains(placement.outcomeId)) continue;
      for (final piece in placement.pieces) {
        if (overlaps(piece.start, piece.end)) return false;
      }
    }
    return true;
  }

  /// The quiet outline of a suggestion in its gap, with the label that opens
  /// it. The outline ignores touches, so the tiles under it stay reachable.
  Widget _batchOutline(BatchSuggestion suggestion, _Columns columns) {
    final top =
        suggestion.gapStart.difference(_windowStart).inMinutes * _pixelsPerMinute;
    final height = (suggestion.totalMinutes * _pixelsPerMinute - _tileGap)
        .clamp(24.0, double.infinity)
        .toDouble();
    return Positioned(
      key: const Key('day_timeline_batch_suggestion'),
      top: top,
      left: columns.tileLeft,
      width: columns.tileWidth,
      height: height,
      child: Stack(
        children: [
          IgnorePointer(
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFFE6EFFA),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: const Color(0xFF2667B7)),
              ),
            ),
          ),
          Center(
            child: GestureDetector(
              key: const Key('day_timeline_batch_suggestion_open'),
              behavior: HitTestBehavior.opaque,
              onTap: _openBatchSheet,
              child: Text(
                'Suggested · ${suggestion.contextName}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF2667B7),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The stretch of the day the timeline draws.
  ///
  /// The planned pieces, the available time, and the Sprints done. A Sprint is
  /// a record of what happened, not a plan: one that ran past the planned
  /// window is drawn where it ran, so the window grows to hold it. The planned
  /// placements are not moved — the window only says how much of the day is
  /// drawn.
  ///
  /// [now] is the instant the window is drawn for; a Sprint still running
  /// reaches to it, so the window moves on as the Sprint goes on.
  void _computeWindow([DateTime? now]) {
    final dayEnd =
        widget.flowOrigin.add(Duration(minutes: _availableMinutes));
    var first = widget.flowOrigin;
    var last = dayEnd;
    for (final placement in _layout.entries) {
      for (final piece in placement.pieces) {
        if (piece.start.isBefore(first)) first = piece.start;
        if (piece.end.isAfter(last)) last = piece.end;
      }
    }
    final at = now ?? ref.read(clockProvider)();
    for (final mark in _marksInLane()) {
      if (mark.startedAt.isBefore(first)) first = mark.startedAt;
      // A running Sprint has no end yet: it reaches to now.
      final end = mark.endedAt ?? at;
      if (end.isAfter(last)) last = end;
    }
    // The hour lines are the phone's hours, whichever kind of DateTime the
    // window starts from: a UTC instant is read on the local clock, so the
    // lines sit on the hours the user sees.
    final localFirst = first.toLocal();
    final localLast = last.toLocal();
    _windowStart = DateTime(
        localFirst.year, localFirst.month, localFirst.day, localFirst.hour);
    final endsOnTheHour = localLast.minute == 0 && localLast.second == 0;
    _windowEnd = DateTime(
            localLast.year, localLast.month, localLast.day, localLast.hour)
        .add(Duration(hours: endsOnTheHour ? 0 : 1));
  }

  /// The Sprints the lane draws: the day's, on the Outcomes the day carries.
  ///
  /// A Sprint from another day is not part of this day's record, and a Sprint
  /// on an Outcome the day does not carry has no tile to belong to. The window
  /// holds exactly these, so a Sprint that is not drawn does not stretch it.
  List<TileSprintMark> _marksInLane() {
    final byOutcome = tileSprintMarksOfDay(
      widget.sprintMarks,
      widget.flowOrigin,
    );
    return [
      for (final entry in widget.entries)
        for (final mark
            in byOutcome[entry.outcomeId] ?? const <TileSprintMark>[])
          mark,
    ];
  }

  /// The Sprints the lane draws, by id and time: what the window must hold.
  static String _sprintsSignatureOf(DayTimeline widget) => [
        for (final mark in widget.sprintMarks)
          '${mark.id}-${mark.startedAt.millisecondsSinceEpoch}-'
              '${mark.endedAt?.millisecondsSinceEpoch ?? 0}',
      ].join(';');

  DayTimelineEntry _entryFor(String outcomeId) =>
      widget.entries.firstWhere((entry) => entry.outcomeId == outcomeId);

  /// The free stretches for [entry]: the day window minus the events and every
  /// other entry's tiles.
  List<BusyInterval> _gapsFor(DayTimelineEntry entry) {
    final busy = <BusyInterval>[
      ..._events,
      for (final placement in _layout.entries)
        if (placement.outcomeId != entry.outcomeId)
          for (final piece in placement.pieces)
            BusyInterval(start: piece.start, end: piece.end),
    ];
    return freeGaps(widget.flowOrigin,
        widget.flowOrigin.add(Duration(minutes: _availableMinutes)), busy);
  }

  Future<void> _openSheet(DayTimelineEntry entry, {DateTime? initialStart}) async {
    final placement = _layout.entryFor(entry.outcomeId);
    final gaps = _gapsFor(entry);
    final start = initialStart ??
        (placement.pieces.isNotEmpty
            ? placement.pieces.first.start
            : (gaps.isNotEmpty ? gaps.first.start : widget.flowOrigin));
    final choice = await showSetTimeSheet(
      context,
      title: entry.title,
      estimateMinutes: entry.estimateMinutes,
      initialStart: start,
      freeGaps: gaps,
      events: _events,
      isPinned: entry.pinnedStartAt != null,
    );
    if (choice == null) return;
    await widget.onSetPinnedStart(entry.outcomeId, choice.startAt);
  }

  void _onDrop(DragTargetDetails<String> details) {
    final box = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final entry = _entryFor(details.data);
    final local = box.globalToLocal(details.offset);
    final droppedMinutes = (local.dy / _pixelsPerMinute).round();
    var dropped = _windowStart.add(Duration(minutes: droppedMinutes));
    dropped = DateTime(dropped.year, dropped.month, dropped.day, dropped.hour,
        (dropped.minute ~/ 5) * 5);
    for (final gap in _gapsFor(entry)) {
      final roomy =
          gap.end.difference(gap.start).inMinutes >= entry.estimateMinutes;
      if (roomy && !dropped.isBefore(gap.start) && dropped.isBefore(gap.end)) {
        dropped = gap.start;
        break;
      }
    }
    _openSheet(entry, initialStart: dropped);
  }

  String _clock(DateTime time) => MaterialLocalizations.of(context)
      .formatTimeOfDay(TimeOfDay.fromDateTime(time));

  static String _duration(int minutes) {
    if (minutes < 60) return '${minutes}m';
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    return rest == 0 ? '${hours}h' : '${hours}h ${rest}m';
  }

  /// The words a tile kept whole at the start of its window carries, so the
  /// user can read why it sits there.
  ///
  /// An Outcome whose place's hours govern never had a window set on it, so
  /// the words name the place's hours instead.
  static String _windowShortfallLabel(
          DayTimelineEntry entry, WindowShortfall shortfall) =>
      switch (shortfall) {
        WindowShortfall.windowTooShort =>
          entry.placeHours != null ? 'Hours too short' : 'Window too short',
        WindowShortfall.windowFull =>
          entry.placeHours != null ? 'Hours full' : 'Window full',
      };

  @override
  Widget build(BuildContext context) {
    final calendar = ref.watch(calendarTimelineProvider);
    if (calendar.status == CalendarTimelineStatus.ready) {
      ref.watch(shutdownSettingsProvider.select((s) => s.shutdownTime));
    }
    _syncInputs();
    final now = ref.read(clockProvider)();
    // The window is drawn for the instant it is drawn at: a Sprint still
    // running grows the window as it goes on, the way the now line moves.
    _computeWindow(now);
    final metrics = TimelineTileMetrics.of(context);
    final dayEnd =
        widget.flowOrigin.add(Duration(minutes: _availableMinutes));
    final freeMinutes = freeGaps(widget.flowOrigin, dayEnd, _events)
        .fold<int>(0, (sum, gap) => sum + gap.end.difference(gap.start).inMinutes);
    final capacity = _layout.capacity;
    final totalMinutes = _windowEnd.difference(_windowStart).inMinutes;
    final notWhollyPlaced = [
      for (final placement in _layout.entries)
        if (placement.unplacedMinutes > 0) placement,
    ];
    // The Sprints done, grouped by the Outcome they ran on. A Sprint from
    // another day is not part of this day's record.
    final sprintsByOutcome = tileSprintMarksOfDay(
      widget.sprintMarks,
      widget.flowOrigin,
    );
    final tileLanes = _tileLanes(metrics, now);
    final eventLanes = _eventLanes(metrics);

    return Column(
      key: const Key('day_timeline'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CapacityBar(
          realMinutes: capacity.realMinutes,
          defaultMinutes: capacity.defaultCountedMinutes,
          availableMinutes: freeMinutes,
        ),
        const SizedBox(height: 6),
        Text(
          capacity.plannedMinutes > freeMinutes
              ? '${_duration(capacity.plannedMinutes)} planned of '
                  '${_duration(freeMinutes)} free · Over by '
                  '${_duration(capacity.plannedMinutes - freeMinutes)}'
              : '${_duration(capacity.plannedMinutes)} planned of '
                  '${_duration(freeMinutes)} free',
          key: const Key('day_timeline_capacity_label'),
          style: TextStyle(fontSize: 13, color: Colors.grey[600]),
        ),
        if (capacity.plannedMinutes > freeMinutes)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              "You have planned more than the time you have today. "
              "Everything stays in your Plan; consider moving something out.",
              key: const Key('day_timeline_overbooked_notice'),
              style: const TextStyle(fontSize: 13, color: Color(0xFFB45309)),
            ),
          ),
        for (final nudge in _windowNudges())
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              nudge.text,
              key: Key('day_timeline_window_nudge_${nudge.outcomeId}'),
              style: const TextStyle(fontSize: 13, color: Color(0xFFB45309)),
            ),
          ),
        _calendarStatus(calendar),
        _moveNotice(),
        _conflictNotice(),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns =
                _columns(constraints.maxWidth, _calendarEvents.isNotEmpty);
            return SizedBox(
              key: const Key('day_timeline_canvas'),
              width: constraints.maxWidth,
              height: _contentHeight(totalMinutes, metrics, now),
              child: DragTarget<String>(
                onAcceptWithDetails: _onDrop,
                builder: (context, _, _) => Stack(
                  key: _stackKey,
                  clipBehavior: Clip.none,
                  children: [
                    for (var at = _windowStart;
                        at.isBefore(_windowEnd);
                        at = at.add(const Duration(hours: 1)))
                      Positioned(
                        top: at.difference(_windowStart).inMinutes *
                            _pixelsPerMinute,
                        left: 0,
                        right: _laneWidth,
                        child: Row(
                          children: [
                            SizedBox(
                              width: _gutterWidth,
                              child: Text(
                                _clock(at),
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF667085),
                                ),
                              ),
                            ),
                            Expanded(
                                child: Divider(
                                    height: 1, color: const Color(0xFFDCE2EB))),
                          ],
                        ),
                      ),
                    for (final event in _calendarEvents)
                      _eventBlock(event, columns, eventLanes, metrics),
                    for (final placement in _layout.entries)
                      for (final piece in placement.pieces)
                        _tile(
                          placement,
                          piece,
                          now,
                          sprintsByOutcome,
                          columns,
                          tileLanes[(piece.outcomeId, piece.part)] ??
                              const LaneSlot(lane: 0, laneCount: 1),
                          metrics,
                        ),
                    _lane(now),
                    if (_batchSuggestion != null)
                      _batchOutline(_batchSuggestion!, columns),
                    if (!now.isBefore(_windowStart) && now.isBefore(_windowEnd))
                      _nowLine(now),
                    if (!now.isBefore(_windowStart) && now.isBefore(_windowEnd))
                      _nowLabel(now),
                  ],
                ),
              ),
            );
          },
        ),
        if (notWhollyPlaced.isNotEmpty) ...[
          const SizedBox(height: 16),
          _tray(notWhollyPlaced),
        ],
      ],
    );
  }

  /// Where the events and the tiles sit between the hour gutter and the
  /// Sprint lane.
  ///
  /// The events take the left third of the area when there are any, and the
  /// tiles start after them; with no event the tiles take the whole area.
  _Columns _columns(double width, bool hasEvents) {
    final content = (width - _gutterWidth - _laneWidth).clamp(0.0, double.infinity);
    if (!hasEvents || content <= 0) {
      return _Columns(
        eventLeft: _gutterWidth,
        eventWidth: 0,
        tileLeft: _gutterWidth,
        tileWidth: content,
      );
    }
    return _Columns(
      eventLeft: _gutterWidth,
      eventWidth: content * _eventColumnShare,
      tileLeft: _gutterWidth + content * _tileColumnStart,
      tileWidth: content * (1 - _tileColumnStart),
    );
  }

  /// The line under the capacity label that says what the calendar is doing.
  Widget _calendarStatus(CalendarTimelineState calendar) {
    final (text, retry) = switch (calendar.status) {
      CalendarTimelineStatus.notConnected => (
          ref.watch(calendarAvailableProvider).asData?.value == true
              ? 'No calendar connected. You can show it in Settings.'
              : 'No calendar connected.',
          false
        ),
      CalendarTimelineStatus.loading => ('Reading your calendar…', false),
      CalendarTimelineStatus.permissionRefused => (
          'Jeeves was not allowed to read your calendar. You can allow it in '
              'your phone\'s settings.',
          true
        ),
      CalendarTimelineStatus.unavailable => (
          'Your calendar could not be read just now.',
          true
        ),
      CalendarTimelineStatus.ready => ('', false),
    };
    if (text.isEmpty) return const SizedBox.shrink();
    return Padding(
      key: const Key('day_timeline_calendar_status'),
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(text,
                style: TextStyle(fontSize: 13, color: Colors.grey[600])),
          ),
          if (retry)
            TextButton(
              key: const Key('day_timeline_calendar_try_again'),
              onPressed: () =>
                  ref.read(calendarTimelineProvider.notifier).refresh(),
              child: const Text('Try again'),
            ),
        ],
      ),
    );
  }

  Widget _banner(Key key, String text, List<Widget> actions) => Container(
        key: key,
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 4),
        decoration: BoxDecoration(
          color: const Color(0xFFEFF6FF),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: const Color(0xFFBFDBFE)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(text, style: const TextStyle(fontSize: 13)),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: actions),
          ],
        ),
      );

  /// "I have moved two suggested times", with "Very good" and "Undo".
  Widget _moveNotice() {
    if (_moves.isEmpty) return const SizedBox.shrink();
    final count = _moves.length;
    final cause = _moveReason == _MoveReason.carriedOn
        ? 'You carried on, sir'
        : 'Your calendar changed';
    final buttonStyle = TextButton.styleFrom(minimumSize: const Size(48, 48));
    return Semantics(
      container: true,
      liveRegion: true,
      child: _banner(
        const Key('day_timeline_moved_notice'),
        count == 1
            ? '$cause, so I have moved one suggested time.'
            : '$cause, so I have moved $count suggested times.',
        [
          TextButton(
            style: buttonStyle,
            key: const Key('day_timeline_moved_ok'),
            onPressed: () => setState(() => _moves = const []),
            child: const Text('Very good'),
          ),
          TextButton(
            style: buttonStyle,
            key: const Key('day_timeline_moved_undo'),
            onPressed: _undoMoves,
            child: const Text('Undo'),
          ),
        ],
      ),
    );
  }

  /// Undo pins every moved entry at the start it had before: the one thing that
  /// can be stored, and the only meaning Undo can have.
  Future<void> _undoMoves() async {
    final moves = _moves;
    setState(() => _moves = const []);
    for (final move in moves) {
      await widget.onSetPinnedStart(move.outcomeId, move.previousStart);
    }
  }

  /// A time the user set now overlaps an event.
  Widget _conflictNotice() {
    if (_conflictedPinnedIds.isEmpty) return const SizedBox.shrink();
    final titles = [
      for (final id in _conflictedPinnedIds) _entryFor(id).title,
    ].join(', ');
    return _banner(
      const Key('day_timeline_conflict_notice'),
      'A time you set now overlaps an event in your calendar: $titles.',
      [
        TextButton(
          key: const Key('day_timeline_conflict_leave'),
          onPressed: () => setState(() => _conflictedPinnedIds = const []),
          child: const Text('Leave it'),
        ),
        TextButton(
          key: const Key('day_timeline_conflict_release'),
          onPressed: _releaseConflicted,
          child: const Text('Let Jeeves move it'),
        ),
      ],
    );
  }

  Future<void> _releaseConflicted() async {
    final ids = _conflictedPinnedIds;
    setState(() => _conflictedPinnedIds = const []);
    for (final id in ids) {
      await widget.onSetPinnedStart(id, null);
    }
  }

  /// The now line: where the day is at this instant, and the time on it.
  Widget _nowLine(DateTime now) {
    return Positioned(
      key: const Key('day_timeline_now_line'),
      top: now.difference(_windowStart).inMinutes * _pixelsPerMinute,
      left: 0,
      right: _laneWidth,
      child: const IgnorePointer(
        child: Divider(
          height: 2,
          thickness: 2,
          color: Color(0xFF2667B7),
        ),
      ),
    );
  }

  /// The time on the now line, in a pill of its own.
  Widget _nowLabel(DateTime now) {
    final top = now.difference(_windowStart).inMinutes * _pixelsPerMinute;
    // The pill is as tall as the words in it at the text size in force, so it
    // is measured rather than guessed: a large text size makes it taller, and
    // it must not cover the line.
    final labelHeight = timelineLineHeight(
      context,
      const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
      MediaQuery.textScalerOf(context),
    );
    // The pill sits above the line, unless the line is at the very top of the
    // day and there is no room above it.
    final above = top >= labelHeight;
    return Positioned(
      key: const Key('day_timeline_now_label'),
      top: above ? top - labelHeight : top + 3,
      left: 0,
      child: IgnorePointer(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            color: const Color(0xFF2667B7),
            borderRadius: BorderRadius.circular(2),
          ),
          child: Text(
            'Now ${_clock(now)}',
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }

  /// A calendar event: hatched, in its own column, and not interactive.
  Widget _eventBlock(
    CalendarEvent event,
    _Columns columns,
    Map<String, LaneSlot> lanes,
    TimelineTileMetrics metrics,
  ) {
    final bounds = _eventBounds(event, metrics);
    final slot = lanes[event.id] ?? const LaneSlot(lane: 0, laneCount: 1);
    final left = columns.eventLeft +
        slot.lane * columns.eventWidth / slot.laneCount;
    final width = columns.eventWidth / slot.laneCount;
    return Positioned(
      key: Key('day_timeline_event_${event.id}'),
      top: bounds.top,
      left: left,
      width: width,
      height: bounds.bottom - bounds.top,
      child: IgnorePointer(
        child: _EventBlock(
          title: event.title.isEmpty ? 'Busy' : event.title,
          timeText:
              '${_clock(event.start)} – ${_clock(event.end)} · Event',
          height: bounds.bottom - bounds.top,
        ),
      ),
    );
  }

  /// The vertical span an event is drawn in, in pixels from the top of the
  /// day.
  ({double top, double bottom}) _eventBounds(
      CalendarEvent event, TimelineTileMetrics metrics) {
    final start = event.start.isBefore(_windowStart) ? _windowStart : event.start;
    final end = event.end.isAfter(_windowEnd) ? _windowEnd : event.end;
    final top = start.difference(_windowStart).inMinutes * _pixelsPerMinute;
    final natural = end.difference(start).inMinutes * _pixelsPerMinute - _tileGap;
    final minimum = metrics.titleHeight + 4;
    final height = natural < minimum ? minimum : natural;
    return (top: top, bottom: top + height);
  }

  /// Where each tile is drawn: the lane it shares with the tiles it overlaps.
  ///
  /// A tile kept whole at the start of its window may overlap another entry's
  /// tile. The two are drawn side by side, so neither hides the other: the
  /// kept tile takes the lane on the right, the tile it overlaps the lane on
  /// the left. Any number of tiles may overlap; each takes a lane of its own.
  ///
  /// The overlap is the one the user sees, so it is measured on the tiles as
  /// they are drawn, not on their times. A tile can be drawn taller than its
  /// time: a kept tile has a line of its own to say why, and any tile has
  /// room for its lines.
  Map<(String, int), LaneSlot> _tileLanes(
      TimelineTileMetrics metrics, DateTime now) {
    return layOutLanes([
      for (final placement in _layout.entries)
        for (final piece in placement.pieces)
          () {
            final bounds = _drawnBounds(placement, piece, metrics, now);
            return LaneItem(
              key: (piece.outcomeId, piece.part),
              top: bounds.top,
              bottom: bounds.bottom,
              goesRight: piece.windowShortfall != null,
            );
          }(),
    ]);
  }

  /// Where each calendar event is drawn: the lane it shares with the events
  /// it overlaps.
  Map<String, LaneSlot> _eventLanes(TimelineTileMetrics metrics) {
    return layOutLanes([
      for (final event in _calendarEvents)
        () {
          final bounds = _eventBounds(event, metrics);
          return LaneItem(key: event.id, top: bounds.top, bottom: bounds.bottom);
        }(),
    ]);
  }

  /// The state a piece of an Outcome is drawn in.
  ///
  /// A piece that ended before now and was never engaged was not started; one
  /// that is done or running says so, and the rest is still to come.
  TimelineTileState _stateOf(
      EntryPlacement placement, PlacedPiece piece, DateTime now) {
    final entry = _entryFor(placement.outcomeId);
    if (entry.isDone) return TimelineTileState.done;
    if (entry.isRunning) return TimelineTileState.running;
    if (piece.end.isBefore(now) && !entry.isEngaged) {
      return TimelineTileState.notStarted;
    }
    return TimelineTileState.upcoming;
  }

  /// The width of the border a tile in [state] is drawn with, in pixels.
  ///
  /// A tile that was not started has a dashed border, which is drawn over the
  /// tile's own padding and so takes no room from its lines. Every other
  /// tile's border is drawn inside the tile and takes a pixel on each side.
  static double _borderWidthOf(TimelineTileState state) =>
      state == TimelineTileState.notStarted ? 0 : 1;

  /// The height a tile is drawn at, in pixels.
  ///
  /// A tile is as tall as its time, less the gap the design leaves between
  /// two tiles, but never shorter than the lines it has to show: a tile kept
  /// at its window's start needs a line of its own to say why, and every tile
  /// needs room for its title. The lines are measured at the text size in
  /// force, so a large text size makes the tile taller rather than
  /// overflowing it. The tile's own border takes room from its lines, so it
  /// is counted too.
  double _drawnHeight(EntryPlacement placement, PlacedPiece piece,
      TimelineTileMetrics metrics, DateTime now) {
    final naturalHeight = piece.minutes * _pixelsPerMinute - _tileGap;
    final border = _borderWidthOf(_stateOf(placement, piece, now));
    final minimum = piece.windowShortfall == null
        ? metrics.titleHeight + 2 * timelineTileVerticalPadding + 2 * border
        : metrics.titleHeight +
            metrics.metaHeight +
            2 * timelineTileVerticalPadding +
            2 * border +
            2;
    return naturalHeight < minimum ? minimum : naturalHeight;
  }

  /// The vertical span a tile is drawn in, in pixels from the top of the day.
  ({double top, double bottom}) _drawnBounds(EntryPlacement placement,
      PlacedPiece piece, TimelineTileMetrics metrics, DateTime now) {
    final top =
        piece.start.difference(_windowStart).inMinutes * _pixelsPerMinute;
    return (
      top: top,
      bottom: top + _drawnHeight(placement, piece, metrics, now)
    );
  }

  /// The height the day's canvas needs, in pixels.
  ///
  /// The window says how much of the day is drawn, but a tile can be drawn
  /// taller than its time: a tile kept at its window's start needs a line of
  /// its own to say why. The canvas is tall enough for the tallest tile as
  /// it is drawn, so a tile near the end of the day is not cut off, and the
  /// line that says why can be scrolled to.
  double _contentHeight(
      int windowMinutes, TimelineTileMetrics metrics, DateTime now) {
    final windowHeight = windowMinutes * _pixelsPerMinute;
    var height = windowHeight;
    for (final placement in _layout.entries) {
      for (final piece in placement.pieces) {
        final bottom = _drawnBounds(placement, piece, metrics, now).bottom;
        if (bottom > height) height = bottom;
      }
    }
    for (final event in _calendarEvents) {
      final bottom = _eventBounds(event, metrics).bottom;
      if (bottom > height) height = bottom;
    }
    return height;
  }

  /// The piece kept whole at the start of its window, when the placement has
  /// one.
  static PlacedPiece? _keptPiece(EntryPlacement placement) {
    for (final piece in placement.pieces) {
      if (piece.windowShortfall != null) return piece;
    }
    return null;
  }

  /// The lines that say why an Outcome sits at the start of its window.
  List<({String outcomeId, String text})> _windowNudges() {
    final nudges = <({String outcomeId, String text})>[];
    for (final placement in _layout.entries) {
      final kept = _keptPiece(placement);
      if (kept == null) continue;
      nudges.add((
        outcomeId: placement.outcomeId,
        text: _windowNudgeText(placement, kept),
      ));
    }
    return nudges;
  }

  String _windowNudgeText(EntryPlacement placement, PlacedPiece piece) {
    final entry = _entryFor(placement.outcomeId);
    final at = _clock(piece.start);
    final isPlaceHours = entry.placeHours != null;
    final tooShortWords = isPlaceHours
        ? 'more than its place\'s hours give'
        : 'more than its window gives';
    final fullWords =
        isPlaceHours ? 'place hours are' : 'window is';
    switch (piece.windowShortfall!) {
      case WindowShortfall.windowTooShort:
        return '"${entry.title}" needs ${_duration(entry.estimateMinutes)}, '
            '$tooShortWords. It stays in your Plan, at $at.';
      case WindowShortfall.windowFull:
        return '"${entry.title}"\'s $fullWords already full. It stays in your '
            'Plan, at $at, over what is there.';
    }
  }

  Widget _tile(
    EntryPlacement placement,
    PlacedPiece piece,
    DateTime now,
    Map<String, List<TileSprintMark>> sprintsByOutcome,
    _Columns columns,
    LaneSlot slot,
    TimelineTileMetrics metrics,
  ) {
    final entry = _entryFor(placement.outcomeId);
    final state = _stateOf(placement, piece, now);
    final colors = TimelineTileColors.forState(state);
    final height = _drawnHeight(placement, piece, metrics, now);
    final title = placement.pieces.length > 1
        ? '${entry.title} · part ${piece.part}'
        : entry.title;
    final marks = sprintsByOutcome[placement.outcomeId] ?? const <TileSprintMark>[];
    // The count is the Outcome's, not the piece's: it is shown once, on the
    // piece that opens the Outcome's tiles.
    final countMarks = piece.part == placement.pieces.first.part
        ? marks
        : const <TileSprintMark>[];
    final sprintCount = _sprintCount(countMarks, now);
    final timeText = '${_clock(piece.start)} – ${_clock(piece.end)}';
    final metaText = [
      timeText,
      _duration(piece.minutes),
      ?sprintCount,
      if (state == TimelineTileState.notStarted) 'Not started',
    ].join(' · ');
    // The Sprints done on this piece, in the order they ran.
    final onPiece = [
      for (final mark in marks)
        if (!mark.startedAt.isBefore(piece.start) && mark.startedAt.isBefore(piece.end))
          mark,
    ];
    final sprintLines = [
      for (var i = 0; i < onPiece.length; i++)
        '${i + 1}: ${_clock(onPiece[i].startedAt)} · '
            '${_duration(onPiece[i].durationMinutesAt(now))}',
    ];
    // The words a tile kept whole at its window's start carries, so the
    // user can read why it sits there. It has a line of its own.
    final reasonText = piece.windowShortfall == null
        ? null
        : _windowShortfallLabel(entry, piece.windowShortfall!);
    // The facts the tile carries as chips. Moving the events out from under
    // the tiles hides the overlap, so a tile that covers an event says so —
    // in a chip when it has room for one, and in a mark by its title when it
    // does not. The tile body draws that chip: it is the one that knows
    // whether the chip has room on the tile.
    final overlapping = _overlappingEvent(piece);
    final clashTitle = overlapping == null
        ? null
        : (overlapping.title.isEmpty ? 'Busy' : overlapping.title);
    final tags = <String>[
      if (entry.isTimeboxed) 'Timeboxed',
      if (piece.isPinned) 'Set by you',
    ];
    final left =
        columns.tileLeft + slot.lane * columns.tileWidth / slot.laneCount;
    final width = columns.tileWidth / slot.laneCount;

    final body = Container(
      key: Key('day_timeline_tile_${piece.outcomeId}_${piece.part}'),
      padding: const EdgeInsets.symmetric(
        horizontal: timelineTileHorizontalPadding,
        vertical: timelineTileVerticalPadding,
      ),
      decoration: BoxDecoration(
        color: colors.background,
        borderRadius: BorderRadius.circular(6),
        // A tile that was not started has a dashed border, and a dashed
        // border is drawn rather than filled in.
        border: state == TimelineTileState.notStarted
            ? null
            : Border.all(color: colors.border),
      ),
      child: ClipRect(
        child: TimelineTileBody(
          title: title,
          state: state,
          height: height,
          borderWidth: _borderWidthOf(state),
          metaText: metaText,
          sprintCount: sprintCount,
          minutes: piece.minutes,
          sprintLines: sprintLines,
          note: reasonText,
          tags: tags,
          clash: clashTitle,
        ),
      ),
    );

    final tile = state == TimelineTileState.notStarted
        ? CustomPaint(
            painter: DashedBorderPainter(
              color: colors.border,
              radius: 6,
            ),
            child: body,
          )
        : body;

    // The limit edge of a Timeboxed Action: a heavier bottom edge on its tile
    // (issue #923). It is drawn over the tile, not as part of the tile's own
    // border, because a rounded box border paints only when all four sides
    // are the same colour.
    final withLimitEdge = entry.isTimeboxed
        ? Stack(
            fit: StackFit.expand,
            children: [
              tile,
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: _limitEdge(piece),
              ),
            ],
          )
        : tile;

    final draggable = LongPressDraggable<String>(
      data: entry.outcomeId,
      feedback: Material(
        elevation: 4,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          width: 200,
          padding: const EdgeInsets.all(8),
          child: Text(entry.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.3, child: withLimitEdge),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _openSheet(entry),
        child: withLimitEdge,
      ),
    );

    return Positioned(
      top:
          piece.start.difference(_windowStart).inMinutes * _pixelsPerMinute,
      left: left,
      width: width,
      height: height,
      child: draggable,
    );
  }

  /// The calendar event a tile covers, when the user set the tile's time
  /// themselves. A tile Jeeves placed never covers an event.
  CalendarEvent? _overlappingEvent(PlacedPiece piece) {
    if (!piece.isPinned) return null;
    for (final event in _calendarEvents) {
      if (piece.start.isBefore(event.end) && event.start.isBefore(piece.end)) {
        return event;
      }
    }
    return null;
  }

  /// The limit edge of a Timeboxed Action's tile: a heavier bottom edge
  /// (issue #923, docs/DESIGN.md § Timeline tile).
  ///
  /// The tile's own border stays one colour all round — a rounded box border
  /// paints only when every side matches — so the edge is drawn over the
  /// tile's bottom.
  Widget _limitEdge(PlacedPiece piece) {
    return Container(
      key: Key('day_timeline_limit_edge_${piece.outcomeId}_${piece.part}'),
      height: 4,
      decoration: BoxDecoration(
        color: const Color(0xFF1E4F8F),
        borderRadius: const BorderRadius.only(
          bottomLeft: Radius.circular(6),
          bottomRight: Radius.circular(6),
        ),
      ),
    );
  }

  /// The lane at the tiles' right edge: every Sprint done, drawn at its real
  /// time.
  ///
  /// A Sprint is drawn where it happened, so one that ran past its tile or
  /// fell short of it is not "corrected" to fit: the lane and the tile are
  /// two records of the same day, never reconciled.
  Widget _lane(DateTime now) {
    // Only the Sprints of the day's Plan entries: a Sprint on an Outcome the
    // day does not carry has no tile to belong to.
    final marks = _marksInLane();
    return Positioned(
      key: const Key('day_timeline_sprint_lane'),
      right: 0,
      top: 0,
      bottom: 0,
      width: _laneWidth,
      child: ClipRect(
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            const Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 1,
              child: ColoredBox(color: Color(0xFFDCE2EB)),
            ),
            for (final mark in marks)
              Positioned(
                key: Key('day_timeline_sprint_${mark.id}'),
                top: mark.startedAt.difference(_windowStart).inMinutes *
                    _pixelsPerMinute,
                height: (mark.durationMinutesAt(now) * _pixelsPerMinute)
                    .clamp(3.0, double.infinity)
                    .toDouble(),
                left: 3,
                width: 7,
                // A Sprint that is still running is striped, so it reads as
                // live; one that is done is a plain bar.
                child: mark.endedAt == null
                    ? StripedSprintBar(color: const Color(0xFF1E4F8F))
                    : const ColoredBox(color: Color(0xFF1E4F8F)),
              ),
          ],
        ),
      ),
    );
  }

  /// "2 sprints · 54m": how many Sprints the Outcome ran and how long they
  /// took. Null when it ran none.
  static String? _sprintCount(List<TileSprintMark> marks, DateTime now) {
    if (marks.isEmpty) return null;
    final minutes = marks.fold<int>(
        0, (sum, mark) => sum + mark.durationMinutesAt(now));
    return '${marks.length} sprint${marks.length == 1 ? '' : 's'} · '
        '${_duration(minutes)}';
  }

  /// Why an Outcome's time allows nothing today, in the words of the time
  /// that governs it: its own named window, the hours of the place it is at,
  /// or its one-time Time context.
  static String _trayClosedWords(DayTimelineEntry entry) {
    if (entry.timeWindowHours != null) {
      return 'Its time window does not open today.';
    }
    if (entry.placeHours != null) {
      return 'Its place does not open today.';
    }
    return 'Its time context allows no time today.';
  }

  Widget _tray(List<EntryPlacement> placements) {
    return Container(
      key: const Key('day_timeline_tray'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: const Color(0xFFFDE68A)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Not wholly placed',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          for (final placement in placements)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_entryFor(placement.outcomeId).title,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        Text(
                          placement.reason == UnplacedReason.outsideTimeContext
                              ? (_trayClosedWords(
                                  _entryFor(placement.outcomeId)))
                              : '${_duration(placement.unplacedMinutes)} has '
                                  'no free time today.',
                          style: TextStyle(
                              fontSize: 12, color: Colors.grey[700]),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    key: Key('day_timeline_tray_set_time_${placement.outcomeId}'),
                    onPressed: () => _openSheet(_entryFor(placement.outcomeId)),
                    child: const Text('Set the time'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// The bar of a Sprint that is still running: striped, so it reads as live.
class StripedSprintBar extends StatelessWidget {
  const StripedSprintBar({super.key, required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(painter: _StripedSprintBarPainter(color));
  }
}

class _StripedSprintBarPainter extends CustomPainter {
  const _StripedSprintBarPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (var top = 0.0; top < size.height; top += 5) {
      canvas.drawRect(Rect.fromLTWH(0, top, size.width, 3), paint);
    }
  }

  @override
  bool shouldRepaint(_StripedSprintBarPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// A tile that was not started: a dashed border, drawn rather than filled in.
class DashedBorderPainter extends CustomPainter {
  const DashedBorderPainter({required this.color, this.radius = 6, this.dash = 4, this.gap = 3});

  final Color color;
  final double radius;
  final double dash;
  final double gap;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final rect = RRect.fromRectAndRadius(
        (Offset.zero & size).deflate(0.5), Radius.circular(radius));
    final path = Path()..addRRect(rect);
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final next = (distance + dash).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance = next + gap;
      }
    }
  }

  @override
  bool shouldRepaint(DashedBorderPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.radius != radius;
}

/// A calendar event: hatched, with its title on a chip.
class _EventBlock extends StatelessWidget {
  const _EventBlock({
    required this.title,
    required this.timeText,
    required this.height,
  });

  final String title;
  final String timeText;
  final double height;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final titleStyle = const TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w700,
      color: Color(0xFF18202E),
    );
    final timeStyle = const TextStyle(fontSize: 11, color: Color(0xFF4A5568));
    final titleHeight = timelineLineHeight(context, titleStyle, scaler);
    final timeHeight = timelineLineHeight(context, timeStyle, scaler);
    // The time under the title only when the event is tall enough for it.
    final showsTime = height > 34 && height >= titleHeight + timeHeight + 4;
    return CustomPaint(
      painter: const _HatchPainter(),
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned(
              left: 0,
              top: 0,
              right: 0,
              child: Container(
                color: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: titleStyle,
                ),
              ),
            ),
            if (showsTime)
              Positioned(
                left: 0,
                top: titleHeight + 1,
                right: 0,
                child: Container(
                  color: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: Text(
                    timeText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: timeStyle,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Diagonal hatching for calendar events, with the design's border.
class _HatchPainter extends CustomPainter {
  const _HatchPainter();

  /// The colour of the hatching and of the border around the event.
  static const Color _hatch = Color(0xFFC9D1DE);

  @override
  void paint(Canvas canvas, Size size) {
    final rrect =
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(4));
    canvas.save();
    canvas.clipRRect(rrect);
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final line = Paint()
      ..color = _hatch
      ..strokeWidth = 1;
    for (var x = -size.height; x < size.width; x += 6) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), line);
    }
    canvas.restore();
    // The border of the event, drawn over the hatching.
    canvas.drawRRect(
      rrect.deflate(0.5),
      Paint()
        ..color = _hatch
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_HatchPainter oldDelegate) => false;
}
