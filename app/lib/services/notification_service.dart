// Notification service — local and push notifications.
//
// - Local notifications: flutter_local_notifications (time-based reminders)
// - Push notifications: Firebase Cloud Messaging (cross-platform)
//
// Platform-specific deep OS integration (Siri, Android App Actions) is
// handled via platform channels in android/ and ios/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../models/ritual.dart';
import 'due_date_notifications.dart'
    show
        OutcomeNotificationsOnDevice,
        fireAtMillisFromNotificationPayload,
        outcomeIdFromNotificationPayload;
import 'follow_up_notifications.dart'
    show
        followUpFireAtMillisFromNotificationPayload,
        followUpOutcomeIdFromNotificationPayload;
import 'habit_notifications.dart'
    show
        HabitNotificationAction,
        HabitNotificationsOnDevice,
        kHabitNotificationPayloadPrefix;
import 'linux_notification_client.dart';
import 'linux_shell.dart';
import 'platform_features.dart';
import 'running_app_notification_schedule.dart';
import 'windows_shell.dart';
import 'windows_toasts.dart';

// Stable notification IDs.
const _kFocusSessionPlanningNotificationId = 0;
const _kFocusSessionPlanningSnoozeNotificationId = 1;
const _kSprintEndNotificationId = 2;
const _kBreakEndNotificationId = 3;
const _kShutdownNotificationId = 4;
const _kShutdownSnoozeNotificationId = 5;
const _kPeriodicReviewNotificationId = 6;
const _kPeriodicReviewSnoozeNotificationId = 7;

// Action identifiers sent back via onDidReceiveNotificationResponse.
const kNotificationActionOpen = 'open';
const kNotificationActionSnooze = 'snooze_default';
const kNotificationActionSkip = 'skip_today';
const kShutdownNotificationActionOpen = 'shutdown_open';
const kShutdownNotificationActionSnooze = 'shutdown_snooze';
const kShutdownNotificationActionSkip = 'shutdown_skip_today';
const kPeriodicReviewActionOpen = 'periodic_review_open';
const kPeriodicReviewActionSnooze = 'periodic_review_snooze';
const kPeriodicReviewActionSkip = 'periodic_review_skip_today';

/// The action id of a Habit's "Check in" button, and the iOS category that
/// carries it.
const kNotificationActionHabitCheckIn = 'habit_check_in';

/// The action id of a Habit's "Start Focus" button, and the iOS category that
/// carries it.
const kNotificationActionHabitStartFocus = 'habit_start_focus';

/// The button a habit notification carries.
///
/// The action id is what the OS hands back when the button is tapped, so the
/// notification's handler reads it to know which button was pressed.
typedef HabitNotificationButton = ({
  String actionId,
  String label,
  bool showsUserInterface,
});

/// The button a habit notification with [action] carries, or null when it
/// carries none.
///
/// The iOS category is named after the button, as the Check in category is:
/// iOS shows an action button only for a registered category.
HabitNotificationButton? habitNotificationButton(HabitNotificationAction action) =>
    switch (action) {
      HabitNotificationAction.checkIn => const (
          actionId: kNotificationActionHabitCheckIn,
          label: 'Check in',
          // The Check-in is recorded in the shade; the app does not open.
          showsUserInterface: false,
        ),
      HabitNotificationAction.startFocus => const (
          actionId: kNotificationActionHabitStartFocus,
          label: 'Start Focus',
          // Focus Mode needs the app: the tap opens it.
          showsUserInterface: true,
        ),
      HabitNotificationAction.none => null,
    };

const _kFocusId = 1001;
const _kDueDateChannelId = 'due_dates';
const _kFollowUpChannelId = 'follow_ups';
const _kHabitChannelId = 'habit_notifications';

class NotificationService {
  NotificationService._();

  /// Creates a bare instance with no plugin initialised — for use in tests
  /// where platform channels are not available.
  @visibleForTesting
  NotificationService.forTesting();

  static final NotificationService instance = NotificationService._();

  final _plugin = FlutterLocalNotificationsPlugin();

  /// What Jeeves' Windows toasts are for, which Windows does not report.
  final _toastPayloads = WindowsToastPayloadRecord();

  /// Whether the Windows plugin started. Every call to it throws otherwise.
  bool _toastsAvailable = false;

  /// Ends when the latest change to the Windows toasts has; null when none is
  /// under way. See [_changeToasts].
  Future<void>? _toastChange;

  /// The reminders Jeeves holds itself on Linux, and the desktop it shows them
  /// on. Null until [initialize] has started them, and elsewhere.
  ({
    LinuxNotificationClient client,
    RunningAppNotificationSchedule schedule
  })? _linux;
  void Function(NotificationResponse)? _onLinuxResponse;

  /// What the desktop gave with the last click, until it is used.
  String? _linuxActivationToken;
  String? _linuxBusAddress;
  DateTime Function()? _linuxNow;

  /// Gives Linux the bus to use and the clock to read, and drops what it holds.
  /// [initialize] starts it again.
  @visibleForTesting
  Future<void> configureLinux({
    String? busAddress,
    DateTime Function()? now,
  }) async {
    final linux = _linux;
    _linux = null;
    _linuxActivationToken = null;
    _linuxBusAddress = busAddress;
    _linuxNow = now;
    linux?.schedule.dispose();
    await linux?.client.close();
  }

