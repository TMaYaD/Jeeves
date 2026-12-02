/// What a day timeline tile shows, and how much of it fits.
///
/// The tile's rows are chosen by the height the tile is drawn at and by the
/// text size it is drawn at: a tile shows the rows that fit inside it, and
/// nothing else. Every height is measured with the text the tile will
/// actually draw, so a large text size never overflows a tile.
library;

import 'package:flutter/material.dart';

/// The state a timeline tile is drawn in.
enum TimelineTileState { upcoming, running, done, notStarted }

/// The padding above and below a tile's lines.
const double timelineTileVerticalPadding = 2.0;

/// The padding to the left and right of a tile's lines.
const double timelineTileHorizontalPadding = 8.0;

/// The height a tile is drawn at below which it shows one line only.
const double timelineTileOneRowHeight = 40.0;

/// The height a tile is drawn at from which it shows its tags.
const double timelineTileTagsHeight = 56.0;

/// The length of a piece, in minutes, from which it shows the Sprints done on
/// it, one after another.
const int timelineTileSprintListMinutes = 120;

/// The width the title keeps of its row when marks stand before it, at the
/// usual text size.
///
/// A mark is only worth the room it takes while the title can still be read.
/// This is about three characters of the title at the usual text size: below
/// it the title is an ellipsis and nothing else, so the marks give way.
const double timelineTileMinMarkedTitleWidth = 24.0;

/// The width the title keeps of its row when marks stand before it, at the
/// text size in force.
///
/// The floor is a number of characters of the title, so it grows with the
/// text size: a character at twice the text size is twice as wide, and the
/// title would be an ellipsis and nothing else in the same room.
double timelineTileMinMarkedTitleWidthAt(TextScaler scaler) =>
    timelineTileMinMarkedTitleWidth *
    (scaler.scale(timelineTileTitleFontSize) / timelineTileTitleFontSize);

/// The colours a timeline tile is drawn in.
class TimelineTileColors {
  const TimelineTileColors({
    required this.background,
    required this.border,
    required this.title,
    required this.meta,
    required this.mark,
  });

  /// The tile's fill. A tile that was not started has none.
  final Color background;

  /// The tile's border. The border of a tile that was not started is dashed,
  /// so it is drawn rather than filled in.
  final Color border;

  /// The colour of the title.
  final Color title;

  /// The colour of the lines under the title.
  final Color meta;

  /// The colour of the marks before the title: the one that says the state,
  /// and the one that says the tile covers an event.
  final Color mark;

  /// The colours of a tile in [state].
  factory TimelineTileColors.forState(TimelineTileState state) =>
      switch (state) {
        TimelineTileState.upcoming => const TimelineTileColors(
            background: Color(0xFFE6EFFA),
            border: Color(0xFF2667B7),
            title: Color(0xFF18202E),
            meta: Color(0xFF4A5568),
            mark: Color(0xFF18202E),
          ),
        TimelineTileState.running => const TimelineTileColors(
            background: Color(0xFF2667B7),
            border: Color(0xFF1E4F8F),
            title: Color(0xFFFFFFFF),
            meta: Color(0xFFFFFFFF),
            mark: Color(0xFFFFFFFF),
          ),
        TimelineTileState.done => const TimelineTileColors(
            background: Color(0xFFE5F5EB),
            border: Color(0xFF16A34A),
            title: Color(0xFF18202E),
            meta: Color(0xFF4A5568),
            mark: Color(0xFF18202E),
          ),
        TimelineTileState.notStarted => const TimelineTileColors(
            background: Color(0x00000000),
            border: Color(0xFF667085),
            title: Color(0xFF4A5568),
            meta: Color(0xFF4A5568),
            mark: Color(0xFF4A5568),
          ),
      };
}

/// The size of a tile's title, in the text size in force.
const double timelineTileTitleFontSize = 13.0;

