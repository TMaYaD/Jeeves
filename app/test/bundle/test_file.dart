import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/method_channel_shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

/// Declares one test file's tests inside a bundle (`tools/bundle_tests.py`).
///
/// A bundle runs many test files in one process, so whatever a file leaves in
/// process-wide state would reach the files after it: a file run by itself
/// starts with none of it. [path]'s tests therefore start from the state a
/// fresh process has. A file that changes process-wide state this does not
/// put back is marked `// bundle: alone` and keeps a process of its own.
void testFile(
  String path,
  void Function() declareTests, {
  required List<String> pluginChannelNames,
}) {
  group(path, () {
    setUpAll(() => _restoreFreshProcessState(pluginChannelNames));
    declareTests();
  });
}

void _restoreFreshProcessState(List<String> pluginChannelNames) {
  SharedPreferences.resetStatic();
  SharedPreferencesStorePlatform.instance = MethodChannelSharedPreferencesStore();
  // What `FlutterLocalNotificationsPlugin()` registers the first time it is
  // built. It is built once per process, so a stand-in a file registered
  // would otherwise outlive that file.
  FlutterLocalNotificationsPlatform.instance =
      AndroidFlutterLocalNotificationsPlugin();

  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  for (final name in pluginChannelNames) {
    messenger.setMockMethodCallHandler(MethodChannel(name), null);
  }

  // The app's router is one per process and keeps the location a journey left
  // it on. A fresh process opens on its initial location.
  appRouter.go('/inbox');
}