  /// Registers the plugin's callbacks.
  ///
  /// [onNotificationResponse] is the foreground callback. It runs on the main
  /// isolate, so it may be a closure that captures what it needs.
  ///
  /// [onBackgroundNotificationResponse] is the background callback. The plugin
  /// starts a separate Flutter engine for it and calls it through a callback
  /// handle, and **only a top-level or static function has one**: a closure
  /// that captures anything has no handle, and the plugin asserts on it in
  /// debug and dereferences a null handle in release, so the app never starts.
  /// The function the app registers is
  /// `notification_background_entry_point.dart`'s.
  static Future<void> initialize({
    void Function(NotificationResponse)? onNotificationResponse,
    void Function(NotificationResponse)? onBackgroundNotificationResponse,
  }) async {
    tz_data.initializeTimeZones();
    // flutter_timezone 5.x returns TimezoneInfo; .identifier gives the IANA string.
    final tzInfo = await FlutterTimezone.getLocalTimezone();
    _useTimezone(tzInfo.identifier);

    if (windowsToastNotifications) {
      await instance._startWindowsToasts(onNotificationResponse);
      return;
    }
    if (linuxDesktopNotifications) {
      await instance._startLinux(onNotificationResponse);
      return;
    }

    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    // iOS and macOS read the same settings. None of them asks for permission:
    // that is [requestPermissions]' to do.
    final darwin = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
      notificationCategories: [
        DarwinNotificationCategory(
          'daily_planning',
          actions: [
            DarwinNotificationAction.plain(
              kNotificationActionOpen,
              'Open',
              options: {DarwinNotificationActionOption.foreground},
            ),
            DarwinNotificationAction.plain(kNotificationActionSnooze, 'Snooze'),
            DarwinNotificationAction.plain(
                kNotificationActionSkip, 'Skip today'),
          ],
        ),
        DarwinNotificationCategory(
          'evening_shutdown',
          actions: [
            DarwinNotificationAction.plain(
              kShutdownNotificationActionOpen,
              'Open',
              options: {DarwinNotificationActionOption.foreground},
            ),
            DarwinNotificationAction.plain(
                kShutdownNotificationActionSnooze, 'Snooze'),
            DarwinNotificationAction.plain(
                kShutdownNotificationActionSkip, 'Skip today'),
          ],
        ),
        DarwinNotificationCategory(
          'periodic_review',
          actions: [
            DarwinNotificationAction.plain(
              kPeriodicReviewActionOpen,
              'Start Review',
              options: {DarwinNotificationActionOption.foreground},
            ),
            DarwinNotificationAction.plain(
                kPeriodicReviewActionSnooze, 'Snooze'),
            DarwinNotificationAction.plain(
                kPeriodicReviewActionSkip, 'Skip this week'),
          ],
        ),
        // The "Check in" button of a Habit's notification. iOS shows an
        // action button only for a registered category, so a habit
        // notification without this entry carries no button at all.
        DarwinNotificationCategory(
          kNotificationActionHabitCheckIn,
          actions: [
            // Plain: the Check in runs without opening the app.
            DarwinNotificationAction.plain(
                kNotificationActionHabitCheckIn, 'Check in'),
          ],
        ),
        // The "Start Focus" button of a Habit's notification. Focus Mode
        // needs the app, so the action is a foreground one.
        DarwinNotificationCategory(
          kNotificationActionHabitStartFocus,
          actions: [
            DarwinNotificationAction.plain(
              kNotificationActionHabitStartFocus,
              'Start Focus',
              options: {DarwinNotificationActionOption.foreground},
            ),
          ],
        ),
      ],
    );
    await instance._plugin.initialize(
      settings: InitializationSettings(
          android: android, iOS: darwin, macOS: darwin),
      onDidReceiveNotificationResponse: onNotificationResponse,
      onDidReceiveBackgroundNotificationResponse: onBackgroundNotificationResponse,
    );
  }

  /// Makes [identifier] the zone of `tz.local`. Returns false, keeping the
  /// current zone, for one the database does not know: Windows has zones that
  /// are reported as `Etc/Unknown`.
  static bool _useTimezone(String identifier) {
    try {
      tz.setLocalLocation(tz.getLocation(identifier));
      return true;
    } on tz.LocationNotFoundException catch (error) {
      debugPrint('Unknown time zone "$identifier": $error');
      return false;
    }
  }

  /// Starts the Windows plugin. It has no background callback: a press on a
  /// closed app starts it and arrives here.
  ///
  /// A press that arrives while this is still running is held, and passed on
  /// when it is done: its handler may set a toast, which must not happen
  /// part-way through starting.
  Future<void> _startWindowsToasts(
    void Function(NotificationResponse)? onNotificationResponse,
  ) async {
    _toastsAvailable = false;
    await _toastPayloads.load();

    final held = <NotificationResponse>[];
    var starting = true;
    void receive(NotificationResponse response) {
      final decoded = decodeWindowsToastResponse(response);
      if (starting) {
        held.add(decoded);
      } else {
        onNotificationResponse?.call(decoded);
      }
    }

    try {
      _toastsAvailable = await _plugin.initialize(
            settings:
                InitializationSettings(windows: windowsToastSettings()),
            onDidReceiveNotificationResponse: receive,
          ) ??
          false;
      if (_toastsAvailable) {
        await registerWindowsToasts(kWindowsToastAppUserModelId);
        await _discardUnrecognisedToasts();
      } else {
        debugPrint('Windows notifications did not start');
      }
    } catch (error) {
      // Jeeves works without its reminders; it must not fail to start.
      debugPrint('Windows notifications failed to start: $error');
    } finally {
      starting = false;
      for (final response in held) {
        onNotificationResponse?.call(response);
      }
    }
  }

  /// Cancels every toast Jeeves no longer knows the purpose of, so none is left
  /// that it could never take back, and forgets those Windows no longer holds.
  /// The app sets the reminders it wants again.
  ///
  /// Only at start-up: later, a toast being scheduled at that moment would lose
  /// its record.
  Future<void> _discardUnrecognisedToasts() async {
    final ids = await _heldToastIds();
    for (final id in ids) {
      if (_toastPayloads.payloadOf(id) == null) await _plugin.cancel(id: id);
    }
    await _toastPayloads.keepOnly(ids);
  }

  /// The ids of the toasts Windows holds, scheduled or shown.
  ///
  /// The plugin queues a removal, reports nothing and swallows its failure.
  /// This list is answered after it, so a record is forgotten only once its
  /// toast is no longer here.
  Future<Set<int>> _heldToastIds() async => {
        for (final request in await _plugin.pendingNotificationRequests())
          request.id,
        for (final shown in await _plugin.getActiveNotifications()) ?shown.id,
      };

  /// Starts Jeeves' own notifications on Linux, without the plugin: it has no
  /// background callback there, so every click arrives at
  /// [onNotificationResponse].
  Future<void> _startLinux(
    void Function(NotificationResponse)? onNotificationResponse,
  ) async {
    _onLinuxResponse = onNotificationResponse;
    if (_linux != null) return;
    final client = LinuxNotificationClient(address: _linuxBusAddress);
    final schedule = RunningAppNotificationSchedule(
      show: client.show,
      withdraw: client.withdraw,
      now: _linuxNow,
    );
    await client.start(_receiveLinuxClick, onClosed: schedule.closed);
    await schedule.restore();
    _linux = (client: client, schedule: schedule);
  }

  void _receiveLinuxClick(
    int id,
    String? actionId,
    String? payload,
    String? activationToken,
  ) {
    _linuxActivationToken = activationToken;
    _onLinuxResponse?.call(NotificationResponse(
      notificationResponseType: actionId == null
          ? NotificationResponseType.selectedNotification
          : NotificationResponseType.selectedNotificationAction,
      id: id,
      actionId: actionId,
      payload: payload,
    ));
  }

  // ---------------------------------------------------------------------------
  // The plugin's calls. On Windows they go through the record of payloads,
  // which the plugin does not report back there; on Linux Jeeves' own schedule
  // answers them.
  // ---------------------------------------------------------------------------

  Future<void> _schedule({
    required int id,
    required String title,
    required String body,
    required String? payload,
    required tz.TZDateTime scheduledDate,
    required NotificationDetails details,
    required AndroidScheduleMode androidScheduleMode,
    String? linuxSoundName,
  }) async {
    if (linuxDesktopNotifications) {
      await _linux?.schedule.schedule(HeldNotification(
        id: id,
        title: title,
        body: body,
        payload: payload,
        fireAt: DateTime.fromMicrosecondsSinceEpoch(
            scheduledDate.microsecondsSinceEpoch),
        // The buttons are Android's.
        buttons: [
          for (final action
              in details.android?.actions ?? const <AndroidNotificationAction>[])
            (actionId: action.id, label: action.title),
        ],
        soundName: linuxSoundName,
      ));
      return;
    }
    Future<void> schedule() => _plugin.zonedSchedule(
          id: id,
          title: title,
          body: body,
          payload: payload,
          scheduledDate: scheduledDate,
          notificationDetails: details,
          androidScheduleMode: androidScheduleMode,
        );
    if (!windowsToastNotifications) return schedule();
    await _changeToasts(() async {
      final previous = _toastPayloads.payloadOf(id);
      // Recorded first: a toast is never held without its record.
      await _toastPayloads.put(id, payload);
      try {
        await schedule();
      } catch (_) {
        await _toastPayloads.put(id, previous);
        rethrow;
      }
    });
  }

  /// Runs [change], a change to a Windows toast and its record, after those
  /// asked for before it have finished. One that overlapped another could leave
  /// a toast without its record, or with an older one.
  Future<void> _changeToasts(Future<void> Function() change) async {
    final before = _toastChange;
    final done = Completer<void>();
    _toastChange = done.future;
    try {
      if (before != null) await before;
      await change();
    } finally {
      done.complete();
      if (identical(_toastChange, done.future)) _toastChange = null;
    }
  }

  Future<void> _cancel(int id) async {
    if (linuxDesktopNotifications) {
      await _linux?.schedule.cancel(id);
      return;
    }
    if (!windowsToastNotifications) return _plugin.cancel(id: id);
    if (!_toastsAvailable) return;
    await _changeToasts(() async {
      await _plugin.cancel(id: id);
      if (!(await _heldToastIds()).contains(id)) {
        await _toastPayloads.remove(id);
      }
    });
  }

  Future<List<PendingNotificationRequest>> _pendingRequests() async {
    if (linuxDesktopNotifications) {
      return [
        for (final held
            in _linux?.schedule.pending ?? const <HeldNotification>[])
          PendingNotificationRequest(
              held.id, held.title, held.body, held.payload),
      ];
    }
    if (!windowsToastNotifications) return _plugin.pendingNotificationRequests();
    if (!_toastsAvailable) return const [];
    return [
      for (final request in await _plugin.pendingNotificationRequests())
        PendingNotificationRequest(
            request.id, null, null, _toastPayloads.payloadOf(request.id)),
    ];
  }

  Future<List<ActiveNotification>> _activeNotifications() async {
    if (linuxDesktopNotifications) {
      return [
        for (final held in _linux?.schedule.shown ?? const <HeldNotification>[])
          ActiveNotification(id: held.id, payload: held.payload),
      ];
    }
    if (!windowsToastNotifications) return _plugin.getActiveNotifications();
    if (!_toastsAvailable) return const [];
    return [
      for (final shown in await _plugin.getActiveNotifications())
        if (shown.id case final id?)
          ActiveNotification(id: id, payload: _toastPayloads.payloadOf(id)),
    ];
  }

  /// Whether the OS currently lets Jeeves show notifications. Unlike
  /// [requestPermissions] this never prompts, so it can be re-read on resume
  /// after the user changes the setting in system settings.
  Future<bool> areNotificationsAllowed() async {
    if (!localNotificationsSupported) return false;
    if (windowsToastNotifications) {
      return windowsNotificationsAllowed(kWindowsToastAppUserModelId);
    }
    // Linux has no common way to ask, so Jeeves never says they are off.
    if (linuxDesktopNotifications) return true;
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (android != null) {
      return await android.areNotificationsEnabled() ?? false;
    }
    final iOS = _plugin.resolvePlatformSpecificImplementation<
        IOSFlutterLocalNotificationsPlugin>();
    if (iOS != null) {
      return (await iOS.checkPermissions())?.isEnabled ?? false;
    }
    final macOS = _plugin.resolvePlatformSpecificImplementation<
        MacOSFlutterLocalNotificationsPlugin>();
    if (macOS != null) {
      return (await macOS.checkPermissions())?.isEnabled ?? false;
    }
    return false;
  }

  Future<bool> requestPermissions() async {
    if (!localNotificationsSupported) return false;
    final android = instance._plugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    final iOS = instance._plugin
        .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin>();
    final macOS = instance._plugin
        .resolvePlatformSpecificImplementation<
            MacOSFlutterLocalNotificationsPlugin>();
    final androidGranted = await android?.requestNotificationsPermission() ?? false;
    final iosGranted = await iOS?.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        ) ??
        false;
    final macOSGranted = await macOS?.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        ) ??
        false;
    return androidGranted || iosGranted || macOSGranted;
  }

  /// Opens the system's notification settings, which is where a Mac or Windows
  /// user turns Jeeves' notifications back on. Returns false where there is no
  /// such page to open.
  Future<bool> openNotificationSettings() async {
    if (windowsToastNotifications) return openWindowsNotificationSettings();
    final macOS = _plugin.resolvePlatformSpecificImplementation<
        MacOSFlutterLocalNotificationsPlugin>();
    return await macOS?.openAppNotificationSettings() ?? false;
  }

  /// What Linux has still to show.
  @visibleForTesting
  List<HeldNotification> get linuxPending =>
      _linux?.schedule.pending ?? const [];

  /// Brings the app forward after a notification opened a screen in it. Only
  /// Windows and Linux need telling; elsewhere the system does it.
  Future<void> bringAppToFront() async {
    if (windowsToastNotifications) return bringWindowsAppForward();
    if (!linuxDesktopNotifications) return;
    final token = _linuxActivationToken;
    _linuxActivationToken = null;
    await bringLinuxAppForward(token);
  }

  // ---------------------------------------------------------------------------
  // Due-date notifications. Named `scheduleReminder` for historical reasons;
  // "Reminder" in CONTEXT.md is a different, Action-level concept.
  // ---------------------------------------------------------------------------

  Future<void> scheduleReminder({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledAt,
    String? payload,
  }) =>
      _scheduleOutcomeNotification(
        id: id,
        title: title,
        body: body,
        scheduledAt: scheduledAt,
        payload: payload,
        channelId: _kDueDateChannelId,
        channelName: 'Due dates',
        channelDescription: 'Outcomes that are due today',
      );

  /// Follow-up notifications (a Waiting For Outcome whose follow-up date has
  /// arrived). Their own channel and payload prefix keep them apart from the
  /// due-date notifications of the same Outcome.
  Future<void> scheduleFollowUpNotification({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledAt,
    String? payload,
  }) =>
      _scheduleOutcomeNotification(
        id: id,
        title: title,
        body: body,
        scheduledAt: scheduledAt,
        payload: payload,
        channelId: _kFollowUpChannelId,
        channelName: 'Follow-ups',
        channelDescription: 'Waiting For items to follow up on today',
      );

  Future<void> _scheduleOutcomeNotification({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledAt,
    required String? payload,
    required String channelId,
    required String channelName,
    required String channelDescription,
  }) async {
    final scheduled = tz.TZDateTime.from(scheduledAt, tz.local);
    await _schedule(
      id: id,
      title: title,
      body: body,
      payload: payload,
      scheduledDate: scheduled,
      details: NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          channelName,
          channelDescription: channelDescription,
          importance: Importance.high,
          priority: Priority.high,
        ),
        iOS: const DarwinNotificationDetails(),
        macOS: const DarwinNotificationDetails(),
      ),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    );
  }

  /// Due-date notifications the OS holds, recognised by their payload:
  /// `pending` are still scheduled to fire; `delivered` already fired and sit
  /// in the tray. The queries are sequential, so an alarm that fires between
  /// them appears in both sets.
  /// `pendingFireAtMillis` maps a pending id to the fire instant recorded in
  /// its payload (absent for payloads that carry none).
  Future<OutcomeNotificationsOnDevice> dueDateNotificationsOnDevice() =>
      _outcomeNotificationsOnDevice(
        channelId: _kDueDateChannelId,
        outcomeIdOf: outcomeIdFromNotificationPayload,
        fireAtMillisOf: fireAtMillisFromNotificationPayload,
      );

  /// Follow-up notifications the OS holds; see [dueDateNotificationsOnDevice].
  /// Never reports a due-date notification.
  Future<OutcomeNotificationsOnDevice> followUpNotificationsOnDevice() =>
      _outcomeNotificationsOnDevice(
        channelId: _kFollowUpChannelId,
        outcomeIdOf: followUpOutcomeIdFromNotificationPayload,
        fireAtMillisOf: followUpFireAtMillisFromNotificationPayload,
      );

  Future<OutcomeNotificationsOnDevice> _outcomeNotificationsOnDevice({
    required String channelId,
    required String? Function(String?) outcomeIdOf,
    required int? Function(String?) fireAtMillisOf,
  }) async {
    final pending = <int>{};
    final pendingFireAtMillis = <int, int>{};
    for (final request in await _pendingRequests()) {
      if (outcomeIdOf(request.payload) != null) {
        pending.add(request.id);
        final millis = fireAtMillisOf(request.payload);
        if (millis != null) pendingFireAtMillis[request.id] = millis;
      }
    }
    final delivered = <int>{};
    for (final shown in await _activeNotifications()) {
      final id = shown.id;
      // Android reports no payload for active notifications (iOS/macOS only),
      // so recognise ours by channel, or by payload where one is present.
      if (id != null &&
          (shown.channelId == channelId ||
              outcomeIdOf(shown.payload) != null)) {
        delivered.add(id);
      }
    }
    return (
      pending: pending,
      pendingFireAtMillis: pendingFireAtMillis,
      delivered: delivered
    );
  }

  /// Re-reads the device timezone into `tz.local`. Returns whether it changed.
  Future<bool> refreshLocalTimezone() async {
    final info = await FlutterTimezone.getLocalTimezone();
    if (info.identifier == tz.local.name) return false;
    return _useTimezone(info.identifier);
  }

  // ---------------------------------------------------------------------------
  // Habit notifications — a Habit whose anchor is a clock time, at that time.
  // ---------------------------------------------------------------------------

  /// Schedules one habit notification at [fireAt].
  ///
  /// [id] decides what it replaces: scheduling again under the same id moves
  /// the alarm. The instant is passed as an absolute one, so it does not
  /// depend on the zone the OS happens to be in.
  Future<void> scheduleHabitNotification({
    required int id,
    required String title,
    required String body,
    required DateTime fireAt,
    required String payload,
    HabitNotificationAction action = HabitNotificationAction.none,
  }) async {
    final canExact = await canScheduleExactRitualNotifications();
    final button = habitNotificationButton(action);
    final darwin = DarwinNotificationDetails(
      categoryIdentifier: button?.actionId,
    );
    await _schedule(
      id: id,
      title: title,
      body: body,
      payload: payload,
      scheduledDate: ritualAlarmScheduledDate(fireAt),
      details: NotificationDetails(
        android: AndroidNotificationDetails(
          _kHabitChannelId,
          'Habits',
          channelDescription: 'Habits that are due at a time of day',
          importance: Importance.high,
          priority: Priority.high,
          actions: [
            if (button != null)
              // A Check in runs without opening the app: the button stays
              // in the shade and the notification goes. A Start Focus opens
              // the app, because Focus Mode needs it.
              AndroidNotificationAction(
                button.actionId,
                button.label,
                showsUserInterface: button.showsUserInterface,
                cancelNotification: true,
              ),
          ],
        ),
        iOS: darwin,
        macOS: darwin,
        windows: button == null
            ? null
            : WindowsNotificationDetails(actions: [
                _windowsButton(button.actionId, button.label, payload),
              ]),
      ),
      // Exact when the OS already permits it, so a notification lands at the
      // Habit's clock time; otherwise Android may deliver it late.
      androidScheduleMode: ritualAndroidScheduleMode(canExact: canExact),
    );
  }

  /// The habit notifications the OS holds, recognised by their payload:
  /// `pending` are still scheduled to fire; `pendingPayloads` maps a pending
  /// id to the payload it carries; `delivered` already fired and sit in the
  /// tray. The queries are sequential, so an alarm that fires between them
  /// appears in both sets.
  Future<HabitNotificationsOnDevice> habitNotificationsOnDevice() async {
    final pending = <int>{};
    final pendingPayloads = <int, String>{};
    for (final request in await _pendingRequests()) {
      final payload = request.payload;
      if (payload == null ||
          !payload.startsWith(kHabitNotificationPayloadPrefix)) {
        continue;
      }
      pending.add(request.id);
      pendingPayloads[request.id] = payload;
    }
    final delivered = <int>{};
    for (final shown in await _activeNotifications()) {
      final id = shown.id;
      if (id == null) continue;
      // Android reports no payload for active notifications (iOS/macOS only),
      // so recognise ours by channel, or by payload where one is present.
      if (shown.channelId == _kHabitChannelId ||
          (shown.payload?.startsWith(kHabitNotificationPayloadPrefix) ??
              false)) {
        delivered.add(id);
      }
    }
    return (
      pending: pending,
      pendingPayloads: pendingPayloads,
      delivered: delivered
    );
  }

  // ---------------------------------------------------------------------------
  // Ritual notifications — unified surface for every Ritual's Nudge.
  // The per-Ritual notification IDs, channel IDs, titles, action IDs, and
  // iOS category identifiers live in [_ritualConfigs]; adding a fourth
  // Ritual is one entry in that matrix, not five new methods.
  // ---------------------------------------------------------------------------

  /// Whether the OS lets Jeeves set exact alarms right now. Ritual alarms are
  /// scheduled exact only then; the scheduler re-reads this so alarms armed
  /// inexact are replaced once the permission appears.
  Future<bool> canScheduleExactRitualNotifications() async {
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    return await android?.canScheduleExactNotifications() ?? false;
  }

  /// Schedules one Ritual notification at [fireAt]. [id] decides what it
  /// replaces: scheduling again under the same id moves the alarm.
  Future<void> scheduleRitualNotification({
    required int id,
    required RitualId ritual,
    required DateTime fireAt,
    required String payload,
  }) async {
    final cfg = _ritualConfigs[ritual]!;
    final canExact = await canScheduleExactRitualNotifications();
    await _schedule(
      id: id,
      title: cfg.title,
      body: cfg.body,
      payload: payload,
      scheduledDate: ritualAlarmScheduledDate(fireAt),
      details: _ritualNotificationDetails(cfg, payload),
      // Exact when the OS already permits it, so a reminder lands at its
      // configured minute; otherwise Android may deliver it late.
      androidScheduleMode: ritualAndroidScheduleMode(canExact: canExact),
    );
  }

  /// Ritual notifications the OS still has scheduled: everything with a
  /// `nudge:` payload, plus the fixed ids earlier builds armed (which carry
  /// the same payload prefix, or none when scheduled before payloads existed).
  Future<List<({int id, String? payload})>> pendingRitualNotifications() async {
    return [
      for (final request in await _pendingRequests())
        if (_isRitualNotification(request.id, request.payload))
          (id: request.id, payload: request.payload),
    ];
  }

  /// Ritual notifications sitting in the tray. iOS reports the payload; Android
  /// reports none, so the Ritual is then recognised by its channel.
  Future<List<({int id, RitualId ritual})>> deliveredRitualNotifications() async {
    final delivered = <({int id, RitualId ritual})>[];
    for (final shown in await _activeNotifications()) {
      final id = shown.id;
      if (id == null) continue;
      RitualId? ritual = ritualIdFromNotificationPayload(shown.payload);
      if (ritual == null) {
        for (final entry in _ritualConfigs.entries) {
          if (entry.value.androidChannelId == shown.channelId) {
            ritual = entry.key;
          }
        }
      }
      if (ritual != null) delivered.add((id: id, ritual: ritual));
    }
    return delivered;
  }

  Future<void> cancelReminder(int id) => _cancel(id);

  Future<void> cancelAll() async {
    if (linuxDesktopNotifications) {
      await _linux?.schedule.cancelAll();
      return;
    }
    if (!windowsToastNotifications) return _plugin.cancelAll();
    if (!_toastsAvailable) return;
    await _changeToasts(() async {
      await _plugin.cancelAll();
      await _toastPayloads.keepOnly(await _heldToastIds());
    });
  }

  // ---------------------------------------------------------------------------
  // Sprint timer notifications
  // ---------------------------------------------------------------------------

  /// Schedules a one-off notification at [endTime] for the end of a focus sprint.
  Future<void> scheduleSprintEndNotification({
    required DateTime endTime,
    required String taskTitle,
  }) async {
    if (!localNotificationsSupported) return;
    await _cancel(_kSprintEndNotificationId);
    final scheduled = tz.TZDateTime.from(endTime, tz.local);
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    final canExact = await android?.canScheduleExactNotifications() ?? false;
    await _schedule(
      id: _kSprintEndNotificationId,
      title: 'Sprint complete!',
      body: 'Time\'s up on "$taskTitle". Mark it done or keep going.',
      payload: 'focus',
      scheduledDate: scheduled,
      linuxSoundName: 'complete',
      details: const NotificationDetails(
        android: AndroidNotificationDetails(
          'sprint_timer',
          'Sprint Timer',
          channelDescription: 'Pomodoro sprint start/end alerts',
          importance: Importance.high,
          priority: Priority.high,
        ),
        iOS: DarwinNotificationDetails(
          presentSound: true,
        ),
        macOS: DarwinNotificationDetails(
          presentSound: true,
        ),
      ),
      androidScheduleMode: canExact
          ? AndroidScheduleMode.exactAllowWhileIdle
          : AndroidScheduleMode.inexactAllowWhileIdle,
    );
  }

  /// Schedules a one-off notification at [endTime] for the end of a break.
  ///
  /// [durationMinutes] is the length of the break that is ending — the short
  /// Break's or the long Break's (issue #911) — and the notification says so.
  Future<void> scheduleBreakEndNotification({
    required DateTime endTime,
    required int durationMinutes,
  }) async {
    if (!localNotificationsSupported) return;
    await _cancel(_kBreakEndNotificationId);
    final scheduled = tz.TZDateTime.from(endTime, tz.local);
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    final canExact = await android?.canScheduleExactNotifications() ?? false;
    await _schedule(
      id: _kBreakEndNotificationId,
      title: 'Break over — back to it!',
      body: 'Your $durationMinutes-minute break has ended. Start the next sprint.',
      payload: 'focus',
      scheduledDate: scheduled,
      linuxSoundName: 'complete',
      details: const NotificationDetails(
        android: AndroidNotificationDetails(
          'sprint_timer',
          'Sprint Timer',
          channelDescription: 'Pomodoro sprint start/end alerts',
          importance: Importance.high,
          priority: Priority.high,
        ),
        iOS: DarwinNotificationDetails(
          presentSound: true,
        ),
        macOS: DarwinNotificationDetails(
          presentSound: true,
        ),
      ),
      androidScheduleMode: canExact
          ? AndroidScheduleMode.exactAllowWhileIdle
          : AndroidScheduleMode.inexactAllowWhileIdle,
    );
  }

  /// Cancels both sprint-related notifications. Each reminder is tried on its
  /// own, and a failure is logged rather than thrown, because a reminder must
  /// not stop the record of a Sprint.
  Future<void> cancelSprintNotifications() async {
    if (!localNotificationsSupported) return;
    for (final id in const [
      _kSprintEndNotificationId,
      _kBreakEndNotificationId,
    ]) {
      try {
        await _cancel(id);
      } catch (error) {
        debugPrint('Sprint reminder $id not cancelled: $error');
      }
    }
  }

  /// Cancels only the Break-end reminder, leaving a Sprint-end reminder that
  /// was scheduled for the next Sprint in place.
  Future<void> cancelBreakEndNotification() async {
    if (!localNotificationsSupported) return;
    await _cancel(_kBreakEndNotificationId);
  }

  // ---------------------------------------------------------------------------
  // Focus session notification
  // ---------------------------------------------------------------------------

  /// Shows (or updates) a persistent notification indicating an active focus
  /// session. Safe to call repeatedly — re-showing the same [_kFocusId]
  /// replaces the previous notification on Android.
  Future<void> showFocusNotification({
    required String title,
    required String body,
  }) async {
    if (!ongoingFocusNotificationSupported) return;
    const android = AndroidNotificationDetails(
      'focus_mode',
      'Focus Mode',
      channelDescription: 'Active focus session indicator',
      importance: Importance.low,
      priority: Priority.low,
      ongoing: true,
      autoCancel: false,
      showWhen: false,
    );
    const iOS = DarwinNotificationDetails();

    await _plugin.show(
      id: _kFocusId,
      title: title,
      body: body,
      payload: 'focus',
      notificationDetails: const NotificationDetails(android: android, iOS: iOS),
    );
  }

  /// Cancels the active focus session notification.
  Future<void> cancelFocusNotification() async {
    if (!ongoingFocusNotificationSupported) return;
    await _cancel(_kFocusId);
  }

  // ---------------------------------------------------------------------------
  // Cold-start launch detection
  // ---------------------------------------------------------------------------

  /// Null on Windows and Linux. On Windows the press that started the app also
  /// arrives through the callback [initialize] registers, and answering it here
  /// too would do what it asks twice. On Linux a notification never starts
  /// Jeeves.
  Future<NotificationAppLaunchDetails?> getLaunchDetails() async {
    if (windowsToastNotifications || linuxDesktopNotifications) return null;
    return _plugin.getNotificationAppLaunchDetails();
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  /// A button of a Windows toast. Windows reports nothing but the button's own
  /// text, so it carries what the toast is for.
  static WindowsAction _windowsButton(
    String actionId,
    String label,
    String payload,
  ) =>
      WindowsAction(
        content: label,
        arguments: windowsToastButtonArguments(actionId, payload),
      );

  NotificationDetails _ritualNotificationDetails(
      _RitualNotificationConfig cfg, String payload) {
    final darwin =
        DarwinNotificationDetails(categoryIdentifier: cfg.iOSCategoryId);
    return NotificationDetails(
      android: AndroidNotificationDetails(
        cfg.androidChannelId,
        cfg.androidChannelName,
        channelDescription: cfg.androidChannelDescription,
        importance: cfg.androidImportance,
        priority: cfg.androidPriority,
        actions: [
          AndroidNotificationAction(cfg.openAction, cfg.openLabel,
              showsUserInterface: true),
          AndroidNotificationAction(cfg.snoozeAction, 'Snooze'),
          AndroidNotificationAction(cfg.skipAction, cfg.skipLabel),
        ],
      ),
      iOS: darwin,
      macOS: darwin,
      // Windows may drop a toast over about 5 KB without a word, so only the
      // buttons whose handler reads the payload carry it.
      windows: WindowsNotificationDetails(actions: [
        _windowsButton(cfg.openAction, cfg.openLabel, ''),
        _windowsButton(cfg.snoozeAction, 'Snooze', payload),
        _windowsButton(cfg.skipAction, cfg.skipLabel, payload),
      ]),
    );
  }
}

