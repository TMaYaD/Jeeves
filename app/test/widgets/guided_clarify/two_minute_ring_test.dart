/// The two-minute ring: the Sprint ring's look, without the Sprint.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/widgets/guided_clarify/two_minute_clock.dart';
import 'package:jeeves/widgets/guided_clarify/two_minute_ring.dart';
import 'package:jeeves/widgets/sprint_ring.dart';

void main() {
  final start = DateTime.utc(2026, 12, 18, 9);

  Future<void> pumpRing(WidgetTester tester, int seconds) async {
    final reading = TwoMinuteClockReading.at(
      start,
      start.add(Duration(seconds: seconds)),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: TwoMinuteRing(reading: reading, size: 120)),
        ),
      ),
    );
  }

  RingPainter painterOf(WidgetTester tester) {
    final paint = tester.widget<CustomPaint>(
      find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is RingPainter,
      ),
    );
    return paint.painter! as RingPainter;
  }

  testWidgets('the countdown starts on a full ring, running anticlockwise',
      (tester) async {
    await pumpRing(tester, 0);
    final painter = painterOf(tester);
    expect(painter.progress, 1.0);
    expect(painter.clockwise, isFalse);
  });

  testWidgets('the countdown empties the ring as it runs', (tester) async {
    await pumpRing(tester, 90);
    final painter = painterOf(tester);
    expect(painter.progress, closeTo(0.25, 0.001));
    expect(painter.clockwise, isFalse);
  });

  testWidgets('the extra minute starts empty and runs clockwise',
      (tester) async {
    await pumpRing(tester, 120);
    final painter = painterOf(tester);
    expect(painter.progress, 0);
    expect(painter.clockwise, isTrue);
  });

  testWidgets('the extra minute fills the ring as it runs', (tester) async {
    await pumpRing(tester, 150);
    final painter = painterOf(tester);
    expect(painter.progress, 0.5);
    expect(painter.clockwise, isTrue);
  });

  testWidgets('the time up is a full ring', (tester) async {
    await pumpRing(tester, 180);
    final painter = painterOf(tester);
    expect(painter.progress, 1.0);
    expect(painter.clockwise, isTrue);
  });

  testWidgets('the ring reads the time left, then the overtime',
      (tester) async {
    await pumpRing(tester, 0);
    expect(find.text('02:00'), findsOneWidget);
    await pumpRing(tester, 30);
    expect(find.text('01:30'), findsOneWidget);
    await pumpRing(tester, 120);
    expect(find.text('00:00'), findsOneWidget);
    await pumpRing(tester, 150);
    expect(find.text('00:30'), findsOneWidget);
    await pumpRing(tester, 180);
    expect(find.text('01:00'), findsOneWidget);
  });

  testWidgets('the ring carries no Sprint number, no skip button and no dots',
      (tester) async {
    await pumpRing(tester, 0);
    expect(find.textContaining('Sprint'), findsNothing);
    expect(find.byType(IconButton), findsNothing);
    expect(find.byKey(const ValueKey('sprint_dot_0')), findsNothing);
  });
}
