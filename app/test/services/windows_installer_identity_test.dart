/// The installer (issue #1476) must tell Windows what the app tells it: a toast
/// finds the installed app by the app id and activation GUID in its manifest.
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/windows_toasts.dart';

/// The value `msix_config` in `pubspec.yaml` gives [key], without its quotes.
String _installerSetting(String key) {
  final lines = File('pubspec.yaml').readAsLinesSync();
  final section = lines
      .skip(lines.indexOf('msix_config:') + 1)
      .takeWhile((line) => line.isEmpty || line.startsWith(' '));
  final setting = RegExp('^\\s+$key:\\s*(.*)\$');
  final values = [
    for (final line in section)
      if (setting.firstMatch(line) case final match?) match.group(1)!.trim(),
  ];
  expect(values, hasLength(1), reason: 'msix_config has no one "$key"');
  return values.single.replaceAll('"', '');
}

void main() {
  test('the installer declares the identity the app registers its toasts with',
      () {
    final toasts = windowsToastSettings();

    expect(_installerSetting('identity_name'), toasts.appUserModelId);
    expect(_installerSetting('clsid'), toasts.guid);
    // What the toast plugin looks for on the command line of a started app.
    expect(
      _installerSetting('arguments'),
      '----AppNotificationActivated:',
    );
  });

  test('the installer needs a Windows that hands a share to a desktop app', () {
    // Version 2004. An older one could offer Jeeves and lose what is shared.
    expect(_installerSetting('os_min_version'), '10.0.19041.0');
  });

  test('the packaging tool signs nothing and offers no certificate', () {
    // Its own certificate has a public private key.
    expect(_installerSetting('sign_msix'), 'false');
    expect(_installerSetting('install_certificate'), 'false');
  });
}