class _RitualNotificationConfig {
  const _RitualNotificationConfig({
    required this.recurringId,
    required this.snoozeId,
    required this.title,
    required this.body,
    required this.androidChannelId,
    required this.androidChannelName,
    required this.androidChannelDescription,
    required this.androidImportance,
    required this.androidPriority,
    required this.iOSCategoryId,
    required this.openAction,
    required this.snoozeAction,
    required this.skipAction,
    required this.openLabel,
    this.skipLabel = 'Skip today',
  });

  final int recurringId;
  final int snoozeId;
  final String title;
  final String body;
  final String androidChannelId;
  final String androidChannelName;
  final String androidChannelDescription;
  final Importance androidImportance;
  final Priority androidPriority;
  final String iOSCategoryId;
  final String openAction;
  final String snoozeAction;
  final String skipAction;
  final String openLabel;
  final String skipLabel;
}

/// Prefix on every Ritual notification's payload. Picked to be distinct from
/// the Pomodoro sprint notifications, which use payload `'focus'`.
const _kNudgePayloadPrefix = 'nudge:';

/// Ids earlier builds armed for the Rituals (recurring and snooze). The
/// scheduler owns them: it cancels any it did not plan.
const _kLegacyRitualNotificationIds = {0, 1, 4, 5, 6, 7};

