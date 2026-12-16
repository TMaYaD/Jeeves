/// The single-choice tag picker, driven by a tag type (#402).
///
/// The picker is the Outcome Project row today. It now serves any tag type,
/// so a habit's Area offers the same rows an Outcome's Project does — and
/// only the rows of its own type.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/widgets/project_picker.dart';

final _areaTag = Tag(id: 'area-1', name: 'Health', type: 'area', userId: 'local');
final _projectTag =
    Tag(id: 'proj-1', name: 'Garage', type: 'project', userId: 'local');

/// A tag writer that mints a row without touching a database, so the
/// dialog's own rule is what the test sees.
class _FakeTagNotifier extends TagNotifier {
  _FakeTagNotifier(super.ref);

  @override
  Future<Tag> createTag(String name, String type) async =>
      Tag(id: 'new', name: name, type: type, userId: 'local');
}

void main() {
  testWidgets('a picker set to area lists only area rows and assigns one',
      (tester) async {
    Tag? assigned;
    var cleared = false;

    await tester.pumpWidget(ProviderScope(
      overrides: [
        tagsByTypeProvider.overrideWith((ref, type) => Stream.value(
              type == 'area' ? [_areaTag] : [_projectTag],
            )),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: ProjectPickerWidget(
            tagType: 'area',
            currentTag: null,
            onAssign: (tag) => assigned = tag,
            onClear: () => cleared = true,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // The empty state reads as an Area, not as a project.
    expect(find.text('No Area'), findsOneWidget);
    expect(find.text('No folder'), findsNothing);

    await tester.tap(find.text('No Area'));
    await tester.pumpAndSettle();

    expect(find.text('Select Area'), findsOneWidget);
    expect(find.text('Health'), findsOneWidget);
    // A project is not an Area, so it is not offered.
    expect(find.text('Garage'), findsNothing);

    await tester.tap(find.text('Health'));
    await tester.pumpAndSettle();
    expect(assigned?.id, 'area-1');
    expect(cleared, isFalse);
  });

  testWidgets('a picker set to area offers removing the Area it holds',
      (tester) async {
    var cleared = false;

    await tester.pumpWidget(ProviderScope(
      overrides: [
        tagsByTypeProvider.overrideWith((ref, type) => Stream.value(
              type == 'area' ? [_areaTag] : [_projectTag],
            )),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: ProjectPickerWidget(
            tagType: 'area',
            currentTag: _areaTag,
            onAssign: (_) {},
            onClear: () => cleared = true,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Health'), findsOneWidget);
    await tester.tap(find.text('Health'));
    await tester.pumpAndSettle();

    expect(find.text('Remove Area'), findsOneWidget);
    await tester.tap(find.text('Remove Area'));
    await tester.pumpAndSettle();
    expect(cleared, isTrue);
  });

  group('a name that cannot be created', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    /// The Sublist picker with its dialog open on the create row.
    Future<void> openCreateDialog(WidgetTester tester) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          orderedSublistsProvider.overrideWithValue(const []),
          tagNotifierProvider.overrideWith((ref) => _FakeTagNotifier(ref)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ProjectPickerWidget(
              tagType: 'sublist',
              currentTag: null,
              onAssign: (_) {},
              onClear: () {},
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Someday/Maybe'));
      await tester.pumpAndSettle();
      expect(find.text('Move to Sublist'), findsOneWidget);

      await tester.tap(find.text('New Sublist'));
      await tester.pumpAndSettle();
    }

    testWidgets('a name over the limit is refused before the dialog closes',
        (tester) async {
      await openCreateDialog(tester);

      await tester.enterText(find.byType(TextField), 'x' * 101);
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();

      expect(find.text('A name can be at most 100 characters.'),
          findsOneWidget);
      expect(find.text('Move to Sublist'), findsOneWidget,
          reason: 'the dialog stays open, so the typed name is still there');
      expect(find.text('x' * 101), findsOneWidget);
    });

    testWidgets('the error clears as the user edits the name', (tester) async {
      await openCreateDialog(tester);

      await tester.enterText(find.byType(TextField), 'x' * 101);
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(find.text('A name can be at most 100 characters.'),
          findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Books');
      await tester.pumpAndSettle();

      expect(find.text('A name can be at most 100 characters.'), findsNothing);
    });

    testWidgets('a name of exactly the limit is allowed', (tester) async {
      await openCreateDialog(tester);

      await tester.enterText(find.byType(TextField), 'x' * 100);
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();

      expect(find.text('Move to Sublist'), findsNothing,
          reason: 'the dialog closes on a name the writer accepts');
      expect(find.text('A name can be at most 100 characters.'), findsNothing);
    });
  });
}
