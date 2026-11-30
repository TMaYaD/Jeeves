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
/// ([calendarTimelineProvider]), draws them, lays the Plan out around them, and
/// ends the day at the Evening Shutdown time instead of using the typed minutes.
/// The events live in memory only; see that provider.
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

  @override
  ConsumerState<DayTimeline> createState() => _DayTimelineState();
}

enum _TileState { upcoming, running, done, notStarted }

/// Which column of the lane a tile is drawn in: the whole lane, or the half
/// beside the tile it overlaps.
enum _TileColumn { full, right, left }

/// The words a tile kept whole at the start of its window carries, so the
/// user can read why it sits there.
String _windowShortfallLabel(WindowShortfall shortfall) =>
    switch (shortfall) {
      WindowShortfall.windowTooShort => 'Window too short',
      WindowShortfall.windowFull => 'Window full',
    };

/// Why suggested times moved, which chooses the notice's wording.
enum _MoveReason { calendar, carriedOn }

/// One suggested time that a re-flow moved, with where it was.
class _Move {
  const _Move(this.outcomeId, this.previousStart);
  final String outcomeId;
  final DateTime previousStart;
}

class _DayTimelineState extends ConsumerState<DayTimeline>
    with WidgetsBindingObserver {
  static const _pixelsPerMinute = 1.0;
  static const _gutterWidth = 56.0;
  static const _minTileHeight = 24.0;

  /// The height a tile's title line takes, and the height of a line under
  /// it, as the font draws them.
  static const _titleLineHeight = 19.0;
  static const _lineHeight = 16.0;

  /// The tile's padding above and below its lines.
  static const _tilePadding = 4.0;

  /// The slack a tile gives its lines, so a font that draws them taller does
  /// not overflow the tile.
  static const _lineSlack = 2.0;

  /// The height a tile kept at its window's start needs for its title and
  /// the line that says why, and for the detail line as well.
  static const _keptTileHeight =
      _tilePadding + _titleLineHeight + _lineHeight + _lineSlack;
  static const _keptTileHeightWithDetail = _keptTileHeight + _lineHeight;

  /// The width the title keeps of a tile's one line, so the metadata beside
  /// it cannot push the title out of the row.
  static const _minTitleWidth = 56.0;

  /// The lane at the tiles' right edge, where the Sprints done are drawn at
  /// their real times.
  static const _laneWidth = 14.0;

  /// The timeline scrolls inside this height, so a long day does not push the
  /// Plan's own rows far down the page.
  static const _viewportHeight = 320.0;

  final _stackKey = GlobalKey();
  late DayLayout _layout;
  bool _layoutReady = false;
  List<BusyInterval> _previousEvents = const [];
  late String _inputsSignature;
  late String _sprintsSignature;
  late DateTime _windowStart;
  late DateTime _windowEnd;
  late final ScrollController _scrollController;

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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _applyCalendar(initial: true);
    _inputsSignature = _signatureOf();
    _sprintsSignature = _sprintsSignatureOf(widget);
    _recompute();
    _startCalendarReads();
    // Open on the now line, or on the start of the day when it is not in view.
    final now = ref.read(clockProvider)();
    final nowOffset = now.difference(_windowStart).inMinutes * _pixelsPerMinute;
    _scrollController = ScrollController(
      initialScrollOffset: nowOffset > 0 ? nowOffset - 60 : 0,
    );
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
    _scrollController.dispose();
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

  /// The quiet outline of a suggestion in its gap, with the chip that opens it.
  /// The outline ignores touches, so the tiles under it stay reachable.
  Widget _batchOutline(BatchSuggestion suggestion) {
    final top =
        suggestion.gapStart.difference(_windowStart).inMinutes * _pixelsPerMinute;
    final height = (suggestion.totalMinutes * _pixelsPerMinute)
        .clamp(_minTileHeight, double.infinity)
        .toDouble();
    return Positioned(
      key: const Key('day_timeline_batch_suggestion'),
      top: top,
      left: _gutterWidth,
      right: _laneWidth,
      height: height,
      child: Stack(
        children: [
          IgnorePointer(
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                    color: const Color(0xFF9CA3AF), style: BorderStyle.solid),
              ),
            ),
          ),
          Positioned(
            right: 4,
            top: 2,
            child: GestureDetector(
              key: const Key('day_timeline_batch_suggestion_open'),
              behavior: HitTestBehavior.opaque,
              onTap: _openBatchSheet,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF9CA3AF)),
                ),
                child: Text('Suggested · ${suggestion.contextName}',
                    style: const TextStyle(
                        fontSize: 11, color: Color(0xFF4B5563))),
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
    _windowStart = DateTime(first.year, first.month, first.day, first.hour);
    final endsOnTheHour = last.minute == 0 && last.second == 0;
    _windowEnd = DateTime(last.year, last.month, last.day, last.hour)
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
    final columns = _tileColumns();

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
        SizedBox(
          height: (totalMinutes * _pixelsPerMinute)
              .clamp(0.0, _viewportHeight)
              .toDouble(),
          child: SingleChildScrollView(
            controller: _scrollController,
            child: SizedBox(
              height: _contentHeight(totalMinutes),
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
                          child: Text(_clock(at),
                              style: TextStyle(
                                  fontSize: 11, color: Colors.grey[500])),
                        ),
                        Expanded(
                            child: Divider(
                                height: 1, color: Colors.grey[200])),
                      ],
                    ),
                  ),
                for (final event in _calendarEvents) _eventBlock(event),
                for (final placement in _layout.entries)
                  for (final piece in placement.pieces)
                    _tile(placement, piece, now, sprintsByOutcome,
                        columns[(piece.outcomeId, piece.part)] ??
                            _TileColumn.full),
                _lane(now),
                if (_batchSuggestion != null)
                  _batchOutline(_batchSuggestion!),
                if (!now.isBefore(_windowStart) && now.isBefore(_windowEnd))
                  Positioned(
                    key: const Key('day_timeline_now_line'),
                    top: now.difference(_windowStart).inMinutes *
                        _pixelsPerMinute,
                    left: _gutterWidth - 8,
                    right: _laneWidth,
                    child: const IgnorePointer(
                      child: Divider(
                          height: 2,
                          thickness: 2,
                          color: Color(0xFF2563EB)),
                    ),
                  ),
              ],
            ),
          ),
            ),
          ),
        ),
        if (notWhollyPlaced.isNotEmpty) ...[
          const SizedBox(height: 16),
          _tray(notWhollyPlaced),
        ],
      ],
    );
  }

  /// The line under the capacity label that says what the calendar is doing.
  Widget _calendarStatus(CalendarTimelineState calendar) {
    final (text, retry) = switch (calendar.status) {
      CalendarTimelineStatus.notConnected => (
          'No calendar connected. You can show it in Settings.',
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
          borderRadius: BorderRadius.circular(8),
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

  /// A calendar event: hatched, and not interactive.
  Widget _eventBlock(CalendarEvent event) {
    final start = event.start.isBefore(_windowStart) ? _windowStart : event.start;
    final end = event.end.isAfter(_windowEnd) ? _windowEnd : event.end;
    final height = (end.difference(start).inMinutes * _pixelsPerMinute)
        .clamp(_minTileHeight, double.infinity)
        .toDouble();
    return Positioned(
      key: Key('day_timeline_event_${event.id}'),
      top: start.difference(_windowStart).inMinutes * _pixelsPerMinute,
      left: _gutterWidth,
      right: _laneWidth,
      height: height,
      child: IgnorePointer(
        child: CustomPaint(
          painter: const _HatchPainter(),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: const Color(0xFFD1D5DB)),
            ),
            child: Text(
              '${event.title.isEmpty ? 'Busy' : event.title} · '
              '${_clock(event.start)} – ${_clock(event.end)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: Color(0xFF4B5563)),
            ),
          ),
        ),
      ),
    );
  }

  /// Which column each tile is drawn in.
  ///
  /// A tile kept whole at the start of its window may overlap another entry's
  /// tile. The two are drawn side by side, so neither hides the other: the
  /// kept tile takes the right half, the tile it overlaps the left half. A
  /// kept tile that overlaps nothing keeps the whole lane.
  ///
  /// The overlap is the one the user sees, so it is measured on the tiles as
  /// they are drawn, not on their times. A tile can be drawn taller than its
  /// time: a kept tile has a line of its own to say why, and any tile has
  /// room for its one line.
  Map<(String, int), _TileColumn> _tileColumns() {
    final columns = <(String, int), _TileColumn>{};
    for (final placement in _layout.entries) {
      final kept = _keptPiece(placement);
      if (kept == null) continue;
      final keptBounds = _drawnBounds(kept);
      var overlaps = false;
      for (final other in _layout.entries) {
        if (other.outcomeId == placement.outcomeId) continue;
        for (final piece in other.pieces) {
          // A kept tile is not counted as the tile underneath here: two
          // tiles kept at their windows' starts would both take the right
          // half and still overlap each other, which this story accepts.
          if (piece.windowShortfall != null) continue;
          final bounds = _drawnBounds(piece);
          if (keptBounds.top < bounds.bottom && bounds.top < keptBounds.bottom) {
            columns[(piece.outcomeId, piece.part)] = _TileColumn.left;
            overlaps = true;
          }
        }
      }
      if (overlaps) columns[(kept.outcomeId, kept.part)] = _TileColumn.right;
    }
    return columns;
  }

  /// The height a tile is drawn at, in pixels.
  ///
  /// A tile is as tall as its time, but never shorter than the lines it has
  /// to show: a tile kept at its window's start needs a line of its own to
  /// say why, and every tile needs room for its one line.
  double _drawnHeight(PlacedPiece piece) {
    final naturalHeight = piece.minutes * _pixelsPerMinute;
    final minimum =
        piece.windowShortfall == null ? _minTileHeight : _keptTileHeight;
    return naturalHeight < minimum ? minimum : naturalHeight;
  }

  /// The vertical span a tile is drawn in, in pixels from the top of the day.
  ({double top, double bottom}) _drawnBounds(PlacedPiece piece) {
    final top = piece.start.difference(_windowStart).inMinutes * _pixelsPerMinute;
    return (top: top, bottom: top + _drawnHeight(piece));
  }

  /// The height the scrollable content needs, in pixels.
  ///
  /// The window says how much of the day is drawn, but a tile can be drawn
  /// taller than its time: a tile kept at its window's start needs a line of
  /// its own to say why. The content is tall enough for the tallest tile as
  /// it is drawn, so a tile near the end of the day is not cut off, and the
  /// line that says why can be scrolled to.
  double _contentHeight(int windowMinutes) {
    final windowHeight = windowMinutes * _pixelsPerMinute;
    var height = windowHeight;
    for (final placement in _layout.entries) {
      for (final piece in placement.pieces) {
        final bottom = _drawnBounds(piece).bottom;
        if (bottom > height) height = bottom;
      }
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
    switch (piece.windowShortfall!) {
      case WindowShortfall.windowTooShort:
        return '"${entry.title}" needs ${_duration(entry.estimateMinutes)}, '
            'more than its window gives. It stays in your Plan, at $at.';
      case WindowShortfall.windowFull:
        return '"${entry.title}"\'s window is already full. It stays in your '
            'Plan, at $at, over what is there.';
    }
  }

  Widget _tile(
    EntryPlacement placement,
    PlacedPiece piece,
    DateTime now,
    Map<String, List<TileSprintMark>> sprintsByOutcome,
    _TileColumn column,
  ) {
    final entry = _entryFor(placement.outcomeId);
    final state = entry.isDone
        ? _TileState.done
        : entry.isRunning
            ? _TileState.running
            : (piece.end.isBefore(now) && !entry.isEngaged)
                ? _TileState.notStarted
                : _TileState.upcoming;
    final (background, border, foreground) = switch (state) {
      _TileState.upcoming => (
          const Color(0xFFEFF6FF),
          const Color(0xFFBFDBFE),
          const Color(0xFF1A1A2E)
        ),
      _TileState.running => (
          const Color(0xFF2563EB),
          const Color(0xFF1D4ED8),
          Colors.white
        ),
      _TileState.done => (
          const Color(0xFFF3F4F6),
          const Color(0xFFE5E7EB),
          const Color(0xFF6B7280)
        ),
      _TileState.notStarted => (
          const Color(0xFFFEF3C7),
          const Color(0xFFF59E0B),
          const Color(0xFF1A1A2E)
        ),
    };
    final labels = <String>[
      if (placement.pieces.length > 1) 'part ${piece.part}',
      if (piece.isPinned) 'Set by you',
      switch (state) {
        _TileState.done => 'Done',
        _TileState.running => 'Running',
        _TileState.notStarted => 'Not started',
        _TileState.upcoming => '',
      },
    ].where((label) => label.isNotEmpty).toList();
    // The words a tile kept whole at its window's start carries, so the
    // user can read why it sits there. It has a line of its own: in a half
    // column the detail line is too narrow for the reason to survive
    // beside the time range.
    final reasonText = piece.windowShortfall == null
        ? null
        : _windowShortfallLabel(piece.windowShortfall!);
    // A tile kept at its window's start has a line of its own to say why,
    // so it is given the height that line needs.
    final height = _drawnHeight(piece);
    final timeText = '${_clock(piece.start)} – ${_clock(piece.end)}';
    // The count is the Outcome's, not the piece's: it is shown once, on the
    // piece that opens the Outcome's tiles.
    final sprintCount = _sprintCount(
      piece.part == placement.pieces.first.part
          ? (sprintsByOutcome[placement.outcomeId] ?? const <TileSprintMark>[])
          : const <TileSprintMark>[],
      now,
    );
    final detail = [timeText, ...labels, ?sprintCount].join(' · ');
    // A short tile has one line and no detail line of its own, so the count
    // joins the time there. The count still belongs to the Outcome: it is on
    // the piece that opens the Outcome's tiles, and on no other.
    final compactText = [
      _clock(piece.start),
      if (placement.pieces.length > 1) 'part ${piece.part}',
      ?sprintCount,
    ].join(' · ');
    final titleStyle = TextStyle(
        fontSize: 13, fontWeight: FontWeight.w600, color: foreground);
    final lineStyle = TextStyle(fontSize: 11, color: foreground);

    final body = Container(
      key: Key('day_timeline_tile_${piece.outcomeId}_${piece.part}'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(6),
        // One colour all round: a rounded box border paints only when every
        // side is the same, and the limit edge of a Timeboxed Action is the
        // one side that changes. It is drawn over the tile instead.
        border: Border.all(color: border),
      ),
      child: ClipRect(
        child: reasonText != null
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: titleStyle),
                  Text(reasonText,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: lineStyle),
                  if (height >= _keptTileHeightWithDetail)
                    Text(detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: lineStyle),
                ],
              )
            : height < 48
                ? LayoutBuilder(
                    builder: (context, constraints) => Row(
                      children: [
                        Expanded(
                          child: Text(entry.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: titleStyle),
                        ),
                        const SizedBox(width: 8),
                        // The metadata never takes more than the line has
                        // left once the title has its share, so a tile in a
                        // half column cannot push the title out of the row.
                        ConstrainedBox(
                          constraints: BoxConstraints(
                              maxWidth:
                                  (constraints.maxWidth - 8 - _minTitleWidth)
                                      .clamp(0.0, double.infinity)),
                          child: Text(compactText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: lineStyle),
                        ),
                      ],
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(entry.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: titleStyle),
                      Text(detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: lineStyle),
                    ],
                  ),
      ),
    );

    // The limit edge of a Timeboxed Action: a heavier bottom edge on its tile
    // (issue #923). It is drawn over the tile, not as part of the tile's own
    // border, because a rounded box border paints only when all four sides
    // are the same colour.
    final tile = entry.isTimeboxed
        ? Stack(
            fit: StackFit.expand,
            children: [
              body,
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: _limitEdge(piece, foreground),
              ),
            ],
          )
        : body;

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
      childWhenDragging: Opacity(opacity: 0.3, child: tile),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _openSheet(entry),
        child: tile,
      ),
    );
    // A tile in a half column takes that half of the lane, so the tile it
    // overlaps stays visible and reachable on the other side. The empty half
    // holds nothing, so a touch on it reaches the tile underneath.
    //
    // Two Expanded children, not a width factor on an Align: a width factor
    // leaves the child a loose width, and the tile would size itself to its
    // own text and spill over the tile it is meant to sit beside.
    final columnised = switch (column) {
      _TileColumn.full => draggable,
      _TileColumn.right => Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Expanded(child: SizedBox.shrink()),
            Expanded(child: draggable),
          ],
        ),
      _TileColumn.left => Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: draggable),
            const Expanded(child: SizedBox.shrink()),
          ],
        ),
    };

    return Positioned(
      top: piece.start.difference(_windowStart).inMinutes * _pixelsPerMinute,
      left: _gutterWidth,
      right: _laneWidth,
      height: height,
      child: columnised,
    );
  }

  /// The limit edge of a Timeboxed Action's tile: a heavier bottom edge
  /// (issue #923, docs/DESIGN.md § Day timeline).
  ///
  /// The tile's own border stays one colour all round — a rounded box border
  /// paints only when every side matches — so the edge is drawn over the
  /// tile's bottom, in the tile's own foreground colour.
  Widget _limitEdge(PlacedPiece piece, Color color) {
    return Container(
      key: Key('day_timeline_limit_edge_${piece.outcomeId}_${piece.part}'),
      height: 4,
      decoration: BoxDecoration(
        color: color,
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
              child: ColoredBox(color: Color(0xFFE5E7EB)),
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
                right: 3,
                child: const ColoredBox(color: Color(0xFF2563EB)),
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

  Widget _tray(List<EntryPlacement> placements) {
    return Container(
      key: const Key('day_timeline_tray'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        borderRadius: BorderRadius.circular(8),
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
                              ? (_entryFor(placement.outcomeId)
                                          .timeWindowHours !=
                                      null
                                  ? 'Its time window does not open today.'
                                  : 'Its time context allows no time today.')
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

/// Diagonal hatching for calendar events.
class _HatchPainter extends CustomPainter {
  const _HatchPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(6)));
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFF3F4F6));
    final line = Paint()
      ..color = const Color(0xFFD1D5DB)
      ..strokeWidth = 1;
    for (var x = -size.height; x < size.width; x += 8) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), line);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HatchPainter oldDelegate) => false;
}
