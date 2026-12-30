/// The Linux system keyring (the Secret Service), which holds every credential.
///
/// It can be missing or locked, and the storage plugin then throws. There is no
/// plain-file or in-memory fallback.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What the user is told while the keyring cannot be opened.
const String keyringUnavailableMessage =
    "Sign-in needs your system's keyring, and Jeeves can't open it. Start or "
    'unlock a keyring such as GNOME Keyring or KWallet, then try again.';

/// What the user is told when a sign-out is refused.
const String keyringSignOutRefusedMessage =
    "You are still signed in: Jeeves can't open your keyring. Unlock it, then "
    'sign out again.';

/// Whether this build keeps its credentials in the Linux keyring.
bool get usesLinuxKeyring =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;

/// Whether [error] is the Linux keyring refusing to open.
///
/// Only the code is read. The plugin reads the message of a `Libsecret error`
/// after freeing it, so **never show or log the message**.
bool isKeyringUnavailable(Object error) =>
    usesLinuxKeyring &&
    error is PlatformException &&
    (error.code == 'KeyringLocked' || error.code == 'Libsecret error');

/// A provider `retry` that asks a keyring once: every new attempt can open the
/// system's unlock prompt again. Other failures keep Riverpod's default.
Duration? retryUnlessKeyringUnavailable(int retryCount, Object error) =>
    isKeyringUnavailable(error)
        ? null
        : ProviderContainer.defaultRetry(retryCount, error);
