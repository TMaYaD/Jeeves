import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/due_date_notifications.dart';
import '../services/follow_up_notifications.dart';
import '../services/habit_notifications.dart';
import '../services/nudge_notification_scheduler.dart';
import '../services/platform_features.dart';
import 'notification_permission_provider.dart';
import 'sprint_timer_provider.dart';

/// The Mac's side of the permission to notify. Does nothing anywhere else. Read
/// once from the app root.
///
/// It asks after the first frame, because macOS answers only when the user
/// does. macOS keeps nothing scheduled before it was allowed to notify, and the
/// app need not lose or regain focus while the user answers, so when the
/// permission arrives every reminder is set again here, and so is the end alert
/// of the Sprint or Break in progress.
final macNotificationPermissionHostProvider = Provider<void>((ref) {
  if (!macNotificationPermissionFlow) return;

  ref.listen(notificationPermissionProvider, (wasAllowed, allowed) {
    if (wasAllowed != false || !allowed) return;
    unawaited(ref.read(dueDateNotificationReconcilerProvider)?.onResumed());
    unawaited(ref.read(followUpNotificationReconcilerProvider)?.onResumed());
    unawaited(ref.read(habitNotificationReconcilerProvider)?.onResumed());
    ref.read(nudgeNotificationResumeTickProvider.notifier).bump();
    unawaited(ref.read(sprintTimerProvider.notifier).setEndAlertAgain());
  });

  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!ref.mounted) return;
    unawaited(ref.read(notificationPermissionProvider.notifier).ask());
  });
});