bool _isRitualNotification(int id, String? payload) =>
    _kLegacyRitualNotificationIds.contains(id) ||
    isLegacyKeepAliveNotificationId(id) ||
    (payload?.startsWith(_kNudgePayloadPrefix) ?? false);

/// An earlier build of this scheduler armed one repeating alarm per Ritual
/// from here up. Nothing arms them now; the reconciler cancels any left over.
const _kLegacyKeepAliveIdBase = 500;

/// Whether [id] is one of those retired repeating alarms.
bool isLegacyKeepAliveNotificationId(int id) =>
    id >= _kLegacyKeepAliveIdBase &&
    id < _kLegacyKeepAliveIdBase + RitualId.values.length;

/// The id of [ritual]'s snooze alarm. One per Ritual: snoozing again moves it.
int ritualSnoozeNotificationId(RitualId ritual) =>
    _ritualConfigs[ritual]!.snoozeId;

/// The label of [ritual]'s Skip action button.
String ritualSkipActionLabel(RitualId ritual) =>
    _ritualConfigs[ritual]!.skipLabel;

/// One stretch of time during which a higher-priority Ritual's Nudge holds the
/// Notification surface. Start inclusive, end exclusive.
typedef RitualOutrankedInterval = ({DateTime start, DateTime end});

/// What a Ritual notification's payload says. Format:
/// `nudge:<keyPrefix>|edge=<iso>|snooze=<minutes>|at=<epoch ms>`
/// `[|cover=<epoch ms>|out=<start ms>-<end ms>,...]` (stretches are rounded
/// outward to the millisecond)
/// — `edge` is the Nudge firing the notification belongs to (Skip cancels the
/// other pending alarms of the same firing), `snooze` is how long Snooze hides
/// it, `at` is the instant it was scheduled for. `cover` and `out` let a
/// background Snooze, which has no database, tell whether the Ritual would hold
/// the surface at its expiry: `out` lists every stretch up to `cover` when a
/// higher-priority Ritual's Nudge holds it, judged from Nudge facts when the
/// alarm was planned; past `cover` nothing is known. Notifications already in
/// the tray from older builds carry the bare `nudge:<keyPrefix>`; every field
/// is then null.
class RitualNotificationPayload {
  const RitualNotificationPayload({
    required this.ritual,
    this.edge,
    this.snoozeMinutes,
    this.fireAt,
    this.coveredUntil,
    this.outranked = const [],
  });

