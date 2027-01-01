/// The selection bar's Select all / Deselect all control: the tri-state box
/// that stands where the "Select all" text button used to.
@TestOn('!browser')
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/widgets/outcome_multi_select.dart';
import 'package:jeeves/widgets/select_all_checkbox.dart';

import '../test_helpers.dart';

void main() {
  setUpAll(() async {
    configureSqliteForTests();
    // The app's own font. The default test font draws every glyph wider than
    // Manrope does, so a row that fits in it says nothing about a phone.
    final manrope = FontLoader('Manrope')
      ..addFont(rootBundle.load('assets/fonts/Manrope-VariableFont_wght.ttf'));
    await manrope.load();
  });

  late GtdDatabase db;
  var selectAllCalls = 0;
  var clearCalls = 0;

  setUp(() {
    db = GtdDatabase(NativeDatabase.memory());
    selectAllCalls = 0;
    clearCalls = 0;
  });
  tearDown(() async => db.close());

  Future<void> pumpBar(
    WidgetTester tester, {
    required Set<String> allIds,
    required Set<String> selectedIds,
  }) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        // The bar's Folder picker reads the project's tags; the box under
        // test does not, so the list stays out of the way.
        folderTagsProvider.overrideWith((ref) => Stream.value(const <Tag>[])),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: OutcomeSelectionBar(
            selectedIds: selectedIds,
            allIds: allIds,
            onClear: () => clearCalls++,
            onSelectAll: () => selectAllCalls++,
          ),
        ),
      ),
    ));
    await tester.pump();
  }

  Finder barBox() => find.descendant(
      of: find.byKey(const Key('selection_bar_select_all')),
      matching: find.byType(Checkbox));

  testWidgets('nothing selected: an empty box offering to select',
      (tester) async {
    await pumpBar(tester, allIds: {'a', 'b'}, selectedIds: <String>{});

    expect(tester.widget<Checkbox>(barBox()).value, isFalse);
    expect(find.text('Select all'), findsOneWidget);
  });

  testWidgets('some selected: the dash offering to select the rest',
      (tester) async {
    await pumpBar(tester, allIds: {'a', 'b', 'c'}, selectedIds: {'a'});

    expect(tester.widget<Checkbox>(barBox()).value, isNull);
    expect(find.text('Select all'), findsOneWidget);
    // The text button is gone: the box carries the control now.
    expect(find.widgetWithText(TextButton, 'Select all'), findsNothing);

    await tester.tap(find.byKey(const Key('selection_bar_select_all')));
    await tester.pump();
    expect(selectAllCalls, 1);
    expect(clearCalls, 0);
  });

  testWidgets('every row selected: a full box offering to deselect',
      (tester) async {
    await pumpBar(tester, allIds: {'a', 'b'}, selectedIds: {'a', 'b'});

    expect(tester.widget<Checkbox>(barBox()).value, isTrue);
    expect(find.text('Deselect all'), findsOneWidget);

    await tester.tap(find.byKey(const Key('selection_bar_select_all')));
    await tester.pump();
    expect(clearCalls, 1);
    expect(selectAllCalls, 0);
  });

  testWidgets('the label and the state are announced together',
      (tester) async {
    final handle = tester.ensureSemantics();

    await pumpBar(tester, allIds: {'a', 'b', 'c'}, selectedIds: {'a'});
    expect(
      tester.getSemantics(find.byType(SelectAllCheckbox)),
      isSemantics(label: 'Select all', isCheckStateMixed: true),
    );

    await pumpBar(tester, allIds: {'a', 'b'}, selectedIds: {'a', 'b'});
    expect(
      tester.getSemantics(find.byType(SelectAllCheckbox)),
      isSemantics(label: 'Deselect all', isChecked: true),
    );

    handle.dispose();
  });

  group('the actions', () {
    Future<void> pumpNarrow(
      WidgetTester tester, {
      required String extra,
      required double textScale,
    }) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          folderTagsProvider.overrideWith((ref) => Stream.value(const <Tag>[])),
        ],
        child: MaterialApp(
          theme: ThemeData(fontFamily: 'Manrope'),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: OutcomeSelectionBar(
              selectedIds: const {'a'},
              allIds: const {'a', 'b'},
              onClear: () {},
              onSelectAll: () {},
              extraActions: [
                // Stands in for the Project action.
                SelectionBarAction(
                    icon: Icons.hiking, label: 'Project', onTap: () {}),
                if (extra == 'Sublist')
                  const SublistBulkAction(selectedIds: {'a'})
                else
                  SelectionBarAction(
                      icon: Icons.near_me_outlined, label: extra, onTap: () {}),
              ],
            ),
          ),
        ),
      ));
      await tester.pump();
    }

    /// Unmounts the bar and lets the database streams close.
    Future<void> unmount(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 1));
    }

    for (final extra in ['Sublist', 'Navigate']) {
      final words = ['Folder', 'Project', 'Labels', 'Status', extra];

      testWidgets('with $extra, five words in full on one line at 320 dp '
          'and 130%', (tester) async {
        await pumpNarrow(tester, extra: extra, textScale: 1.3);

        expect(tester.takeException(), isNull);
        final tops = <double>{};
        for (final word in words) {
          final paragraph =
              tester.renderObject<RenderParagraph>(find.text(word));
          final lines = {
            for (final box in paragraph.getBoxesForSelection(
                TextSelection(baseOffset: 0, extentOffset: word.length)))
              box.top,
          };
          expect(lines, hasLength(1), reason: '$word is on one line');
          expect(paragraph.size.width,
              greaterThanOrEqualTo(
                  paragraph.getMaxIntrinsicWidth(double.infinity).floor()),
              reason: '$word is not cut');
          final rect = tester.getRect(find.text(word));
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(320));
          tops.add(rect.top);

          final action =
              find.ancestor(of: find.text(word), matching: find.byType(InkWell));
          final target = tester.getSize(action.first);
          expect(target.width, greaterThanOrEqualTo(48));
          expect(target.height, greaterThanOrEqualTo(52));
          final glyph = find.descendant(
              of: action.first, matching: find.byType(Icon));
          expect(tester.getRect(glyph).bottom, lessThanOrEqualTo(rect.top),
              reason: '$word stands under its glyph');
        }
        expect(tops, hasLength(1), reason: 'the five share one line');
        await unmount(tester);
      });

      testWidgets('with $extra, the actions wrap at 200% with no overflow',
          (tester) async {
        await pumpNarrow(tester, extra: extra, textScale: 2);

        expect(tester.takeException(), isNull);
        for (final word in words) {
          final rect = tester.getRect(find.text(word));
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(320));
        }
        await unmount(tester);
      });
    }
  });
}