/// The style of a tile's title.
TextStyle timelineTileTitleStyle(Color color) => TextStyle(
    fontSize: timelineTileTitleFontSize,
    fontWeight: FontWeight.w600,
    color: color);

/// The style of a tile's lines under the title.
TextStyle timelineTileMetaStyle(Color color) =>
    TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color);

/// The style of a tile's tags.
TextStyle timelineTileTagStyle(Color color) =>
    TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color);

/// The colour of the words on a chip. The chip is white in every state, so
/// its words are a colour that reads on white.
const Color timelineTileTagForeground = Color(0xFF18202E);

/// The chip that names the event a tile covers.
String timelineTileClashChip(String event) => 'Overlaps $event';

/// The height one line of [style] takes at [scaler], measured the way the
/// widget draws it: the font's own line height at the text size in force.
double timelineLineHeight(
    BuildContext context, TextStyle style, TextScaler scaler) {
  final painter = TextPainter(
    text: TextSpan(
      text: 'Ag',
      style: DefaultTextStyle.of(context).style.merge(style),
    ),
    textDirection: TextDirection.ltr,
    textScaler: scaler,
    maxLines: 1,
  )..layout();
  return painter.height;
}

/// The heights of the lines a tile is drawn in, measured at the text size the
/// tile is drawn at.
class TimelineTileMetrics {
  const TimelineTileMetrics({
    required this.titleHeight,
    required this.metaHeight,
    required this.tagHeight,
  });

  /// The height of the title's line.
  final double titleHeight;

  /// The height of a line under the title.
  final double metaHeight;

  /// The height of a tag's line.
  final double tagHeight;

  /// The heights a tile's lines take at the current text size.
  factory TimelineTileMetrics.of(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    return TimelineTileMetrics(
      titleHeight: timelineLineHeight(
          context, timelineTileTitleStyle(const Color(0xFF18202E)), scaler),
      metaHeight: timelineLineHeight(
          context, timelineTileMetaStyle(const Color(0xFF18202E)), scaler),
      tagHeight: timelineLineHeight(
          context, timelineTileTagStyle(const Color(0xFF18202E)), scaler),
    );
  }
}

/// One line of a tile, and the height it takes.
class _TileRow {
  const _TileRow(this.child, this.height);

  final Widget child;
  final double height;
}

/// What a timeline tile shows.
///
/// The rows are drawn in the order title, note, meta, Sprints, tags, and a row
/// is drawn only when the tile is tall enough for it and when it fits under
/// the rows above it. A tile that carries a note — the words that say why it
/// sits at the start of its window — always shows it: the tile is drawn tall
/// enough for it.
class TimelineTileBody extends StatelessWidget {
  const TimelineTileBody({
    super.key,
    required this.title,
    required this.state,
    required this.height,
    required this.metaText,
    this.borderWidth = 0,
    this.sprintCount,
    this.minutes = 0,
    this.sprintLines = const [],
    this.note,
    this.tags = const [],
    this.clash,
  });

  /// The title of the Outcome, with " · part N" when the Outcome is split.
  final String title;

  /// The state the tile is drawn in.
  final TimelineTileState state;

  /// The height the tile is drawn at, in pixels. The body shows only what
  /// fits in it.
  final double height;

  /// The width of the tile's own border, in pixels. The border takes room
  /// from the tile's lines, so it is counted out of the room the body has.
  final double borderWidth;

  /// The line under the title: the time range, the duration, the Sprint count
  /// and, for a tile that was not started, the words "Not started".
  final String metaText;

  /// The Outcome's Sprint count, when it ran any. It joins the title on a
  /// tile that shows one line only.
  final String? sprintCount;

  /// The length of the piece the tile stands for, in minutes.
  final int minutes;

  /// The Sprints done on the piece, one line: "1: 10:00 AM · 20m".
  final List<String> sprintLines;

  /// Why the tile sits at the start of its window; null on an ordinary tile.
  final String? note;