  final RitualId ritual;
  final DateTime? edge;
  final int? snoozeMinutes;
  final DateTime? fireAt;

  /// End of the window [outranked] describes; null when the payload carries
  /// no queue facts.
  final DateTime? coveredUntil;
  final List<RitualOutrankedInterval> outranked;

  /// Whether [ritual] may notify at [instant]. Null when the payload cannot
  /// say (no queue facts, or [instant] is past what they cover).
  bool? mayNotifyAt(DateTime instant) {
    final cover = coveredUntil;
    if (cover == null) return null;
    // Coverage ends exclusively, as do the outranked stretches that run to it:
    // at [cover] itself ownership is unknown, so the Ritual may not notify.
    if (!instant.isBefore(cover)) return false;
    return !outranked.any(
        (i) => !instant.isBefore(i.start) && instant.isBefore(i.end));
  }
}

String ritualNotificationPayload(
  RitualId ritual, {
  required DateTime edge,
  required int snoozeMinutes,
  required DateTime fireAt,
  DateTime? coveredUntil,
  List<RitualOutrankedInterval> outranked = const [],
}) =>
    '$_kNudgePayloadPrefix${ritual.keyPrefix}'
    '|edge=${edge.toUtc().toIso8601String()}'
    '|snooze=$snoozeMinutes'
    '|at=${fireAt.millisecondsSinceEpoch}'
    '${coveredUntil == null ? '' : '|cover=${coveredUntil.millisecondsSinceEpoch}'}'
    '${outranked.isEmpty ? '' : '|out=${outranked.map((i) => '${i.start.millisecondsSinceEpoch}-${(i.end.microsecondsSinceEpoch + 999) ~/ 1000}').join(',')}'}';

