/// The user's selected [ClarifyLayout], replicated across devices via the
/// `user_preferences` synced key-value store.
///
/// Reads re-derive from `syncedPreferencesProvider`, so a change made on
/// another device lands without a restart.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/clarify_layout.dart';
import 'synced_preferences_provider.dart';

final clarifyLayoutProvider =
    NotifierProvider<ClarifyLayoutNotifier, ClarifyLayout>(
  ClarifyLayoutNotifier.new,
);

class ClarifyLayoutNotifier extends Notifier<ClarifyLayout> {
  @override
  ClarifyLayout build() {
    ref.listen(syncedPreferencesProvider, (_, next) {
      if (next is AsyncData<SyncedPreferences>) {
        state = _fromPrefs(next.value);
      }
    });
    final current = ref.read(syncedPreferencesProvider).asData?.value;
    return current != null ? _fromPrefs(current) : ClarifyLayout.guided;
  }

  ClarifyLayout _fromPrefs(SyncedPreferences prefs) =>
      ClarifyLayout.fromString(prefs.get<String>(kClarifyLayoutPrefKey));

  Future<void> setLayout(ClarifyLayout layout) async {
    await syncedPrefs(ref).set(kClarifyLayoutPrefKey, layout.name);
    state = layout;
  }
}
