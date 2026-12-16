/// The Sublist chooser sheet (issue #1305).
///
/// The sheet hands back a choice and writes nothing but the Sublist it makes.
/// Two things it must not do: pop the route beneath it when it is dismissed
/// while a Sublist is being written, and hide the name field and the Create
/// button behind the keyboard.
@TestOn('!browser')
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/sublist_choice.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:jeeves/widgets/sublist_chooser_sheet.dart';

/// A tag writer that waits on a gate, so the test can hold a Sublist
/// creation open while it dismisses the sheet.
class _GatedTagNotifier extends TagNotifier {
  _GatedTagNotifier(super.ref, this.gate);

  final Completer<void> gate;

  @override
  Future<Tag> createTag(String name, String type) async {
    await gate.future;
    return Tag(id: 'books', name: name, type: type, userId: 'local');
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  /// The sheet, opened over a host route that waits for its answer.
  Future<void> openSheet(
    WidgetTester tester, {
    TagNotifier Function(Ref ref)? notifier,
    void Function(SublistChoice? choice)? onAnswer,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          orderedSublistsProvider.overrideWithValue(const []),
          if (notifier != null)
            tagNotifierProvider.overrideWith((ref) => notifier(ref)),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () async {
                    final choice = await showSublistChooser(
                      context,
                      sublists: const [],
                    );
                    onAnswer?.call(choice);
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Move to Sublist'), findsOneWidget);
  }

  group('the chooser', () {
    testWidgets('the default list is the choice with no Sublist',
        (tester) async {
      SublistChoice? answer;
      await openSheet(tester, onAnswer: (choice) => answer = choice);

      expect(find.text('Someday/Maybe'), findsOneWidget);
      expect(find.text('New Sublist…'), findsOneWidget);

      await tester.tap(find.byKey(const Key('sublist_chooser_default')));
      await tester.pumpAndSettle();

      expect(answer, isNotNull);
      expect(answer!.sublistTagId, isNull,
          reason: 'the default list is the choice with no Sublist');
    });

    testWidgets('a Sublist made while the sheet is dismissed does not pop the '
        'route beneath', (tester) async {
      final gate = Completer<void>();
      SublistChoice? answer;

      await openSheet(
        tester,
        notifier: (ref) => _GatedTagNotifier(ref, gate),
        onAnswer: (choice) => answer = choice,
      );

      await tester.tap(find.byKey(const Key('sublist_chooser_new')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('sublist_chooser_name_field')),
        'Books',
      );
      await tester.tap(find.byKey(const Key('sublist_chooser_create')));
      await tester.pump();

      // The user swipes the sheet away while the Sublist is being written.
      await tester.tapAt(const Offset(20, 20));
      await tester.pump();

      // The write lands now, with the sheet on its way out.
      gate.complete();
      await tester.pump();
      await tester.pumpAndSettle();

      expect(answer, isNull, reason: 'a dismissed sheet answers nothing');
      expect(find.text('open'), findsOneWidget,
          reason: 'the write that settled after the dismissal does not pop '
              'the route beneath the sheet');
      expect(find.text('Could not create the Sublist.'), findsNothing,
          reason: 'the Sublist was made; nothing failed');
    });

    testWidgets('the name field and the Create button stay above the keyboard',
        (tester) async {
      await openSheet(tester);
      await tester.tap(find.byKey(const Key('sublist_chooser_new')));
      await tester.pumpAndSettle();

      // The keyboard is up: 300 physical pixels of it, which is 100 logical
      // ones at this view's device pixel ratio.
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();

      final create = find.byKey(const Key('sublist_chooser_create'));
      expect(create, findsOneWidget);

      // The Create button is above the keyboard's top edge.
      final screenHeight =
          tester.view.physicalSize.height / tester.view.devicePixelRatio;
      final keyboardTop =
          screenHeight - 300 / tester.view.devicePixelRatio;
      expect(tester.getBottomLeft(create).dy, lessThan(keyboardTop));

      // The sheet's own bottom padding carries the inset, so the content
      // sits above it rather than under it.
      final padding = tester.widget<Padding>(
        find
            .descendant(
              of: find.byType(SingleChildScrollView),
              matching: find.byType(Padding),
            )
            .first,
      );
      final insets = padding.padding as EdgeInsets;
      expect(insets.bottom, 20 + 300 / tester.view.devicePixelRatio);
    });
  });
}
