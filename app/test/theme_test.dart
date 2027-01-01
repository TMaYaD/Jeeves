import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/theme.dart';

/// Corners are 2px for buttons, 4px for chips and fields, 6px for surfaces
/// (docs/DESIGN.md § Roundedness).
void main() {
  Future<void> pump(WidgetTester tester, Widget child) => tester.pumpWidget(
        MaterialApp(
          theme: jeevesTheme,
          home: Scaffold(body: Center(child: child)),
        ),
      );

  /// The corners of the [Material] a widget of type [T] is drawn on.
  BorderRadiusGeometry cornersOf<T extends Widget>(WidgetTester tester) {
    final material = tester.widget<Material>(
      find.descendant(
        of: find.byWidgetPredicate((widget) => widget is T),
        matching: find.byWidgetPredicate(
            (widget) => widget is Material && widget.shape != null),
      ).first,
    );
    return (material.shape! as RoundedRectangleBorder).borderRadius;
  }

  const topCorners6 = BorderRadius.vertical(top: Radius.circular(6));

  testWidgets('every kind of button has 2px corners', (tester) async {
    await pump(
      tester,
      Column(children: [
        FilledButton(onPressed: () {}, child: const Text('Filled')),
        ElevatedButton(onPressed: () {}, child: const Text('Elevated')),
        OutlinedButton(onPressed: () {}, child: const Text('Outlined')),
        TextButton(onPressed: () {}, child: const Text('Text')),
        IconButton(onPressed: () {}, icon: const Icon(Icons.add)),
      ]),
    );

    expect(cornersOf<FilledButton>(tester), BorderRadius.circular(2));
    expect(cornersOf<ElevatedButton>(tester), BorderRadius.circular(2));
    expect(cornersOf<OutlinedButton>(tester), BorderRadius.circular(2));
    expect(cornersOf<TextButton>(tester), BorderRadius.circular(2));
    expect(cornersOf<IconButton>(tester), BorderRadius.circular(2));
  });

  testWidgets('a button that sets its own colours keeps the 2px corners',
      (tester) async {
    await pump(
      tester,
      FilledButton(
        onPressed: () {},
        style: FilledButton.styleFrom(backgroundColor: Colors.red),
        child: const Text('Trash'),
      ),
    );

    expect(cornersOf<FilledButton>(tester), BorderRadius.circular(2));
  });

  testWidgets('chips have 4px corners and a card has 6px', (tester) async {
    await pump(
      tester,
      Column(children: [
        ChoiceChip(
            label: const Text('Low'), selected: true, onSelected: (_) {}),
        const Card(child: Text('Card')),
      ]),
    );

    expect(cornersOf<ChoiceChip>(tester), BorderRadius.circular(4));
    expect(cornersOf<Card>(tester), BorderRadius.circular(6));
  });

  testWidgets('a dialog has 6px corners', (tester) async {
    await pump(tester, const AlertDialog(title: Text('Sure?')));

    expect(cornersOf<AlertDialog>(tester), BorderRadius.circular(6));
  });

  testWidgets('a bottom sheet has 6px top corners', (tester) async {
    await pump(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showModalBottomSheet<void>(
              context: context, builder: (_) => const Text('Sheet')),
          child: const Text('Open'),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(cornersOf<BottomSheet>(tester), topCorners6);
  });

  test('no widget sets corners outside the 2/4/6 scale', () {
    final offScale = RegExp(
        r'Radius\.circular\((?!(?:2|4|6|radius)\))[^)]*\)|StadiumBorder\(');
    final found = <String>[];
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File ||
          !file.path.endsWith('.dart') ||
          file.path.endsWith('.g.dart')) {
        continue;
      }
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].trimLeft().startsWith('//')) continue;
        for (final match in offScale.allMatches(lines[i])) {
          found.add('${file.path}:${i + 1}: ${match[0]}');
        }
      }
    }

    // The sprint ring is a real circle, and so is the button inside it.
    expect(found, [
      matches(r'^lib/widgets/sprint_ring\.dart:\d+: StadiumBorder\($'),
    ]);
  });
}
