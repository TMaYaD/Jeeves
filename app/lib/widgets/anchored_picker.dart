/// A picker that opens as a bottom sheet on a phone and, on a wide screen, as
/// a card beside the line that asked for it.
library;

import 'dart:math';

import 'package:flutter/material.dart';

/// From this width the picker opens beside its line.
const double besideLineBreakpoint = 840;

/// The width of the card on a wide screen.
const double besideLineCardWidth = 390;

const double _margin = 16;

/// Room left at the line's end, so what stands there stays in view.
const double _lineEndRoom = 48;

/// Shows the picker [builder] draws and returns what it pops.
///
/// [lineRect] is where the line that asked stands, in global coordinates, and
/// [lineFocus] takes the focus back when the card closes. Without a
/// [lineRect] the card is centred. Esc and a tap outside return null.
Future<T?> showPickerBesideLine<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  Rect? lineRect,
  FocusNode? lineFocus,
}) async {
  if (MediaQuery.sizeOf(context).width < besideLineBreakpoint) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      builder: (context) => Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: builder(context),
      ),
    );
  }

  final picked = await showDialog<T>(
    context: context,
    barrierColor: Colors.transparent,
    useSafeArea: false,
    builder: (context) {
      final media = MediaQuery.of(context);
      return CustomSingleChildLayout(
        delegate: _BesideLine(
          lineRect: lineRect,
          // The screen, less what the system and a keyboard cover.
          covered: EdgeInsets.fromLTRB(
            media.padding.left,
            media.padding.top,
            media.padding.right,
            max(media.padding.bottom, media.viewInsets.bottom),
          ),
        ),
        child: Material(
          key: const Key('picker_card'),
          color: Colors.white,
          elevation: 8,
          borderRadius: BorderRadius.circular(6),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: builder(context),
          ),
        ),
      );
    },
  );
  // A node whose line has gone has no context, and takes no focus.
  if (lineFocus?.context != null) lineFocus!.requestFocus();
  return picked;
}

/// Lays the card over the end of the line, then moves it until the whole card
/// is on screen.
class _BesideLine extends SingleChildLayoutDelegate {
  const _BesideLine({required this.lineRect, required this.covered});

  final Rect? lineRect;
  final EdgeInsets covered;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final width = min(besideLineCardWidth, constraints.maxWidth - 2 * _margin);
    return BoxConstraints(
      minWidth: width,
      maxWidth: width,
      maxHeight:
          max(0, constraints.maxHeight - covered.vertical - 2 * _margin),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final line = lineRect;
    final wanted = line == null
        ? Offset((size.width - childSize.width) / 2,
            (size.height - childSize.height) / 2)
        : Offset(line.right - _lineEndRoom - childSize.width, line.top - 8);
    double within(double value, double low, double high) =>
        max(low, min(value, high));
    return Offset(
      within(wanted.dx, covered.left + _margin,
          size.width - covered.right - _margin - childSize.width),
      within(wanted.dy, covered.top + _margin,
          size.height - covered.bottom - _margin - childSize.height),
    );
  }

  @override
  bool shouldRelayout(_BesideLine old) =>
      old.lineRect != lineRect || old.covered != covered;
}
