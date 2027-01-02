/// Where a computer shows the running Sprint (issue #1487): the Mac's menu
/// bar and the Windows taskbar and tray, through each runner's own channel
/// (`macos/Runner/SprintStatusItem.swift`,
/// `windows/runner/sprint_indicator.cpp`), and a Linux desktop's tray
/// (`linux_sprint_indicator_io.dart`).
library;

import 'package:flutter/foundation.dart'
    show TargetPlatform, VoidCallback, debugPrint, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;

import 'sprint_indicator.dart';
import 'sprint_indicator_icon.dart';
import 'windows_shell.dart';

abstract interface class SprintIndicatorSurface {
  /// The sizes [show] wants the icon drawn at; empty where it draws none.
  List<int> get iconSizesPixels;

  /// Hears the indicator's two buttons.
  void listen({required VoidCallback onOpen, required VoidCallback onStop});

  /// Puts the indicator up, or changes the one that is up. [icons] holds one
  /// per size of [iconSizesPixels], or none when they could not be drawn.
  Future<void> show(
      SprintIndicator indicator, List<SprintIndicatorIcon> icons);

  Future<void> hide();

  /// Brings the app's window in front of the others.
  Future<void> bringAppForward();
}

/// The Mac's menu bar, and the Windows taskbar and tray.
class RunnerSprintIndicatorSurface implements SprintIndicatorSurface {
  static const _channel = MethodChannel('jeeves/sprint_indicator');

  /// A tray icon is 16 pixels square at 100 % scaling.
  static const _trayIconLogicalPixels = 16;

  bool get _windows => defaultTargetPlatform == TargetPlatform.windows;

  @override
  List<int> get iconSizesPixels {
    if (!_windows) return const [];
    final views = WidgetsBinding.instance.platformDispatcher.views;
    final scale = views.isEmpty ? 1.0 : views.first.devicePixelRatio;
    return [(_trayIconLogicalPixels * scale).round()];
  }

  @override
  void listen({required VoidCallback onOpen, required VoidCallback onStop}) {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'open':
          onOpen();
        case 'stop':
          onStop();
      }
    });
  }

  @override
  Future<void> show(
          SprintIndicator indicator, List<SprintIndicatorIcon> icons) =>
      _invoke('show', {
        'shortText': indicator.shortText,
        'summary': indicator.summary,
        'isBreak': indicator.isBreak,
        if (icons.isNotEmpty) ...{
          'icon': icons.first.rgba,
          'iconSizePixels': icons.first.sizePixels,
        },
      });

  @override
  Future<void> hide() => _invoke('hide');

  /// The Mac's runner comes forward itself when its menu item is chosen.
  @override
  Future<void> bringAppForward() async {
    if (_windows) await bringWindowsAppForward();
  }

  Future<void> _invoke(String method, [Object? arguments]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on PlatformException catch (error) {
      debugPrint('Sprint indicator not updated: $error');
    } on MissingPluginException catch (error) {
      debugPrint('Sprint indicator not updated: $error');
    }
  }
}
