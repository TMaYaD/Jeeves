import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/models/clarify_layout.dart';

void main() {
  test('round-trips both layouts by name', () {
    for (final layout in ClarifyLayout.values) {
      expect(ClarifyLayout.fromString(layout.name), layout);
    }
  });

  test('falls back to guided for absent or unrecognised values', () {
    expect(ClarifyLayout.fromString(null), ClarifyLayout.guided);
    expect(ClarifyLayout.fromString(''), ClarifyLayout.guided);
    expect(ClarifyLayout.fromString('someFutureLayout'), ClarifyLayout.guided);
  });

  test('wire values are the names the preference is stored under', () {
    expect(kClarifyLayoutPrefKey, 'clarify_layout');
    expect(ClarifyLayout.guided.name, 'guided');
    expect(ClarifyLayout.allOnOneScreen.name, 'allOnOneScreen');
  });
}
