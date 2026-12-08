/// The link a pushed Capture came from, and one tap to open the original
/// (issue #1205).
///
/// Rendered on the Capture in the Inbox, on the clarify card and on the page of
/// every Outcome the Capture was clarified into. Nothing is rendered for a
/// Capture with no link.
///
/// The row owns its own [InkWell]: on the Inbox row the tap opens the link
/// rather than the clarify screen. When nothing on this Device can open the
/// link, or the link breaks the link rules, the reason appears inline under the
/// row — never in a toast or a SnackBar (DESIGN.md: every affordance is
/// inline).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/gtd_database.dart';
import '../../providers/source_link_opener_provider.dart';
import '../../services/source_link_opener.dart';

/// Shown when nothing on this Device can open the link.
const String kSourceLinkNoAppMessage =
    'Nothing on this device can open this link.';

/// Shown when the link breaks the link rules, so Jeeves will not hand it over.
const String kSourceLinkRefusedMessage =
    'Jeeves does not open this kind of link.';

/// The name shown for the app that pushed the Capture.
///
/// The name Android gave the verified package at receipt, else the package
/// itself, else nothing. `sourceAppName` — what the sender typed — is never
/// shown: Android never checked it.
String? captureSenderName(Capture capture) {
  final label = capture.sourcePackageLabel?.trim();
  if (label != null && label.isNotEmpty) return label;
  final package = capture.sourcePackage?.trim();
  if (package != null && package.isNotEmpty) return package;
  return null;
}

class CaptureSourceLink extends ConsumerStatefulWidget {
  const CaptureSourceLink({super.key, required this.capture});

  final Capture capture;

  @override
  ConsumerState<CaptureSourceLink> createState() => _CaptureSourceLinkState();
}

class _CaptureSourceLinkState extends ConsumerState<CaptureSourceLink> {
  String? _message;

  @override
  void didUpdateWidget(CaptureSourceLink oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A reused row must not answer for the Capture it used to show.
    if (oldWidget.capture.id != widget.capture.id) {
      _message = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final link = widget.capture.sourceLink;
    if (link == null) return const SizedBox.shrink();

    final senderName = captureSenderName(widget.capture);
    final firstLine = senderName == null ? 'Original item' : 'From $senderName';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          button: true,
          label: senderName == null
              ? 'Open the original'
              : 'Open the original in $senderName',
          child: InkWell(
            key: const Key('capture_source_link'),
            onTap: _open,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 2, right: 8),
                    child: Icon(
                      Icons.open_in_new,
                      size: 16,
                      color: Color(0xFF9CA3AF),
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          firstLine,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF6B7280),
                          ),
                        ),
                        Text(
                          link,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            color: Color(0xFF2563EB),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_message != null)
          Padding(
            padding: const EdgeInsets.only(left: 24, bottom: 6),
            child: Text(
              _message!,
              key: const Key('capture_source_link_message'),
              style: const TextStyle(fontSize: 13, color: Color(0xFFB45309)),
            ),
          ),
      ],
    );
  }

  Future<void> _open() async {
    final link = widget.capture.sourceLink;
    if (link == null) return;
    final result = await ref.read(sourceLinkOpenerProvider).open(link);
    if (!mounted) return;
    // The message clears on the next tap: each tap answers for itself.
    setState(() {
      _message = switch (result) {
        SourceLinkOpenResult.opened => null,
        SourceLinkOpenResult.noApp => kSourceLinkNoAppMessage,
        SourceLinkOpenResult.refused => kSourceLinkRefusedMessage,
      };
    });
  }
}
