import 'dart:io' show File, Platform, exit;
import 'dart:ui' show AppExitType;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart' show ServicesBinding, SystemNavigator;

/// Native platforms — delegate to dart:io.
bool get isAndroidPlatform => Platform.isAndroid;

/// Close the app. On Android, hard-exit so the cached FlutterEngine
/// doesn't reattach to a stale widget tree on relaunch. Flutter's Windows engine
/// ignores [SystemNavigator.pop], so there the engine is asked to exit.
Future<void> closeApp() async {
  if (Platform.isAndroid) {
    exit(0);
  }
  if (defaultTargetPlatform == TargetPlatform.windows) {
    await ServicesBinding.instance.exitApplication(AppExitType.required);
    return;
  }
  await SystemNavigator.pop();
}

/// The folder of the running program.
String get executableDirectory => File(Platform.resolvedExecutable).parent.path;
