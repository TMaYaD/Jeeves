/// How Jeeves keeps its secrets on a Mac (issue #1440).
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// The `mOptions` every secure store passes: the saved session, the Device
/// keys, the Workspace keys and the pending key rotations.
///
/// - **The login Keychain.** The data-protection Keychain needs an entitlement
///   backed by an Apple provisioning profile, which an unsigned build lacks.
/// - **Jeeves's own service name.** The login Keychain is shared by every app,
///   and the plugin's default name is shared by every app that keeps it. A
///   development build has a name of its own, or it would read and replace the
///   release app's credentials (issue #1596).
/// - **`accessibility: null`, not the plugin's default.** With any level, the
///   plugin also looks in the data-protection Keychain, which refuses us, so
///   reading an item that does not exist fails instead of finding nothing. So
///   "this device only" is **not** enforced on a Mac: copying a Mac to a new
///   one may copy these items with it.
const MacOsOptions jeevesMacOsOptions = MacOsOptions(
  // The Keychain service name.
  accountName: kReleaseMode ? 'loonyb.in.jeeves' : 'loonyb.in.jeeves.dev',
  accessibility: null,
  usesDataProtectionKeychain: false,
);
