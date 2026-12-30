/// The phone's preferences, stood in for (issue #1092).
///
/// The mock the shared_preferences package installs always keeps a write, so
/// a test that needs a phone whose storage refuses one stands this store in
/// instead. The arrival switch is the one thing that has to survive a
/// refused write: the user's choice must not be shown as kept when it was
/// not.
library;

import 'package:flutter/services.dart' show PlatformException;
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

/// The phone's preferences, with the arrival record refused.
///
/// The other preferences are kept as usual, so only the arrival switch's
/// record fails.
class RefusingPreferencesStore extends InMemorySharedPreferencesStore {
  RefusingPreferencesStore({required this.refusedKeySuffix, this.delay})
      : super.empty();

  /// The tail of the key whose write is refused.
  final String refusedKeySuffix;

  /// Whether the refused key is still refused.
  ///
  /// A phone that refused once may take the next write, so a test turns
  /// this off to let the phone agree again.
  bool refusing = true;

  /// Whether the refused key makes the phone's storage fail outright.
  ///
  /// A phone whose storage has failed does not always say no: the write can
  /// come back as an error instead of a refusal. Both mean the same thing to
  /// the arrival switch — the record was not kept.
  bool throwing = false;

  /// How long the phone takes to answer a write of the refused key.
  ///
  /// The phone's storage is a channel to the operating system, so a write
  /// takes a turn of the event loop and not a moment. A test that stands in
  /// for a phone that refuses must wait that long too, or the write is
  /// answered before anything watching the record has had its turn.
  final Duration? delay;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (refusing && key.endsWith(refusedKeySuffix)) {
      if (delay != null) await Future<void>.delayed(delay!);
      if (throwing) throw PlatformException(code: 'storage_failed');
      return false;
    }
    return super.setValue(valueType, key, value);
  }
}

/// The preferences as Windows keeps them: a map in memory, written whole to a
/// file. A write changes the map before the file, so one that fails stays in
/// the map, and the next write of any key puts it in the file.
class CachedFilePreferencesStore extends InMemorySharedPreferencesStore {
  CachedFilePreferencesStore() : super.empty();

  /// What the file holds: all that a restarted app reads.
  Map<String, Object> file = {};

  /// How many of the next writes do not reach the file.
  int failingWrites = 0;

  /// Whether a failing write throws rather than answering false.
  bool throwing = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    await super.setValue(valueType, key, value);
    if (failingWrites > 0) {
      failingWrites--;
      if (throwing) throw PlatformException(code: 'storage_failed');
      return false;
    }
    file = await getAll();
    return true;
  }
}
