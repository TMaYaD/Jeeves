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

/// The colours a timeline tile is drawn in.
class TimelineTileColors {
  const TimelineTileColors({
    required this.background,
    required this.border,
    required this.title,
    required this.meta,
    required this.glyph,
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

  /// The colour of the glyph before the title.
  final Color glyph;

  /// The colours of a tile in [state].
  factory TimelineTileColors.forState(TimelineTileState state) =>
      switch (state) {
        TimelineTileState.upcoming => const TimelineTileColors(
            background: Color(0xFFE6EFFA),
            border: Color(0xFF2667B7),
            title: Color(0xFF18202E),
            meta: Color(0xFF4A5568),
            glyph: Color(0xFF18202E),
          ),
        TimelineTileState.running => const TimelineTileColors(
            background: Color(0xFF2667B7),
            border: Color(0xFF1E4F8F),
            title: Color(0xFFFFFFFF),
            meta: Color(0xFFFFFFFF),
            glyph: Color(0xFFFFFFFF),
          ),
        TimelineTileState.done => const TimelineTileColors(
            background: Color(0xFFE5F5EB),
            border: Color(0xFF16A34A),
            title: Color(0xFF18202E),
            meta: Color(0xFF4A5568),
            glyph: Color(0xFF18202E),
          ),
        TimelineTileState.notStarted => const TimelineTileColors(
            background: Color(0x00000000),
            border: Color(0xFF667085),
            title: Color(0xFF4A5568),
            meta: Color(0xFF4A5568),
            glyph: Color(0xFF4A5568),
          ),
      };
}

/// The style of a tile's title.
TextStyle timelineTileTitleStyle(Color color) =>
    TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: color);

/// The style of a tile's lines under the title.
TextStyle timelineTileMetaStyle(Color color) =>
    TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color);

/// The style of a tile's tags.
TextStyle timelineTileTagStyle(Color color) =>
    TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color);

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

  /// The chips under the tile's lines: "Timeboxed", "Set by you", "Overlaps
  /// Accountant call".
  final List<String> tags;

  /// The width the title keeps of a tile's one line, so the words beside it
  /// cannot push the title out of the row.
  static const double _minTitleWidth = 56.0;

  /// The room left below a row, so a line that measures a hair taller than
  /// the room it was given cannot overflow the tile.
  static const double _fitSlack = 1.0;

  /// What a chip costs around its text: two pixels of padding above and
  /// below, and a border on each side.
  static const double _tagChrome = 6.0;

  @override
  Widget build(BuildContext context) {
    final colors = TimelineTileColors.forState(state);
    final scaler = MediaQuery.textScalerOf(context);
    final titleStyle = timelineTileTitleStyle(colors.title);
    final metaStyle = timelineTileMetaStyle(colors.meta);
    final tagStyle = timelineTileTagStyle(colors.title);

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

    final noteText = note;
    if (noteText != null) {
      if (available < titleHeight) {
        // Only the title itself fits.
        return _text(title, titleStyle);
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
      if (tagsRow != null && available >= used + tagRowHeight + _fitSlack) {
        rows.add(_TileRow(tagsRow, tagRowHeight));
      }
      return _stacked(colors, titleStyle, titleHeight, rows);
    }

    final oneRowHeight =
        titleHeight > metaHeight ? titleHeight : metaHeight;
    final stackedFits =
        available >= titleHeight + metaHeight + _fitSlack;
    if (height < timelineTileOneRowHeight || !stackedFits) {
      if (available < oneRowHeight) {
        // Only the title itself fits.
        return _text(title, titleStyle);
      }
      return _oneRow(colors, titleStyle, metaStyle);
    }

    final rows = <_TileRow>[_TileRow(_text(metaText, metaStyle), metaHeight)];
    var used = titleHeight + metaHeight;
    final sprintRow = _sprintRow(metaStyle);
    if (sprintRow != null && available >= used + metaHeight + _fitSlack) {
      rows.add(_TileRow(sprintRow, metaHeight));
      used += metaHeight;
    }
    final tagsRow = _tagsRow(tagStyle);
    if (tagsRow != null && available >= used + tagRowHeight + _fitSlack) {
      rows.add(_TileRow(tagsRow, tagRowHeight));
    }
    return _stacked(colors, titleStyle, titleHeight, rows);
  }

  /// The one-line tile: the glyph, the title, and the count beside it.
  Widget _oneRow(
    TimelineTileColors colors,
    TextStyle titleStyle,
    TextStyle metaStyle,
  ) {
    final trailing = sprintCount ??
        (state == TimelineTileState.notStarted ? 'Not started' : '');
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        children: [
          if (_glyph(colors) != null) _glyph(colors)!,
          Expanded(
            child: Text(title,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: titleStyle),
          ),
          if (trailing.isNotEmpty) ...[
            const SizedBox(width: 8),
            // The words beside the title never take more than the line has
            // left once the title has its share, so a tile in a narrow lane
            // cannot push the title out of the row.
            ConstrainedBox(
              constraints: BoxConstraints(
                  maxWidth: (constraints.maxWidth - 8 - _minTitleWidth)
                      .clamp(0.0, double.infinity)),
              child: Text(trailing,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: metaStyle),
            ),
          ],
        ],
      ),
    );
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
          child: Row(
            children: [
              if (_glyph(colors) != null) _glyph(colors)!,
              Expanded(
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: titleStyle),
              ),
            ],
          ),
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
    if (tags.isEmpty) return null;
    if (height < timelineTileTagsHeight) return null;
    return Row(
      children: [
        for (final tag in tags)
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

  /// The glyph before the title: a check for a tile that is done, a dot for
  /// the one that is running. Neither is animated, so the timeline settles.
  Widget? _glyph(TimelineTileColors colors) => switch (state) {
        TimelineTileState.done => Semantics(
            container: true,
            excludeSemantics: true,
            label: 'Done',
            child: Icon(Icons.check, size: 13, color: colors.glyph),
          ),
        TimelineTileState.running => Semantics(
            container: true,
            excludeSemantics: true,
            label: 'Running',
            child: Container(
              width: 8,
              height: 8,
              decoration:
                  BoxDecoration(color: colors.glyph, shape: BoxShape.circle),
            ),
          ),
        TimelineTileState.upcoming || TimelineTileState.notStarted => null,
      };
}
