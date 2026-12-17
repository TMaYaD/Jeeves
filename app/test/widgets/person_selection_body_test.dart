/// [PersonSelectionBody] on its own: the people list the guided clarify flow
/// hosts without a sheet. The selection belongs to the host.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart' show Tag;
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/widgets/person_tag_picker.dart';

Tag _person(String id, String name) =>
    Tag(id: id, name: name, type: 'person', userId: 'local');

void main() {
  Future<List<Set<String>>> pump(
    WidgetTester tester, {
    Set<String> selected = const {},
    String? searchHint,
  }) async {
    final changes = <Set<String>>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          personTagsProvider.overrideWith(
            (ref) => Stream.value([_person('p1', 'Sam'), _person('p2', 'Alex')]),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: PersonSelectionBody(
              selected: selected,
              onChanged: changes.add,
              searchHint: searchHint ?? 'Search people…',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return changes;
  }

  testWidgets('lists the people and reports a ticked person', (tester) async {
    final changes = await pump(tester);
    expect(find.text('Sam'), findsOneWidget);
    expect(find.text('Alex'), findsOneWidget);
    await tester.tap(find.text('Sam'));
    expect(changes.single, {'p1'});
  });

  testWidgets('a selected person is ticked and unticking reports it',
      (tester) async {
    final changes = await pump(tester, selected: {'p1'});
    final tile = tester.widget<CheckboxListTile>(
      find.widgetWithText(CheckboxListTile, 'Sam'),
    );
    expect(tile.value, isTrue);
    await tester.tap(find.text('Sam'));
    expect(changes.single, isEmpty);
  });

  testWidgets('the search hint is configurable', (tester) async {
    await pump(tester, searchHint: 'Search or add a person');
    expect(find.text('Search or add a person'), findsOneWidget);
  });

  testWidgets('a search that matches nobody offers to add the name',
      (tester) async {
    await pump(tester);
    await tester.enterText(find.byType(TextField).first, 'Zed');
    await tester.pump();
    expect(find.text('No match for "Zed"'), findsOneWidget);
    expect(find.text('Add "Zed"'), findsOneWidget);
  });
}
