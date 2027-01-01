import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/sprint_indicator.dart';
import 'package:jeeves/services/sprint_indicator_icon.dart';

const _size = 32;

SprintIndicator _indicator({
  bool isBreak = false,
  bool isOvertime = false,
  int minutes = 12,
}) =>
    SprintIndicator(
      isBreak: isBreak,
      isOvertime: isOvertime,
      minutes: minutes,
      shortText: '',
      summary: '',
    );

/// The red, green, blue and alpha of one pixel.
List<int> _pixel(SprintIndicatorIcon icon, int x, int y) {
  final start = (y * icon.sizePixels + x) * 4;
  return icon.rgba.sublist(start, start + 4);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // The test font draws every digit as the same box.
    final font = File('assets/fonts/Manrope-VariableFont_wght.ttf')
        .readAsBytesSync();
    await (FontLoader('Manrope')
          ..addFont(Future.value(ByteData.sublistView(font))))
        .load();
  });

  Future<SprintIndicatorIcon> draw(
          WidgetTester tester, SprintIndicator indicator) async =>
      (await tester
          .runAsync(() => drawSprintIndicatorIcon(indicator, _size)))!;

  testWidgets('holds the RGBA bytes of a square', (tester) async {
    final icon = await draw(tester, _indicator());

    expect(icon.sizePixels, _size);
    expect(icon.rgba, hasLength(_size * _size * 4));
    expect(_pixel(icon, 0, 0)[3], 0, reason: 'the corner is rounded off');
  });

  testWidgets('is blue for a Sprint, green for a Break, amber when over',
      (tester) async {
    for (final (indicator, colour) in [
      (_indicator(), [0x25, 0x63, 0xEB, 0xFF]),
      (_indicator(isBreak: true), [0x10, 0xB9, 0x81, 0xFF]),
      (_indicator(isOvertime: true), [0xB4, 0x53, 0x09, 0xFF]),
      (_indicator(isBreak: true, isOvertime: true), [0xB4, 0x53, 0x09, 0xFF]),
    ]) {
      final icon = await draw(tester, indicator);

      expect(_pixel(icon, _size ~/ 2, 1), colour);
    }
  });

  testWidgets('says the minutes, and no more than 99', (tester) async {
    final twelve = await draw(tester, _indicator(minutes: 12));
    final thirteen = await draw(tester, _indicator(minutes: 13));
    final most = await draw(tester, _indicator(minutes: 99));
    final beyond = await draw(tester, _indicator(minutes: 250));

    expect(twelve.rgba, isNot(thirteen.rgba));
    expect(beyond.rgba, most.rgba);
  });
}
