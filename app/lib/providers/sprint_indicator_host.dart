/// Keeps the desktop indicator true to the running Sprint, and answers its two
/// buttons (issue #1487). Does nothing elsewhere. Read once from the app root.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../router.dart';
import '../services/linux_sprint_indicator.dart';
import '../services/platform_features.dart';
import '../services/sprint_indicator.dart';
import '../services/sprint_indicator_icon.dart';
import '../services/sprint_indicator_surface.dart';
import 'focus_session_provider.dart';
import 'sprint_timer_provider.dart';

const _focusModeRoute = '/focus/active';

/// Where the indicator is shown, or null where there is none.
final sprintIndicatorSurfaceProvider = Provider<SprintIndicatorSurface?>((ref) {
  if (!sprintIndicatorSupported) return null;
  return linuxDesktopNotifications
      ? LinuxSprintIndicatorSurface()
      : RunnerSprintIndicatorSurface();
});

/// The record is the source, not the Focus screen: after a restart, or for a
/// Sprint started on another device, that screen is not open.
final sprintIndicatorHostProvider = Provider<void>((ref) {
  final surface = ref.watch(sprintIndicatorSurfaceProvider);
  if (surface == null) return;

  final sender = _IndicatorSender(surface);
  final buttons = _IndicatorButtons(ref, surface);
  surface.listen(
    onOpen: () => unawaited(buttons.open()),
    onStop: () => unawaited(buttons.stop()),
  );
  ref.listen(sprintTimerProvider, (_, state) {
    // A Stop under way reads for a moment as a Break; the timer sends another
    // state when it is done.
    if (state.isProcessing) return;
    sender.want(sprintIndicatorFor(state));
  }, fireImmediately: true);
  ref.onDispose(() => sender.want(null));
});

/// Sends one change at a time, always ending on the latest wanted: drawing
/// takes time, and a hide must not be overtaken by an older show.
class _IndicatorSender {
  _IndicatorSender(this._surface);

  final SprintIndicatorSurface _surface;
  SprintIndicator? _wanted;
  SprintIndicator? _sent;
  bool _sending = false;

  void want(SprintIndicator? indicator) {
    _wanted = indicator;
    if (!_sending) unawaited(_send());
  }

  Future<void> _send() async {
    _sending = true;
    try {
      while (_wanted != _sent) {
        final next = _wanted;
        if (next == null) {
          await _surface.hide();
        } else {
          final icons = await _draw(next);
          if (_wanted != next) continue;
          await _surface.show(next, icons);
        }
        _sent = next;
      }
    } catch (error) {
      debugPrint('Sprint indicator not updated: $error');
    } finally {
      _sending = false;
    }
  }

  Future<List<SprintIndicatorIcon>> _draw(SprintIndicator indicator) async {
    try {
      return [
        for (final size in _surface.iconSizesPixels)
          await drawSprintIndicatorIcon(indicator, size),
      ];
    } catch (error) {
      debugPrint('Sprint indicator icon not drawn: $error');
      return const [];
    }
  }
}

class _IndicatorButtons {
  _IndicatorButtons(this._ref, this._surface);

  final Ref _ref;
  final SprintIndicatorSurface _surface;
  bool _stopping = false;

  /// Takes the Focus back up from the open TimeLog, which a restart leaves
  /// behind. Without it a Stop ends nothing and Focus Mode leaves at once.
  Future<void> _holdFocus() async {
    final taskId = _ref.read(sprintTimerProvider).activeTaskId;
    if (_ref.read(focusModeProvider).activeTodoId == taskId) return;
    await _ref.read(focusModeProvider.notifier).resumeFromActiveLog();
  }

  Future<void> open() async {
    try {
      await _holdFocus();
      final current = appRouter.routerDelegate.currentConfiguration;
      if (current.lastOrNull?.matchedLocation != _focusModeRoute) {
        // Pushed, so leaving Focus Mode returns to the page underneath.
        unawaited(appRouter.push(_focusModeRoute));
      }
      await _surface.bringAppForward();
    } catch (error) {
      debugPrint('Focus Mode not opened from the indicator: $error');
    }
  }

  /// What the Focus screen's Stop does.
  Future<void> stop() async {
    final timer = _ref.read(sprintTimerProvider);
    if (_stopping || !timer.isActive || timer.isProcessing) return;
    _stopping = true;
    try {
      await _holdFocus();
      final focus = _ref.read(focusModeProvider.notifier);
      await _ref.read(sprintTimerProvider.notifier).stopSprint();
      // `stopSprint()` alone leaves the TimeLog, and so the time, running.
      await focus.endFocus(expectedTodoId: timer.activeTaskId);
    } catch (error) {
      debugPrint('Sprint not stopped from the indicator: $error');
    } finally {
      _stopping = false;
    }
  }
}
