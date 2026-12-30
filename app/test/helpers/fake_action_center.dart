/// Windows' toast store, as the plugin reports it (issue #1474).
///
/// It stands where the plugin's native library does and keeps its faults:
/// scheduled and shown toasts come back as ids alone; a press carries one
/// text, reported as both payload and action id, and as an action even for a
/// click on the toast; the press that started the app arrives through the
/// callback and again as launch details; and every call fails before a
/// successful start, a past time too.
library;

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' show TZDateTime;

typedef FakeToast = ({
  String? title,
  String? body,
  String? payload,
  WindowsNotificationDetails? details,
  TZDateTime scheduledDate,
});

class FakeActionCenter extends FlutterLocalNotificationsWindows {
  /// The plugin reports that it could not start.
  bool startFails = false;

  /// The plugin throws while starting.
  bool startThrows = false;

  /// The text of the press that started the app, or null when none did.
  String? launchPress;

  /// Toasts waiting for their time, by id.
  final scheduled = <int, FakeToast>{};

  /// Toasts that have been shown and are still there, by id.
  final shown = <int, FakeToast>{};

  /// Listing the scheduled toasts fails once.
  bool failNextListing = false;

  /// Removing a toast does nothing and reports nothing, as when Windows fails
  /// the removal the plugin queued.
  bool removalFails = false;

  /// How often a toast was asked to be shown at once.
  int showCount = 0;

  /// What each start was given.
  final starts = <WindowsInitializationSettings>[];

  DidReceiveNotificationResponseCallback? _onPress;
  bool _ready = false;

  /// Run once while the app is still starting the plugin, after the launch
  /// press.
  void Function()? duringStart;

  @override
  Future<bool> initialize({
    required WindowsInitializationSettings settings,
    DidReceiveNotificationResponseCallback? onDidReceiveNotificationResponse,
  }) async {
    starts.add(settings);
    _ready = false;
    if (startThrows) throw StateError('the toast platform did not start');
    if (startFails) return false;
    _ready = true;
    _onPress = onDidReceiveNotificationResponse;
    final launch = launchPress;
    if (launch != null) press(launch);
    duringStart?.call();
    duringStart = null;
    return true;
  }

  static NotificationResponse _response(String text) => NotificationResponse(
        notificationResponseType:
            NotificationResponseType.selectedNotificationAction,
        payload: text,
        actionId: text,
      );

  /// Windows handing the app the text of whatever was pressed.
  void press(String text) => _onPress?.call(_response(text));

  FakeToast _toast(int id) => shown[id] ?? scheduled[id]!;

  /// A click on the toast itself.
  void click(int id) => press(_toast(id).payload ?? '');

  /// A press of the button labelled [label].
  void pressButton(int id, String label) => press(buttonText(id, label));

  String buttonText(int id, String label) => _toast(id)
      .details!
      .actions
      .firstWhere((action) => action.content == label)
      .arguments;

  List<String> buttonLabels(int id) => [
        for (final action in _toast(id).details?.actions ?? <WindowsAction>[])
          action.content,
      ];

  /// The time of a scheduled toast arrives.
  void deliver(int id) => shown[id] = scheduled.remove(id)!;

  void _requireReady() {
    if (!_ready) {
      throw StateError(
          'Flutter Local Notifications must be initialized before use');
    }
  }

  @override
  Future<NotificationAppLaunchDetails?>
      getNotificationAppLaunchDetails() async {
    _requireReady();
    final launch = launchPress;
    if (launch == null) return null;
    return NotificationAppLaunchDetails(true,
        notificationResponse: _response(launch));
  }

  @override
  Future<void> zonedSchedule({
    required int id,
    String? title,
    String? body,
    required TZDateTime scheduledDate,
    String? payload,
    DateTimeComponents? matchDateTimeComponents,
    WindowsNotificationDetails? notificationDetails,
  }) async {
    _requireReady();
    if (scheduledDate.isBefore(DateTime.now())) {
      throw ArgumentError('cannot schedule notifications in the past');
    }
    scheduled[id] = (
      title: title,
      body: body,
      payload: payload,
      details: notificationDetails,
      scheduledDate: scheduledDate,
    );
  }

  @override
  Future<void> show({
    required int id,
    String? title,
    String? body,
    String? payload,
    WindowsNotificationDetails? notificationDetails,
  }) async {
    _requireReady();
    showCount++;
  }

  @override
  Future<void> cancel({required int id}) async {
    _requireReady();
    if (removalFails) return;
    scheduled.remove(id);
    // Without package identity, a shown toast is removed by its group.
    if (starts.last.groupName != null) shown.remove(id);
  }

  @override
  Future<void> cancelAll() async {
    _requireReady();
    if (removalFails) return;
    scheduled.clear();
    shown.clear();
  }

  @override
  Future<List<PendingNotificationRequest>> pendingNotificationRequests() async {
    _requireReady();
    if (failNextListing) {
      failNextListing = false;
      throw StateError('the toasts could not be listed');
    }
    return [
      for (final id in scheduled.keys)
        PendingNotificationRequest(id, null, null, null),
    ];
  }

  @override
  Future<List<ActiveNotification>> getActiveNotifications() async {
    _requireReady();
    return [for (final id in shown.keys) ActiveNotification(id: id)];
  }

  @override
  void dispose() => _ready = false;
}
