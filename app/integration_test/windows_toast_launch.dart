/// The program `infra/ci/windows-toast-launch-check.ps1` presses toast buttons
/// at (issue #1474). It starts the notification service as the app does and
/// writes what arrives to `toast_responses.txt` in Application Support:
/// `ready` once started, and one line per response.
library;

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:jeeves/services/notification_service.dart';
import 'package:path_provider/path_provider.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final directory = await getApplicationSupportDirectory();
  final file = File('${directory.path}\\toast_responses.txt');
  void write(String line) =>
      file.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
  void record(NotificationResponse response) =>
      write('${response.actionId}\t${response.payload}');

  await NotificationService.initialize(onNotificationResponse: record);
  final launch = await NotificationService.instance.getLaunchDetails();
  if (launch?.notificationResponse case final response?) record(response);

  runApp(const SizedBox.expand());
  write('ready');
}
