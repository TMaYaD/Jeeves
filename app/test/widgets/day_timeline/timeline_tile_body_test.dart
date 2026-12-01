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
  double textScale = 1.0,
}) {
  return MaterialApp(
    home: Scaffold(
      body: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: Center(
          child: SizedBox(
            key: const Key('tile'),
            width: 280,
            height: height,
            // The tile's own padding, as the day timeline draws it.
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: timelineTileHorizontalPadding,
                vertical: timelineTileVerticalPadding,
              ),
              child: TimelineTileBody(
                title: title,
                state: state,
                height: height,
                metaText: metaText,
                sprintCount: sprintCount,
                minutes: minutes,
                sprintLines: sprintLines,
                note: note,
                tags: tags,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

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

  testWidgets('a tile of 60 pixels shows its tags', (tester) async {
    await tester.pumpWidget(_tile(60, tags: const ['Timeboxed']));

    expect(find.text('Timeboxed'), findsOneWidget);
    expect(find.text(_meta), findsOneWidget);
  });

  testWidgets('a tile of 40 pixels shows no tags yet', (tester) async {
    await tester.pumpWidget(_tile(40, tags: const ['Timeboxed']));

    expect(find.text('Timeboxed'), findsNothing);
  });

  testWidgets('a long piece with Sprints shows the Sprints it ran',
      (tester) async {
    await tester.pumpWidget(_tile(140,
        minutes: 150, sprintLines: const ['1: 10:00 AM · 20m', '2: 10:38 AM · 20m']));

    expect(find.text('1: 10:00 AM · 20m · 2: 10:38 AM · 20m'), findsOneWidget);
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
    // more than its time needs.
    await tester.pumpWidget(_tile(40, note: 'Window too short'));

    expect(find.text(_title), findsOneWidget);
    final reason = find.text('Window too short');
    expect(reason, findsOneWidget);
    expect(tester.renderObject<RenderParagraph>(reason).didExceedMaxLines,
        isFalse,
        reason: 'the reason is not cut off');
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

  group('at twice the text size', () {
    testWidgets('a short tile still builds, and its text stays inside it',
        (tester) async {
      await tester.pumpWidget(_tile(30, textScale: 2.0));

      expect(tester.takeException(), isNull);
      expect(find.text(_title), findsOneWidget);
      expect(_textStaysInside(tester), isTrue);
    });

    testWidgets('a tile of 48 pixels still builds', (tester) async {
      await tester.pumpWidget(_tile(48, textScale: 2.0));

      expect(tester.takeException(), isNull);
      expect(find.text(_title), findsOneWidget);
      expect(_textStaysInside(tester), isTrue);
    });

    testWidgets('a tile of 60 pixels with tags still builds',
        (tester) async {
      await tester.pumpWidget(
          _tile(60, tags: const ['Timeboxed'], textScale: 2.0));

      expect(tester.takeException(), isNull);
      expect(find.text(_title), findsOneWidget);
      expect(_textStaysInside(tester), isTrue);
    });

    testWidgets('a tile that says why it sits there still builds',
        (tester) async {
      await tester.pumpWidget(
          _tile(70, note: 'Window too short', textScale: 2.0));

      expect(tester.takeException(), isNull);
      expect(find.text('Window too short'), findsOneWidget);
      expect(_textStaysInside(tester), isTrue);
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
    });
  });
}
