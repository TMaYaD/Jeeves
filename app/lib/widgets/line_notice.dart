/// What a line on an Outcome says about a change, and what can be done about it:
/// in a snack bar, or under the line on a sheet, which would hide one.
library;

import 'package:flutter/material.dart';

typedef LineNotice = ({
  Key key,
  String message,
  String actionLabel,
  VoidCallback onAction,
});

void showNoticeSnackBar(ScaffoldMessengerState messenger, LineNotice notice) {
  if (!messenger.mounted) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      key: notice.key,
      content: Text(notice.message),
      action: SnackBarAction(
          label: notice.actionLabel, onPressed: notice.onAction),
    ));
}

class NoticeUnderLine extends StatelessWidget {
  const NoticeUnderLine(
      {super.key, required this.notice, required this.onAction});

  final LineNotice notice;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Row(
        key: notice.key,
        children: [
          Expanded(
            child: Text(
              notice.message,
              style: const TextStyle(fontSize: 13, color: Color(0xFF6B7280)),
            ),
          ),
          TextButton(onPressed: onAction, child: Text(notice.actionLabel)),
        ],
      ),
    );
  }
}