/// Parses either payload form. Null when [payload] is not a Ritual payload.
RitualNotificationPayload? parseRitualNotificationPayload(String? payload) {
  if (payload == null || !payload.startsWith(_kNudgePayloadPrefix)) return null;
  final parts = payload.substring(_kNudgePayloadPrefix.length).split('|');
  RitualId? ritual;
  for (final r in RitualId.values) {
    if (r.keyPrefix == parts.first) ritual = r;
  }
  if (ritual == null) return null;
  String? field(String name) {
    for (final part in parts.skip(1)) {
      if (part.startsWith('$name=')) return part.substring(name.length + 1);
    }
    return null;
  }

  DateTime? millis(String? raw) {
    final value = int.tryParse(raw ?? '');
    return value == null ? null : DateTime.fromMillisecondsSinceEpoch(value);
  }

  final intervals = <RitualOutrankedInterval>[];
  for (final pair in (field('out') ?? '').split(',')) {
    final ends = pair.split('-');
    if (ends.length != 2) continue;
    final start = millis(ends[0]);
    final end = millis(ends[1]);
    if (start != null && end != null) intervals.add((start: start, end: end));
  }
  return RitualNotificationPayload(
    ritual: ritual,
    edge: DateTime.tryParse(field('edge') ?? ''),
    snoozeMinutes: int.tryParse(field('snooze') ?? ''),
    fireAt: millis(field('at')),
    coveredUntil: millis(field('cover')),
    outranked: intervals,
  );
}

