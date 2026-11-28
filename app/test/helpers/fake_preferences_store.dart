/// The phone's preferences, stood in for (issue #1092).
///
/// The mock the shared_preferences package installs always keeps a write, so
/// a test that needs a phone whose storage refuses one stands this store in
/// instead. The arrival switch is the one thing that has to survive a
/// refused write: the user's choice must not be shown as kept when it was
/// not.
library;

import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

/// The phone's preferences, with the arrival record refused.
///
/// The other preferences are kept as usual, so only the arrival switch's
/// record fails.
class RefusingPreferencesStore extends InMemorySharedPreferencesStore {
  RefusingPreferencesStore({required this.refusedKeySuffix})
      : super.empty();

  /// The tail of the key whose write is refused.
  final String refusedKeySuffix;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (key.endsWith(refusedKeySuffix)) return false;
    return super.setValue(valueType, key, value);
  }
}
