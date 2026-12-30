import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/notification_service.dart';
import '../services/platform_features.dart';

/// Whether the OS currently lets Jeeves show notifications. Read at startup
/// and again on every app resume, because the user can change it in system
/// settings. Starts `true` so nothing flashes before the first read.
final notificationPermissionProvider =
    NotifierProvider<NotificationPermissionNotifier, bool>(
        NotificationPermissionNotifier.new);

class NotificationPermissionNotifier extends Notifier<bool>
    with WidgetsBindingObserver {
  @override
  bool build() {
    WidgetsBinding.instance.addObserver(this);
    ref.onDispose(() => WidgetsBinding.instance.removeObserver(this));
    refresh();
    return true;
  }

  /// The end of the last read asked for, whether it succeeded or not.
  Future<void> _lastRead = Future<void>.value();

  /// Reads run one after another, so an earlier answer arriving late can never
  /// overwrite a later one.
  Future<void> refresh() {
    final read = _lastRead.then((_) async {
      state =
          await ref.read(notificationServiceProvider).areNotificationsAllowed();
    });
    _lastRead = read.then((_) {}, onError: (Object _) {});
    return read;
  }

  /// Asks the OS for the permission, then reads where that leaves it. On a Mac
  /// this completes only once the user has answered the prompt.
  Future<void> ask() async {
    // A read still unanswered must land before the prompt shows: it is the
    // "refused" that makes a grant a change the app can see.
    await _lastRead;
    await ref.read(notificationServiceProvider).requestPermissions();
    await refresh();
  }

  /// The Allow button's ask. Android stops showing its dialog after two
  /// refusals, in which case the answer stays "denied" and the user must use
  /// system settings. A Mac shows its prompt only until the first answer, and
  /// Windows has none, so a refusal there opens those settings.
  Future<void> request() async {
    await ask();
    if (opensSystemNotificationSettings && !state) {
      await ref.read(notificationServiceProvider).openNotificationSettings();
    }
  }

  /// A reminder switch was turned [on] or off. On a Mac, turning one on asks
  /// for the permission it needs; Android asked at startup.
  Future<void> reminderSwitched({required bool on}) async {
    if (on && macNotificationPermissionFlow) await ask();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refresh();
  }
}