/// Maps a notification payload back to its [RitualId] for body-tap routing
/// in the notification-action handler. Returns null when the payload is
/// absent or does not look like a Nudge payload (e.g. a sprint notification).
RitualId? ritualIdFromNotificationPayload(String? payload) =>
    parseRitualNotificationPayload(payload)?.ritual;

/// What a Ritual notification action button does.
enum RitualNotificationActionKind { open, snooze, skip }

/// Resolves a notification action ID to its Ritual and verb through the
/// per-Ritual config matrix. Returns null for an unknown ID, so a stale action
/// on an already-delivered notification is ignored rather than misrouted.
({RitualId ritual, RitualNotificationActionKind kind})?
    ritualNotificationActionFor(String? actionId) {
  if (actionId == null) return null;
  for (final entry in _ritualConfigs.entries) {
    final cfg = entry.value;
    if (actionId == cfg.openAction) {
      return (ritual: entry.key, kind: RitualNotificationActionKind.open);
    }
    if (actionId == cfg.snoozeAction) {
      return (ritual: entry.key, kind: RitualNotificationActionKind.snooze);
    }
    if (actionId == cfg.skipAction) {
      return (ritual: entry.key, kind: RitualNotificationActionKind.skip);
    }
  }
  return null;
}

/// Route to navigate to when the body of [ritual]'s notification is tapped.
/// Mirrors the per-Ritual wizard routes used by the in-app `NudgeBanner`.
String ritualNotificationRoute(RitualId ritual) => switch (ritual) {
      RitualId.dailyPlanning => '/focus-session-planning',
      RitualId.eveningShutdown => '/shutdown',
      RitualId.weeklyReview => '/periodic-review',
    };

