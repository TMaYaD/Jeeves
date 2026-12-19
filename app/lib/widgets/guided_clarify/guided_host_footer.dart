/// A host's footer, hidden while the guided two-minute timer runs.
///
/// The timer takes the whole screen. A footer under it would invite the user
/// to walk away from the Capture they are doing, so it goes away for as long
/// as the clock runs and comes back the moment it stops.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'guided_question_back.dart';

class GuidedHostFooter extends ConsumerWidget {
  const GuidedHostFooter({super.key, required this.child});

  /// The host's own footer.
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final footerHidden = ref.watch(guidedQuestionBackProvider).hostFooterHidden;
    return ValueListenableBuilder<bool>(
      valueListenable: footerHidden,
      builder: (context, hidden, footer) =>
          hidden ? const SizedBox.shrink() : footer!,
      child: child,
    );
  }
}
