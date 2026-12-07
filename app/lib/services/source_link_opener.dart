/// The port for opening the link a pushed Capture came from (issue #1205).
///
/// One tap on the link leaves Jeeves for the app or page that owns it. The
/// port keeps the OS out of the journeys: they override it with a recording
/// fake.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../capture/source_link_rules.dart';

/// What became of an attempt to open a source link.
enum SourceLinkOpenResult {
  /// Jeeves left for the linked app or page.
  opened,

  /// Nothing on this Device can open the link.
  noApp,

  /// The link breaks the link rules, so Jeeves will not hand it to anything.
  refused,
}

/// Opens the link a Capture came from.
abstract class SourceLinkOpener {
  Future<SourceLinkOpenResult> open(String link);
}

/// Opens the link through the platform.
///
/// The link rules run here, on every platform, before any platform call: a
/// link also reaches a Device by sync, export/import and the vault, none of
/// which pass the Android-side check a push gets. The Android channel runs the
/// same rules again in Kotlin, from the same vectors.
class PlatformSourceLinkOpener implements SourceLinkOpener {
  const PlatformSourceLinkOpener();

  static const _channel = MethodChannel('jeeves/source_link');

  @override
  Future<SourceLinkOpenResult> open(String link) async {
    if (sourceLinkRefusal(link) != null) {
      return SourceLinkOpenResult.refused;
    }
    try {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        final answer = await _channel.invokeMethod<String>(
          'openSourceLink',
          {'link': link},
        );
        return switch (answer) {
          'opened' => SourceLinkOpenResult.opened,
          'refused' => SourceLinkOpenResult.refused,
          _ => SourceLinkOpenResult.noApp,
        };
      }
      final opened = await launchUrl(
        Uri.parse(link),
        mode: LaunchMode.externalApplication,
      );
      return opened
          ? SourceLinkOpenResult.opened
          : SourceLinkOpenResult.noApp;
    } on PlatformException {
      return SourceLinkOpenResult.noApp;
    }
  }
}