const _ritualConfigs = <RitualId, _RitualNotificationConfig>{
  RitualId.dailyPlanning: _RitualNotificationConfig(
    recurringId: _kFocusSessionPlanningNotificationId,
    snoozeId: _kFocusSessionPlanningSnoozeNotificationId,
    title: 'Time to plan your day',
    body: 'Tap to open your Daily Planning Ritual.',
    androidChannelId: 'daily_planning',
    androidChannelName: 'Daily Planning',
    androidChannelDescription: 'Daily planning ritual reminder',
    androidImportance: Importance.high,
    androidPriority: Priority.high,
    iOSCategoryId: 'daily_planning',
    openAction: kNotificationActionOpen,
    snoozeAction: kNotificationActionSnooze,
    skipAction: kNotificationActionSkip,
    openLabel: 'Open',
  ),
  RitualId.eveningShutdown: _RitualNotificationConfig(
    recurringId: _kShutdownNotificationId,
    snoozeId: _kShutdownSnoozeNotificationId,
    title: 'Time to close out the day',
    body: 'Review your completed work and roll over unfinished tasks.',
    androidChannelId: 'evening_shutdown',
    androidChannelName: 'Evening Shutdown',
    androidChannelDescription: 'Evening shutdown ritual reminder',
    androidImportance: Importance.high,
    androidPriority: Priority.high,
    iOSCategoryId: 'evening_shutdown',
    openAction: kShutdownNotificationActionOpen,
    snoozeAction: kShutdownNotificationActionSnooze,
    skipAction: kShutdownNotificationActionSkip,
    openLabel: 'Open',
  ),
  RitualId.weeklyReview: _RitualNotificationConfig(
    recurringId: _kPeriodicReviewNotificationId,
    snoozeId: _kPeriodicReviewSnoozeNotificationId,
    title: 'Time for your Weekly Review',
    body: 'Clear the backlog and set your focus for the week.',
    androidChannelId: 'periodic_review',
    androidChannelName: 'Weekly Review Reminder',
    androidChannelDescription: 'Weekly review ceremony reminder',
    androidImportance: Importance.defaultImportance,
    androidPriority: Priority.defaultPriority,
    iOSCategoryId: 'periodic_review',
    openAction: kPeriodicReviewActionOpen,
    snoozeAction: kPeriodicReviewActionSnooze,
    skipAction: kPeriodicReviewActionSkip,
    openLabel: 'Start Review',
    skipLabel: 'Skip this week',
  ),
};

/// The Android alarm mode for a Ritual reminder.
AndroidScheduleMode ritualAndroidScheduleMode({required bool canExact}) =>
    canExact
        ? AndroidScheduleMode.exactAllowWhileIdle
        : AndroidScheduleMode.inexactAllowWhileIdle;

/// The alarm time for a Ritual reminder, as an absolute instant in UTC.
///
/// Does not read `tz.local`, which only `main()` initialises: Snooze and Skip
/// taps run in a background isolate where it is unset and would throw. Correct
/// only for one-off alarms; wrong for a recurring (`matchDateTimeComponents`)
/// alarm, which needs the local zone.
tz.TZDateTime ritualAlarmScheduledDate(DateTime fireAt) =>
    tz.TZDateTime.from(fireAt, tz.UTC);

final notificationServiceProvider = Provider<NotificationService>((ref) {
  return NotificationService.instance;
});
