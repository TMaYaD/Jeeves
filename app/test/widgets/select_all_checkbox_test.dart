import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/widgets/select_all_checkbox.dart';

void main() {
  var selectAllCalls = 0;
  var deselectAllCalls = 0;

  Future<void> pumpControl(
    WidgetTester tester, {
    required Set<String> visibleIds,
    required Set<String> selectedIds,
    bool canSelectAll = true,
    bool canDeselectAll = true,
  }) async {
    selectAllCalls = 0;
    deselectAllCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SelectAllCheckbox(
            visibleIds: visibleIds,
            selectedIds: selectedIds,
            onSelectAll: canSelectAll ? () => selectAllCalls++ : null,
            onDeselectAll: canDeselectAll ? () => deselectAllCalls++ : null,
          ),
        ),
      ),
    );
  }

  Finder box() => find.byType(Checkbox);

  testWidgets('nothing ticked: an empty box offering to select',
      (tester) async {
    await pumpControl(tester,
        visibleIds: {'a', 'b', 'c'}, selectedIds: <String>{});

    expect(tester.widget<Checkbox>(box()).value, isFalse);
    expect(find.text('Select all'), findsOneWidget);

    await tester.tap(box());
    await tester.pump();
    expect(selectAllCalls, 1);
    expect(deselectAllCalls, 0);
  });

  testWidgets('some ticked: the dash offering to select the rest',
      (tester) async {
    // 'x' is ticked but not on show, so it does not count towards the dash.
    await pumpControl(tester,
        visibleIds: {'a', 'b', 'c'}, selectedIds: {'a', 'x'});

    expect(tester.widget<Checkbox>(box()).value, isNull);
    expect(find.text('Select all'), findsOneWidget);

    await tester.tap(box());
    await tester.pump();
    expect(selectAllCalls, 1);
    expect(deselectAllCalls, 0);
  });

  testWidgets('every visible row ticked: a full box offering to deselect',
      (tester) async {
    await pumpControl(tester,
        visibleIds: {'a', 'b'}, selectedIds: {'a', 'b', 'x'});

    expect(tester.widget<Checkbox>(box()).value, isTrue);
    expect(find.text('Deselect all'), findsOneWidget);

    await tester.tap(box());
    await tester.pump();
    expect(deselectAllCalls, 1);
    expect(selectAllCalls, 0);
  });

  testWidgets('nothing on show: the box is disabled', (tester) async {
    await pumpControl(tester, visibleIds: <String>{}, selectedIds: {'x'});

    expect(tester.widget<Checkbox>(box()).value, isFalse);
    expect(tester.widget<Checkbox>(box()).onChanged, isNull);

    await tester.tap(find.text('Select all'));
    await tester.pump();
    expect(selectAllCalls, 0);
    expect(deselectAllCalls, 0);
  });

  testWidgets('a missing callback disables the box', (tester) async {
    await pumpControl(tester,
        visibleIds: {'a'}, selectedIds: <String>{}, canSelectAll: false);

    expect(tester.widget<Checkbox>(box()).onChanged, isNull);

    await tester.tap(box());
    await tester.pump();
    expect(selectAllCalls, 0);
    expect(deselectAllCalls, 0);
  });

  testWidgets('the label and the state are announced together',
      (tester) async {
    final handle = tester.ensureSemantics();

    await pumpControl(tester,
        visibleIds: {'a', 'b', 'c'}, selectedIds: {'a', 'x'});
    expect(
      tester.getSemantics(find.byType(SelectAllCheckbox)),
      isSemantics(label: 'Select all', isCheckStateMixed: true),
    );

    await pumpControl(tester, visibleIds: {'a', 'b'}, selectedIds: {'a', 'b'});
    expect(
      tester.getSemantics(find.byType(SelectAllCheckbox)),
      isSemantics(label: 'Deselect all', isChecked: true),
    );

    handle.dispose();
  });
}
