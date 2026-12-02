import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/widgets/day_timeline/timeline_tile_body.dart';

const _title = 'Title';
const _meta = '9:00 AM – 10:00 AM · 1h';

/// A tile of [height] pixels, drawn at [textScale].
Widget _tile(
  double height, {
  String title = _title,
  TimelineTileState state = TimelineTileState.upcoming,
  String metaText = _meta,
  String? sprintCount,
  int minutes = 60,
  List<String> sprintLines = const [],
  String? note,
  List<String> tags = const [],
  String? clash,
  double width = 280,
  double textScale = 1.0,
}) {
  // The day timeline draws a border round every tile but one that was not
  // started, and the border takes a pixel on each side of the tile's lines.
  final bordered = state != TimelineTileState.notStarted;
  return MaterialApp(
    home: Scaffold(
      body: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: Center(
          child: SizedBox(
            key: const Key('tile'),
            width: width,
            height: height,
            // The tile's own padding, as the day timeline draws it.
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: timelineTileHorizontalPadding,
                vertical: timelineTileVerticalPadding,
              ),
              decoration: bordered
                  ? BoxDecoration(
                      border: Border.all(color: const Color(0xFF2667B7)))
                  : null,
              child: TimelineTileBody(
                title: title,
                state: state,
                height: height,
                borderWidth: bordered ? 1 : 0,
                metaText: metaText,
                sprintCount: sprintCount,
                minutes: minutes,
                sprintLines: sprintLines,
                note: note,
                tags: tags,
                clash: clash,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The width of a tile that leaves [bodyWidth] pixels for its lines: the
/// tile's own padding takes eight on each side and its border one more.
double _tileWidth(double bodyWidth) =>
    bodyWidth + 2 * timelineTileHorizontalPadding + 2;

/// Whether every line of text in the tile stays inside the tile.
bool _textStaysInside(WidgetTester tester) {
  final tile = tester.getRect(find.byKey(const Key('tile')));
  final lines = find.descendant(
      of: find.byKey(const Key('tile')), matching: find.byType(RichText));
  for (final element in lines.evaluate()) {
    final render = element.renderObject! as RenderParagraph;
    final rect = render.localToGlobal(Offset.zero) & render.size;
    if (!tile.contains(rect.topLeft)) return false;
    if (!tile.contains(rect.bottomRight)) return false;
  }
  return true;
}

/// The lines of text in the tile, as rects.
List<Rect> _textRects(WidgetTester tester) {
  final lines = find.descendant(
      of: find.byKey(const Key('tile')), matching: find.byType(RichText));
  return [
    for (final element in lines.evaluate())
      (element.renderObject! as RenderParagraph).localToGlobal(Offset.zero) &
          (element.renderObject! as RenderParagraph).size,
  ];
}

/// Whether two lines of the tile are drawn on top of each other.
bool _textOverlaps(WidgetTester tester) {
  final rects = _textRects(tester);
  for (var i = 0; i < rects.length; i++) {
    for (var j = i + 1; j < rects.length; j++) {
      if (rects[i].overlaps(rects[j])) return true;
    }
  }
  return false;
}

void main() {
  testWidgets('a short tile shows one line, with no meta line of its own',
      (tester) async {
    await tester.pumpWidget(_tile(30));

    expect(find.text(_title), findsOneWidget);
    expect(find.text(_meta), findsNothing);
  });

  testWidgets('a tile of 48 pixels shows the title and the meta line',
      (tester) async {
    await tester.pumpWidget(_tile(48));

    expect(find.text(_title), findsOneWidget);
    expect(find.text(_meta), findsOneWidget);
  });

  testWidgets('the lines of a tile are drawn one under another',
      (tester) async {
    await tester.pumpWidget(_tile(48));

    final title = tester.getRect(find.text(_title));
    final meta = tester.getRect(find.text(_meta));
    expect(meta.top, greaterThanOrEqualTo(title.bottom),
        reason: 'the meta line is under the title, not on it: '
            'the title is $title and the meta line is $meta');
    expect(_textOverlaps(tester), isFalse,
        reason: 'no two lines of the tile are drawn on top of each other');
  });

  testWidgets('a tile that says why it sits there keeps the reason under '
      'its title', (tester) async {
    await tester.pumpWidget(_tile(48, note: 'Window too short'));

    final title = tester.getRect(find.text(_title));
    final reason = tester.getRect(find.text('Window too short'));
    expect(reason.top, greaterThanOrEqualTo(title.bottom),
        reason: 'the reason is under the title, not on it: '
            'the title is $title and the reason is $reason');
    expect(_textOverlaps(tester), isFalse,
        reason: 'no two lines of the tile are drawn on top of each other');
  });

  testWidgets('a tile of 66 pixels shows its tags', (tester) async {
    // The title, the meta line and the chips need 19 + 16 + 22 pixels, and
    // the tile's own padding and border take six more.
    await tester.pumpWidget(_tile(66, tags: const ['Timeboxed']));

    expect(find.text('Timeboxed'), findsOneWidget);
    expect(find.text(_meta), findsOneWidget);
    expect(_textOverlaps(tester), isFalse,
        reason: 'no two lines of the tile are drawn on top of each other');
  });

  testWidgets('a tile of 40 pixels shows no tags yet', (tester) async {
    await tester.pumpWidget(_tile(40, tags: const ['Timeboxed']));

    expect(find.text('Timeboxed'), findsNothing);
  });

  testWidgets('a tile with no room for its chips shows none', (tester) async {
    // The chips are wanted from 56 pixels, but a tile of 60 has room for
    // the title and the meta line only.
    await tester.pumpWidget(_tile(60, tags: const ['Timeboxed']));

    expect(find.text('Timeboxed'), findsNothing);
    expect(find.text(_meta), findsOneWidget);
  });

  testWidgets('a long piece with Sprints shows the Sprints it ran',
      (tester) async {
    await tester.pumpWidget(_tile(140,
        minutes: 150, sprintLines: const ['1: 10:00 AM · 20m', '2: 10:38 AM · 20m']));

    expect(find.text('1: 10:00 AM · 20m · 2: 10:38 AM · 20m'), findsOneWidget);
    expect(_textOverlaps(tester), isFalse,
        reason: 'no two lines of the tile are drawn on top of each other');
  });

  testWidgets('a short piece with Sprints shows no list of them',
      (tester) async {
    await tester.pumpWidget(_tile(140,
        minutes: 30, sprintLines: const ['1: 10:00 AM · 20m']));

    expect(find.text('1: 10:00 AM · 20m'), findsNothing);
  });

  testWidgets('a tile that says why it sits there keeps the reason',
      (tester) async {
    // The tile is drawn tall enough for its title and the reason, which is
    // more than its time needs: the title and the reason need 19 + 16
    // pixels, and the tile's own padding and border take six more.
    await tester.pumpWidget(_tile(44, note: 'Window too short'));

    expect(find.text(_title), findsOneWidget);
    final reason = find.text('Window too short');
    expect(reason, findsOneWidget);
    expect(tester.renderObject<RenderParagraph>(reason).didExceedMaxLines,
        isFalse,
        reason: 'the reason is not cut off');
    expect(_textOverlaps(tester), isFalse,
        reason: 'no two lines of the tile are drawn on top of each other');
  });

  testWidgets('a done tile carries a check, and a running one a live dot',
      (tester) async {
    await tester.pumpWidget(_tile(60, state: TimelineTileState.done));
    expect(find.bySemanticsLabel('Done'), findsOneWidget);

    await tester.pumpWidget(_tile(60, state: TimelineTileState.running));
    expect(find.bySemanticsLabel('Running'), findsOneWidget);
  });

  testWidgets('a tile that was not started says so on its one line',
      (tester) async {
    await tester.pumpWidget(_tile(30, state: TimelineTileState.notStarted));

    expect(find.text('Not started'), findsOneWidget);
  });

  testWidgets('a tile with a Sprint count shows the count on its one line',
      (tester) async {
    await tester.pumpWidget(
        _tile(30, sprintCount: '1 sprint · 23m'));

    expect(find.text('1 sprint · 23m'), findsOneWidget);
  });

  testWidgets('a narrow tile drops the words beside the title', (tester) async {
    // The tile is 70 pixels wide, so its lines have 52 pixels. The count
    // needs a gap and the title's own share, which do not fit beside the
    // mark that says the tile is running.
    await tester.pumpWidget(_tile(30, width: 70,
        state: TimelineTileState.running, sprintCount: '1 sprint · 23m'));

    expect(tester.takeException(), isNull);
    expect(find.text(_title), findsOneWidget);
    expect(find.text('1 sprint · 23m'), findsNothing,
        reason: 'the count gives way before the title does');
    expect(tester.getSize(find.text(_title)).width, greaterThanOrEqualTo(40),
        reason: 'the title keeps the room the count would have taken');
  });

  testWidgets('a tile that covers an event says so, even when it is too '
      'short for a chip', (tester) async {
    final semantics = tester.ensureSemantics();
    // The tile is too short for the chip that names the event, so the mark
    // beside the title is the only sign of the clash.
    await tester.pumpWidget(_tile(30, clash: 'Lunch'));

    expect(find.bySemanticsLabel('Overlaps Lunch'), findsOneWidget);
    expect(find.text('Overlaps Lunch'), findsNothing);
    semantics.dispose();
  });

  testWidgets('a tile with room for the chip says the clash once', (tester) async {
    final semantics = tester.ensureSemantics();
    // The tile has room for the chip that names the event, so the chip says
    // it in words and the mark beside the title says nothing: a screen
    // reader hears the clash once, not twice.
    await tester.pumpWidget(_tile(80, clash: 'Lunch'));

    expect(find.text('Overlaps Lunch'), findsOneWidget,
        reason: 'the chip names the event');
    expect(find.bySemanticsLabel('Overlaps Lunch'), findsOneWidget,
        reason: 'the chip says the clash once, and the mark says nothing');
    semantics.dispose();
  });

  group('a tile in a narrow lane', () {
    testWidgets('the title keeps the room it needs, and the state’s mark '
        'gives way', (tester) async {
      // The tile's lines are 44 pixels wide. The mark that says the tile is
      // done and the mark that says it covers an event would take 28 of them
      // between them, which would leave the title 16 pixels: too little to
      // read. The state’s own mark gives way first, so the clash mark stays
      // and the title keeps 29 pixels.
      await tester.pumpWidget(_tile(30,
          width: _tileWidth(44),
          state: TimelineTileState.done,
          clash: 'Lunch'));

      expect(find.bySemanticsLabel('Done'), findsNothing,
          reason: 'the state’s mark gives way before the clash mark');
      expect(find.bySemanticsLabel('Overlaps Lunch'), findsOneWidget,
          reason: 'the clash mark is the last of the two to give way');
      expect(tester.getSize(find.text(_title)).width,
          greaterThanOrEqualTo(timelineTileMinMarkedTitleWidth),
          reason: 'the title keeps the room it needs to be read');
    });

    testWidgets('a tile too narrow for the clash mark shows its title alone',
        (tester) async {
      // The tile's lines are 30 pixels wide. The clash mark would take 13
      // of them and leave the title 17: too little to read, so the title
      // wins and the mark gives way.
      await tester.pumpWidget(
          _tile(30, width: _tileWidth(30), clash: 'Lunch'));

      expect(find.bySemanticsLabel('Overlaps Lunch'), findsNothing,
          reason: 'the title keeps its room; the mark gives way');
      expect(tester.getSize(find.text(_title)).width,
          greaterThanOrEqualTo(timelineTileMinMarkedTitleWidth),
          reason: 'the title keeps the room it needs to be read');
    });

    testWidgets('a tile whose lines are 13 pixels wide still shows its title',
        (tester) async {
      await tester.pumpWidget(_tile(30,
          width: _tileWidth(13), state: TimelineTileState.done));

      expect(tester.takeException(), isNull);
      expect(find.text(_title), findsOneWidget);
      expect(tester.getSize(find.text(_title)).width, greaterThan(0),
          reason: 'the title is not squeezed out of the row');
      expect(find.bySemanticsLabel('Done'), findsNothing,
          reason: 'the mark gives way rather than take the title’s room');
    });

    testWidgets('at twice the text size the marks give way before the title '
        'does', (tester) async {
      final semantics = tester.ensureSemantics();
      // The tile's lines are 44 pixels wide, which is enough for the clash
      // mark at the usual text size. At twice the text size the title needs
      // twice the room to be read in, so neither mark is worth its room and
      // the title keeps the whole row.
      await tester.pumpWidget(_tile(30,
          title: 'A title too long for the row',
          width: _tileWidth(44),
          state: TimelineTileState.done,
          clash: 'Lunch',
          textScale: 2.0));

      expect(find.bySemanticsLabel('Done'), findsNothing,
          reason: 'the state’s mark gives way before the clash mark');
      expect(find.bySemanticsLabel('Overlaps Lunch'), findsNothing,
          reason: 'the clash mark gives way rather than squeeze the title');
      expect(tester.getSize(find.textContaining('A title too long')).width,
          greaterThanOrEqualTo(44),
          reason: 'the title keeps the whole row');
      semantics.dispose();
    });
  });

  group('at three times the text size', () {
    testWidgets('the count beside the title does not squeeze the title below '
        'its floor', (tester) async {
      // At three times the text size the title needs 72 pixels to be read in.
      // The tile's lines are 100 pixels wide, and the mark that says the tile
      // is done takes 13 of them, so the count beside the title may have only
      // what the title does not need.
      await tester.pumpWidget(_tile(70,
          width: _tileWidth(100),
          state: TimelineTileState.done,
          sprintCount: '1 sprint · 23m',
          textScale: 3.0));

      expect(find.text('1 sprint · 23m'), findsOneWidget,
          reason: 'the count is beside the title');
      expect(tester.getSize(find.text(_title)).width, greaterThanOrEqualTo(72),
          reason: 'the title keeps the room it needs to be read in');
    });

    testWidgets('the count beside the title does not squeeze the title below '
        'its floor when there are no marks', (tester) async {
      await tester.pumpWidget(_tile(70,
          width: _tileWidth(100),
          sprintCount: '1 sprint · 23m',
          textScale: 3.0));

      expect(find.text('1 sprint · 23m'), findsOneWidget,
          reason: 'the count is beside the title');
      expect(tester.getSize(find.text(_title)).width, greaterThanOrEqualTo(72),
          reason: 'the title keeps the room it needs to be read in');
    });
  });

  testWidgets('the words on a chip are readable on the chip', (tester) async {
    await tester.pumpWidget(
        _tile(80, state: TimelineTileState.running, tags: const ['Timeboxed']));

    final chip = find.text('Timeboxed');
    final background = tester
        .widget<Container>(
            find.ancestor(of: chip, matching: find.byType(Container)).first)
        .decoration as BoxDecoration;
    final foreground = tester.widget<Text>(chip).style!.color;

    expect(foreground, isNot(background.color),
        reason: 'the words on the chip must be readable on it');
  });

  group('at twice the text size', () {
    testWidgets('a short tile still builds, and its text stays inside it',
        (tester) async {
      await tester.pumpWidget(_tile(30, textScale: 2.0));

      expect(tester.takeException(), isNull);
      expect(find.text(_title), findsOneWidget);
      expect(_textStaysInside(tester), isTrue);
      expect(_textOverlaps(tester), isFalse,
          reason: 'no two lines of the tile are drawn on top of each other');
    });

    testWidgets('a tile of 48 pixels still builds', (tester) async {
      await tester.pumpWidget(_tile(48, textScale: 2.0));

      expect(tester.takeException(), isNull);
      expect(find.text(_title), findsOneWidget);
      expect(_textStaysInside(tester), isTrue);
      expect(_textOverlaps(tester), isFalse,
          reason: 'no two lines of the tile are drawn on top of each other');
    });

    testWidgets('a tile of 60 pixels with tags still builds',
        (tester) async {
      await tester.pumpWidget(
          _tile(60, tags: const ['Timeboxed'], textScale: 2.0));

      expect(tester.takeException(), isNull);
      expect(find.text(_title), findsOneWidget);
      expect(_textStaysInside(tester), isTrue);
      expect(_textOverlaps(tester), isFalse,
          reason: 'no two lines of the tile are drawn on top of each other');
    });

    testWidgets('a tile that says why it sits there still builds',
        (tester) async {
      await tester.pumpWidget(
          _tile(80, note: 'Window too short', textScale: 2.0));

      expect(tester.takeException(), isNull);
      expect(find.text('Window too short'), findsOneWidget);
      expect(_textStaysInside(tester), isTrue);
      expect(_textOverlaps(tester), isFalse,
          reason: 'no two lines of the tile are drawn on top of each other');
    });

    testWidgets('a tile with a list of Sprints still builds',
        (tester) async {
      await tester.pumpWidget(_tile(140,
          minutes: 150,
          sprintLines: const ['1: 10:00 AM · 20m'],
          textScale: 2.0));

      expect(tester.takeException(), isNull);
      expect(find.text(_title), findsOneWidget);
      expect(_textStaysInside(tester), isTrue);
      expect(_textOverlaps(tester), isFalse,
          reason: 'no two lines of the tile are drawn on top of each other');
    });
  });
}
