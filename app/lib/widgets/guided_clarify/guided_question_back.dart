/// How a host's Back reaches the guided flow's questions.
///
/// A clarify step's Back normally means "the previous Capture". With the guided
/// flow mounted, Back first means "the previous question". The mounted flow
/// attaches here; the host asks [GuidedQuestionBack.tryGoBack] first and does
/// what it always did when that answers false.
///
/// A plain object behind a provider, not a notifier: attaching must not
/// rebuild anything, and the flow detaches from `dispose()` where `ref` is
/// unusable.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

class GuidedQuestionBack {
  Object? _owner;
  bool Function()? _goBack;

  /// Registers [goBack] for the mounted flow identified by [owner]. A newer
  /// flow replaces an older one (a host that swaps Captures mounts the next
  /// before the previous detaches).
  void attach(Object owner, bool Function() goBack) {
    _owner = owner;
    _goBack = goBack;
  }

  /// Unregisters [owner]; a no-op when another flow has attached since.
  void detach(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _goBack = null;
  }

  /// Whether a guided flow is mounted.
  bool get isAttached => _goBack != null;

  /// Goes back one question. True when it did; false when no flow is mounted
  /// or it is on its first question, so the host should do its own Back.
  bool tryGoBack() => _goBack?.call() ?? false;
}

final guidedQuestionBackProvider = Provider<GuidedQuestionBack>(
  (ref) => GuidedQuestionBack(),
);
