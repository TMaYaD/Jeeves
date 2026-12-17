/// Helpers for driving the clarify card's routing bar in a widget test.
///
/// The card is a long lazy list: the routing bar sits below the fold on the
/// 800x600 test surface, and the list builds only what is near the viewport —
/// so a button that is not built cannot be tapped.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/models/clarify_layout.dart';
import 'package:jeeves/providers/clarify_layout_provider.dart';
import 'package:jeeves/widgets/clarify_card.dart';

/// A [ClarifyLayoutNotifier] that always answers [layout].
class FixedClarifyLayout extends ClarifyLayoutNotifier {
  FixedClarifyLayout(this.layout);

  final ClarifyLayout layout;

  @override
  ClarifyLayout build() => layout;
}

/// Pins the clarify hosts to today's single-screen card, for tests of that
/// card. Spread it into a `ProviderScope` or `ProviderContainer`'s overrides.
final List<Override> pinAllOnOneScreen = [
  clarifyLayoutProvider.overrideWith(
    () => FixedClarifyLayout(ClarifyLayout.allOnOneScreen),
  ),
];

/// The clarify card's own list — the one that scrolls.
///
/// The flow's page view is a scrollable too, and so is every text field
/// inside the card, so "the last scrollable" is a field's, not the list's.
Finder clarifyCardList() => find.descendant(
      of: find.byType(ClarifyCard),
      matching: find.byType(ListView),
    );

/// The [Scrollable] that owns the card's list.
Finder _cardScrollable() => find
    .descendant(of: find.byType(ClarifyCard), matching: find.byType(Scrollable))
    .first;

/// Whether [button] is built and lies wholly inside the card's list.
bool _insideTheList(WidgetTester tester, Finder button) {
  if (button.evaluate().isEmpty) return false;
  final buttonRect = tester.getRect(button);
  final listRect = tester.getRect(clarifyCardList());
  return buttonRect.top >= listRect.top && buttonRect.bottom <= listRect.bottom;
}

/// Scrolls the clarify card's list back to the top, where the Capture's
/// title field is.
///
/// The list builds only what is near the viewport, so a card scrolled down
/// to its routing bar has no title field in the tree at all.
Future<void> scrollClarifyCardToTop(WidgetTester tester) async {
  final position = tester.state<ScrollableState>(_cardScrollable()).position;
  position.jumpTo(position.minScrollExtent);
  await tester.pump();
}

/// Scrolls the clarify card's list until the button labelled [label] is in
/// view, then taps it.
///
/// The list is moved by jumping its scroll position, not by dragging it: a
/// drag that began on one of the card's text fields would move the caret
/// instead of the list, and a drag that began on the routing bar would
/// press a button.
Future<void> tapClarifyCardButton(WidgetTester tester, String label) async {
  final button = find.text(label);
  for (var i = 0; i < 20; i++) {
    if (_insideTheList(tester, button)) break;
    final position = tester.state<ScrollableState>(_cardScrollable()).position;
    final above = button.evaluate().isNotEmpty &&
        tester.getRect(button).top < tester.getRect(clarifyCardList()).top;
    final target = (above ? position.pixels - 200 : position.pixels + 200)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    position.jumpTo(target);
    await tester.pump();
  }
  expect(button, findsOneWidget,
      reason: 'the $label button never came into view');
  await tester.tap(button);
}
