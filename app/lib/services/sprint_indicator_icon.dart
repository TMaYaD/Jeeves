/// The indicator's icon for Windows and Linux (issue #1487): the minutes on a
/// coloured square, drawn here so both show the same one.
library;

import 'dart:math' show min;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'sprint_indicator.dart';

const _sprintColour = Color(0xFF2563EB);
const _breakColour = Color(0xFF10B981);
const _overColour = Color(0xFFB45309);

/// The most minutes two digits can say.
const _mostMinutes = 99;

class SprintIndicatorIcon {
  const SprintIndicatorIcon({required this.sizePixels, required this.rgba});

  /// The width and the height.
  final int sizePixels;

  /// Four bytes a pixel, row by row from the top, not premultiplied.
  final Uint8List rgba;
}

Future<SprintIndicatorIcon> drawSprintIndicatorIcon(
  SprintIndicator indicator,
  int sizePixels,
) async {
  final size = sizePixels.toDouble();
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRRect(
    RRect.fromRectAndRadius(
        Rect.fromLTWH(0, 0, size, size), Radius.circular(size * 0.22)),
    Paint()
      ..color = indicator.isOvertime
          ? _overColour
          : indicator.isBreak
              ? _breakColour
              : _sprintColour,
  );

  final minutes = min(indicator.minutes, _mostMinutes);
  final text = TextPainter(
    text: TextSpan(
      text: indicator.isOvertime ? '+$minutes' : '$minutes',
      style: TextStyle(
        fontFamily: 'Manrope',
        fontSize: size * 0.68,
        fontWeight: FontWeight.w700,
        color: const Color(0xFFFFFFFF),
        height: 1,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  // Shrunk to fit, with a little of the square left on each side.
  final scale = min(1.0, size * 0.9 / text.width);
  canvas
    ..translate(size / 2, size / 2)
    ..scale(scale);
  text.paint(canvas, Offset(-text.width / 2, -text.height / 2));
  text.dispose();

  final picture = recorder.endRecording();
  ui.Image? image;
  try {
    image = await picture.toImage(sizePixels, sizePixels);
    final bytes =
        await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    return SprintIndicatorIcon(
      sizePixels: sizePixels,
      rgba:
          bytes!.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
  } finally {
    picture.dispose();
    image?.dispose();
  }
}
