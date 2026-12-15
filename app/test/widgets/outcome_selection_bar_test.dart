/// The selection bar's Select all / Deselect all control: the tri-state box
/// that stands where the "Select all" text button used to.
@TestOn('!browser')
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/widgets/outcome_multi_select.dart';
import 'package:jeeves/widgets/select_all_checkbox.dart';

import '../test_helpers.dart';

void main() {
  setUpAll(configureSqliteForTests);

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
        projectTagsProvider.overrideWith((ref) => Stream.value(const <Tag>[])),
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
}