  /// The chips under the tile's lines: "Timeboxed", "Set by you".
  final List<String> tags;

  /// The event in the calendar the tile covers, when the user set the tile's
  /// time themselves. The tile carries a mark that says so, and a chip that
  /// names it when it has room for one.
  final String? clash;

  /// The width the title keeps of a tile's one line, so the words beside it
  /// cannot push the title out of the row.
  static const double _minTitleWidth = 56.0;

  /// The room left below a row, so a line that measures a hair taller than
  /// the room it was given cannot overflow the tile.
  static const double _fitSlack = 1.0;

  /// What a chip costs around its text: two pixels of padding above and
  /// below, and a border on each side.
  static const double _tagChrome = 6.0;

  /// The width of the mark that says the tile covers an event.
  static const double _clashMarkWidth = 13.0;

  /// The gap between two marks before the title.
  static const double _markGap = 2.0;

  /// The gap between the title and the words beside it.
  static const double _trailingGap = 8.0;

  /// The width the mark that says the state takes.
  double get _stateMarkWidth => switch (state) {
        TimelineTileState.done => 13.0,
        TimelineTileState.running => 8.0,
        TimelineTileState.upcoming || TimelineTileState.notStarted => 0.0,
      };

  @override
  Widget build(BuildContext context) {
    final colors = TimelineTileColors.forState(state);
    final scaler = MediaQuery.textScalerOf(context);
    final titleStyle = timelineTileTitleStyle(colors.title);
    final metaStyle = timelineTileMetaStyle(colors.meta);
    final tagStyle = timelineTileTagStyle(timelineTileTagForeground);

    final titleHeight = timelineLineHeight(context, titleStyle, scaler);
    final metaHeight = timelineLineHeight(context, metaStyle, scaler);
    final tagHeight = timelineLineHeight(context, tagStyle, scaler);
    // A chip is its text, two pixels of padding above and below it, and a
    // border on each side.
    final tagRowHeight = tagHeight + _tagChrome;
    // The room the lines have: the tile's height, less its padding and less
    // the border that takes a pixel on each side.
    final available =
        height - 2 * timelineTileVerticalPadding - 2 * borderWidth;
    // The room the title keeps of its row when marks stand before it, at the
    // text size in force.
    final titleFloor = timelineTileMinMarkedTitleWidthAt(scaler);

    final noteText = note;
    if (noteText != null) {
      if (available < titleHeight) {
        // Only the title itself fits.
        return _titleRow(colors, titleStyle, titleFloor, false);
      }
      // The note says why the tile sits at the start of its window, so it
      // always has a line of its own.
      final rows = <_TileRow>[_TileRow(_text(noteText, metaStyle), metaHeight)];
      var used = titleHeight + metaHeight;
      if (available >= used + metaHeight + _fitSlack) {
        rows.add(_TileRow(_text(metaText, metaStyle), metaHeight));
        used += metaHeight;
      }
      final sprintRow = _sprintRow(metaStyle);
      if (sprintRow != null && available >= used + metaHeight + _fitSlack) {
        rows.add(_TileRow(sprintRow, metaHeight));
        used += metaHeight;
      }
      final tagsRow = _tagsRow(tagStyle);
      var clashChipShown = false;
      if (tagsRow != null && available >= used + tagRowHeight + _fitSlack) {
        rows.add(_TileRow(tagsRow, tagRowHeight));
        clashChipShown = clash != null;
      }
      return _stacked(
          colors, titleStyle, titleHeight, rows, titleFloor, clashChipShown);
    }

    final oneRowHeight =
        titleHeight > metaHeight ? titleHeight : metaHeight;
    final stackedFits =
        available >= titleHeight + metaHeight + _fitSlack;
    if (height < timelineTileOneRowHeight || !stackedFits) {
      if (available < oneRowHeight) {
        // Only the title itself fits.
        return _titleRow(colors, titleStyle, titleFloor, false);
      }
      return _oneRow(colors, titleStyle, metaStyle, titleFloor, false);
    }

    final rows = <_TileRow>[_TileRow(_text(metaText, metaStyle), metaHeight)];
    var used = titleHeight + metaHeight;
    final sprintRow = _sprintRow(metaStyle);
    if (sprintRow != null && available >= used + metaHeight + _fitSlack) {
      rows.add(_TileRow(sprintRow, metaHeight));
      used += metaHeight;
    }
    final tagsRow = _tagsRow(tagStyle);
    var clashChipShown = false;
    if (tagsRow != null && available >= used + tagRowHeight + _fitSlack) {
      rows.add(_TileRow(tagsRow, tagRowHeight));
      clashChipShown = clash != null;
    }
    return _stacked(
        colors, titleStyle, titleHeight, rows, titleFloor, clashChipShown);
  }

