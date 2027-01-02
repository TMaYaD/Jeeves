/// The ring in front of an Outcome on a Project's pages: solid where it can
/// start, dashed while it waits for another to finish (issue #1334).
library;

import 'dart:math';

import 'package:flutter/material.dart';

class DashedRing extends StatelessWidget {
  const DashedRing({super.key, this.semanticLabel});

  /// What a screen reader hears for the ring.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) => Semantics(
        label: semanticLabel,
        child: const SizedBox.square(
          dimension: 20,
          child: CustomPaint(painter: _DashedRingPainter()),
        ),
      );
}

class _DashedRingPainter extends CustomPainter {
  const _DashedRingPainter();

  @override
  void paint(Canvas canvas, Size size) {
    const dashCount = 8;
    const sweep = 2 * pi / dashCount;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = const Color(0xFF6B7280);
    // The radius of the ring in `Icons.radio_button_checked` at size 20.
    final rect = Rect.fromCircle(center: size.center(Offset.zero), radius: 7.5);
    for (var i = 0; i < dashCount; i++) {
      canvas.drawArc(rect, i * sweep, sweep * 0.55, false, paint);
    }
  }

  @override
  bool shouldRepaint(_DashedRingPainter oldDelegate) => false;
}
