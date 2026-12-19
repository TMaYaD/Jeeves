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

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class GuidedQuestionBack {
  Object? _owner;
  bool Function()? _goBack;

  /// Whether the host's footer is hidden.
  ///
  /// The timer takes the whole screen, so the host's footer is hidden while
  /// it runs and comes back the moment it stops. The mounted flow sets this;
  /// a host watches it.
  final ValueNotifier<bool> _hostFooterHidden = ValueNotifier<bool>(false);

  /// The signal the host's footer listens to.
  ValueNotifier<bool> get hostFooterHidden => _hostFooterHidden;

  /// Hides or shows the host's footer.
  ///
  /// The value is set outside the build phase. The host's footer is a
  /// sibling of the flow, so a notification during the build would ask the
  /// footer's own widget to rebuild while the tree is being built, which
  /// Flutter refuses.
  void setHostFooterHidden(bool hidden) {
    if (_hostFooterHidden.value == hidden) return;
    _hostFooterHidden.value = hidden;
  }

  /// Brings the host's footer back when the flow that hid it goes away.
  ///
  /// A flow is usually disposed while the tree is being unmounted, and a
  /// notification then would ask the footer's own widget to rebuild during
  /// the build phase, which Flutter refuses. The clear waits for the
  /// microtask queue, which runs once the frame is done.
  void clearHostFooterHidden() {
    if (!_hostFooterHidden.value) return;
    scheduleMicrotask(() {
      if (_hostFooterHidden.value) _hostFooterHidden.value = false;
    });
  }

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

  /// Whether [owner] is the mounted flow.
  bool isOwner(Object owner) => identical(_owner, owner);

  /// Goes back one question. True when it did; false when no flow is mounted
  /// or it is on its first question, so the host should do its own Back.
  bool tryGoBack() => _goBack?.call() ?? false;
}

final guidedQuestionBackProvider = Provider<GuidedQuestionBack>(
  (ref) => GuidedQuestionBack(),
);