  /// The one-line tile: the marks, the title, and the words beside it.
  ///
  /// The words beside the title need the title's share of the row, so they
  /// give way before the title does: a tile in a narrow lane shows its title
  /// alone rather than a squeezed one.
  Widget _oneRow(
    TimelineTileColors colors,
    TextStyle titleStyle,
    TextStyle metaStyle,
    double titleFloor,
    bool clashChipShown,
  ) {
    final trailing = sprintCount ??
        (state == TimelineTileState.notStarted ? 'Not started' : '');
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final leading =
            _leadingMarks(colors, width, titleFloor, clashChipShown);
        // The room the title keeps of its row: the width it always keeps, or
        // the floor it needs to be read in at the text size in force,
        // whichever is more. The words beside the title get what is left, so
        // they cannot squeeze the title below its floor.
        final titleReserveWidth =
            titleFloor > _minTitleWidth ? titleFloor : _minTitleWidth;
        // The room the words beside the title have once the marks and the
        // title's own share are taken out of the row.
        final trailingRoom =
            width - leading.width - _trailingGap - titleReserveWidth;
        final showTrailing = trailing.isNotEmpty && trailingRoom > 0;
        return Row(
          children: [
            for (final mark in leading.marks) mark,
            Expanded(
              child: Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: titleStyle),
            ),
            if (showTrailing) ...[
              const SizedBox(width: _trailingGap),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: trailingRoom),
                child: Text(trailing,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: metaStyle),
              ),
            ],
          ],
        );
      },
    );
  }

  /// The title's line: the marks before the title, and the title itself.
  Widget _titleRow(TimelineTileColors colors, TextStyle titleStyle,
      double titleFloor, bool clashChipShown) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final leading = _leadingMarks(
            colors, constraints.maxWidth, titleFloor, clashChipShown);
        return Row(
          children: [
            for (final mark in leading.marks) mark,
            Expanded(
              child: Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: titleStyle),
            ),
          ],
        );
      },
    );
  }

  /// The marks before the title, and the room they take.
  ///
  /// A tile that covers an event carries a mark that says so: a tile too
  /// short for the chip that names the event would otherwise hide the clash.
  ///
  /// The title comes first: a mark is only kept while the title would still
  /// have [titleFloor] pixels to be read in. The marks give way in the order
  /// the design says — the state's own mark first, the clash last — so a tile
  /// too narrow for both shows its title alone.
  ({List<Widget> marks, double width}) _leadingMarks(TimelineTileColors colors,
      double width, double titleFloor, bool clashChipShown) {
    final stateMark = _stateMark(colors);
    final clashMark = _clashMark(colors, clashChipShown);
    final marks = <({Widget mark, double width})>[
      if (stateMark != null) (mark: stateMark, width: _stateMarkWidth),
      if (clashMark != null) (mark: clashMark, width: _clashMarkWidth),
    ];
    var used = _marksWidth(marks);
    while (marks.isNotEmpty && width - used < titleFloor) {
      marks.removeAt(0);
      used = _marksWidth(marks);
    }
    final widgets = <Widget>[];
    for (var i = 0; i < marks.length; i++) {
      if (i > 0) widgets.add(const SizedBox(width: _markGap));
      widgets.add(marks[i].mark);
    }
    return (marks: widgets, width: used);
  }

  /// The room a list of marks takes, with a gap between them.
  static double _marksWidth(List<({Widget mark, double width})> marks) {
    var used = 0.0;
    for (var i = 0; i < marks.length; i++) {
      if (i > 0) used += _markGap;
      used += marks[i].width;
    }
    return used;
  }

  /// The tile's lines, one under another.
  ///
  /// The rows are laid out by their measured heights rather than by a column,
  /// so a row that does not fit is cut off instead of overflowing the tile.
  /// The first row starts below the title, at the height the title takes at
  /// the text size in force, so no two lines are drawn on top of each other.
  Widget _stacked(
    TimelineTileColors colors,
    TextStyle titleStyle,
    double titleHeight,
    List<_TileRow> rows,
    double titleFloor,
    bool clashChipShown,
  ) {
    var top = titleHeight;
    final positioned = <Widget>[];
    for (final row in rows) {
      positioned
          .add(Positioned(left: 0, top: top, right: 0, child: row.child));
      top += row.height;
    }
    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        Positioned(
          left: 0,
          top: 0,
          right: 0,
          child:
              _titleRow(colors, titleStyle, titleFloor, clashChipShown),
        ),
        ...positioned,
      ],
    );
  }

  /// The line that lists the Sprints done on the piece, when the piece is
  /// long enough and has any.
  Widget? _sprintRow(TextStyle metaStyle) {
    if (sprintLines.isEmpty) return null;
    if (minutes < timelineTileSprintListMinutes) return null;
    return _text(sprintLines.join(' · '), metaStyle);
  }

  /// The line of chips under the tile's lines, when the tile is tall enough
  /// for it.
  Widget? _tagsRow(TextStyle tagStyle) {
    final chips = <String>[
      ...tags,
      if (clash != null) timelineTileClashChip(clash!),
    ];
    if (chips.isEmpty) return null;
    if (height < timelineTileTagsHeight) return null;
    return Row(
      children: [
        for (final tag in chips)
          Flexible(
            child: Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: const Color(0xFFDCE2EB)),
                ),
                child: Text(tag,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tagStyle),
              ),
            ),
          ),
      ],
    );
  }

  Widget _text(String text, TextStyle style) => Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      );

  /// The mark before the title that says the state: a check for a tile that
  /// is done, a dot for the one that is running. Neither is animated, so the
  /// timeline settles.
  Widget? _stateMark(TimelineTileColors colors) => switch (state) {
        TimelineTileState.done => Semantics(
            container: true,
            excludeSemantics: true,
            label: 'Done',
            child: Icon(Icons.check, size: 13, color: colors.mark),
          ),
        TimelineTileState.running => Semantics(
            container: true,
            excludeSemantics: true,
            label: 'Running',
            child: Container(
              width: 8,
              height: 8,
              decoration:
                  BoxDecoration(color: colors.mark, shape: BoxShape.circle),
            ),
          ),
        TimelineTileState.upcoming || TimelineTileState.notStarted => null,
      };

  /// The mark before the title that says the tile covers an event in the
  /// calendar. The event stands in a column of its own, so the tile is the
  /// only place the clash can be seen.
  ///
  /// The mark speaks for the clash only when the chip that names the event is
  /// not on the tile: on a tile with room for the chip, the chip says it in
  /// words and the mark says nothing, so a screen reader hears it once.
  Widget? _clashMark(TimelineTileColors colors, bool clashChipShown) {
    final event = clash;
    if (event == null) return null;
    final mark = Icon(Icons.event_busy, size: 13, color: colors.mark);
    if (clashChipShown) {
      return ExcludeSemantics(child: mark);
    }
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: 'Overlaps $event',
      child: mark,
    );
  }
}
