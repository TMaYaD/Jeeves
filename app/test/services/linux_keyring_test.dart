@TestOn('!browser')
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/services/linux_keyring.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  for (final code in ['KeyringLocked', 'Libsecret error']) {
    test('$code on Linux is an unavailable keyring', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;

      expect(isKeyringUnavailable(PlatformException(code: code)), isTrue);
    });
  }

  test('other failures are not', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;

    expect(
      isKeyringUnavailable(PlatformException(code: 'StorageError')),
      isFalse,
    );
    expect(isKeyringUnavailable(StateError('KeyringLocked')), isFalse);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.macOS]) {
    test('the same code on ${platform.name} is not', () {
      debugDefaultTargetPlatformOverride = platform;

      expect(
        isKeyringUnavailable(PlatformException(code: 'KeyringLocked')),
        isFalse,
      );
    });
  }
}
