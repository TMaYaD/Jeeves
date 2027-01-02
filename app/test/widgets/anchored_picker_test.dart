/// The picker that opens beside its line on a wide screen (issue #1761).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/widgets/anchored_picker.dart';

void main() {
  late List<String?> results;
  late FocusNode lineFocus;

  setUp(() {
    results = [];
    lineFocus = FocusNode();
  });
  tearDown(() => lineFocus.dispose());

  final card = find.byKey(const Key('picker_card'));

  /// A line at [lineRect] that opens the picker when tapped.
  Future<void> open(
    WidgetTester tester, {
    required double width,
    Rect lineRect = const Rect.fromLTWH(300, 100, 500, 40),
  }) async {
    tester.view.physicalSize = Size(width, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Stack(
          children: [
            Positioned.fromRect(
              rect: lineRect,
              child: Builder(
                builder: (context) => TextButton(
                  focusNode: lineFocus,
                  onPressed: () async => results.add(
                    await showPickerBesideLine<String>(
                      context,
                      lineRect: lineRect,
                      lineFocus: lineFocus,
                      builder: (context) => Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(height: 200),
                          TextButton(
                            onPressed: () => Navigator.of(context).pop('one'),
                            child: const Text('pick'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  child: const Text('line'),
                ),
              ),
            ),
          ],
        ),
      ),
    ));
    await tester.tap(find.text('line'));
    await tester.pumpAndSettle();
  }

  testWidgets('under 840 dp it is a bottom sheet', (tester) async {
    await open(tester, width: 839);

    expect(find.byType(BottomSheet), findsOneWidget);
    expect(card, findsNothing);
    await tester.tap(find.text('pick'));
    await tester.pumpAndSettle();
    expect(results, ['one']);
  });

  testWidgets('from 840 dp it is a card over the end of its line',
      (tester) async {
    await open(tester, width: 840);

    expect(find.byType(BottomSheet), findsNothing);
    final rect = tester.getRect(card);
    expect(rect.width, besideLineCardWidth);
    expect(rect.top, 92);
    expect(rect.right, 752);
    await tester.tap(find.text('pick'));
    await tester.pumpAndSettle();
    expect(results, ['one']);
  });

  testWidgets('a line near the edges keeps the whole card on screen',
      (tester) async {
    await open(tester,
        width: 1000, lineRect: const Rect.fromLTWH(0, 560, 200, 40));

    final rect = tester.getRect(card);
    expect(rect.left, 16);
    expect(rect.bottom, 584);
  });

  testWidgets('Esc returns nothing and gives the line the focus back',
      (tester) async {
    await open(tester, width: 1000);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(card, findsNothing);
    expect(results, [null]);
    expect(lineFocus.hasFocus, isTrue);
  });

  testWidgets('a tap outside returns nothing', (tester) async {
    await open(tester, width: 1000);

    await tester.tapAt(const Offset(980, 580));
    await tester.pumpAndSettle();

    expect(results, [null]);
    expect(lineFocus.hasFocus, isTrue);
  });
}
