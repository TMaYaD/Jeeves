/// The lines under an Outcome's Project line (issue #1334): what it starts
/// after, which opens the list, and what starts after it, which is read-only.
///
/// Drawn by the Outcome screen and the Daily Planning sheet. A change is said in
/// a snack bar; the sheet covers those, so there the lines say it themselves.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart' show Todo;
import '../providers/projects_provider.dart';
import 'line_notice.dart';
import 'starts_after_picker.dart';

class StartsAfterLines extends ConsumerStatefulWidget {
  const StartsAfterLines({
    super.key,
    required this.outcome,
    this.noticeUnderLine = false,
  });

  final Todo outcome;

  /// For lines on a sheet, which would hide a snack bar: the message and its
  /// action are drawn under them instead. One not acted on when the lines go is
  /// handed to the snack bar of the screen behind.
  final bool noticeUnderLine;

  @override
  ConsumerState<StartsAfterLines> createState() => _StartsAfterLinesState();
}

class _StartsAfterLinesState extends ConsumerState<StartsAfterLines> {
  /// Where the focus returns when the list closes.
  final _focus = FocusNode();

  /// The notice drawn under the lines, and the messenger that gets it if they
  /// go before it is acted on.
  LineNotice? _notice;
  ScaffoldMessengerState? _messenger;

  @override
  void dispose() {
    final notice = _notice;
    final messenger = _messenger;
    if (notice != null && messenger != null) {
      // Not during the build that is removing these lines.
      WidgetsBinding.instance
          .addPostFrameCallback((_) => showNoticeSnackBar(messenger, notice));
    }
    _focus.dispose();
    super.dispose();
  }

  /// Draws [notice] under the lines. False if they have gone.
  bool _showUnderLine(LineNotice notice) {
    if (!mounted) return false;
    _messenger?.hideCurrentSnackBar();
    setState(() => _notice = notice);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final projectId = widget.outcome.projectId;
    if (projectId == null || !ProjectOrder.isOpen(widget.outcome)) {
      return const SizedBox.shrink();
    }
    final order = ref.watch(projectOrderProvider(projectId)).value;
    final id = widget.outcome.id;
    if (order == null || order.member(id) == null) {
      return const SizedBox.shrink();
    }
    final earlier = order.openEarlier(id);
    final later = order.openLater(id);
    final canSay = order.order.startsAfter(id).isNotEmpty ||
        order.open.any((other) => other.id != id);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (canSay)
          InkWell(
            key: const Key('starts_after_line'),
            focusNode: _focus,
            borderRadius: BorderRadius.circular(4),
            onTap: () => _choose(projectId),
            child: _line(
              Icons.start,
              earlier.isEmpty
                  ? 'Starts after nothing'
                  : 'Starts after ${joinTitles([
                          for (final o in earlier) o.title
                        ])}',
            ),
          ),
        if (later.isNotEmpty)
          _line(
            Icons.keyboard_tab,
            '${joinTitles([for (final o in later) o.title])} '
            '${later.length == 1 ? 'starts' : 'start'} after this',
            key: const Key('started_after_line'),
          ),
        if (_notice case final notice?)
          NoticeUnderLine(
            notice: notice,
            onAction: () {
              setState(() => _notice = null);
              notice.onAction();
            },
          ),
      ],
    );
  }

  void _choose(String projectId) {
    final line = context.findRenderObject()! as RenderBox;
    _messenger = ScaffoldMessenger.maybeOf(context);
    unawaited(chooseStartsAfter(
      context,
      ref,
      projectId: projectId,
      outcomeId: widget.outcome.id,
      lineRect: line.localToGlobal(Offset.zero) & line.size,
      lineFocus: _focus,
      showUnderLine: widget.noticeUnderLine ? _showUnderLine : null,
    ));
  }

  Widget _line(IconData icon, String text, {Key? key}) => Padding(
        key: key,
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Icon(icon, size: 18, color: const Color(0xFF6B7280)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                style:
                    const TextStyle(fontSize: 14, color: Color(0xFF1F2937)),
              ),
            ),
          ],
        ),
      );
}
