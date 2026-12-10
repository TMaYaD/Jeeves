/// The per-item costs the ceremonies estimate with, learned from the user's
/// own sittings.
///
/// Each completed sitting is stored under its own synced preference key
/// (`ceremony_sitting_pace.<sitting id>`), so two devices that complete
/// sittings offline both keep their own record and every device works out
/// the same costs from the same rows.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/ceremony_item_cost.dart';
import '../models/ceremony_sitting_pace.dart';
import 'synced_preferences_provider.dart';

/// What each kind of item asks, learned from the recorded sittings.
///
/// The defaults apply until the preferences have loaded, and until enough
/// qualifying sittings exist.
final ceremonyItemCostsProvider = Provider<CeremonyItemCosts>((ref) {
  final prefs = ref.watch(syncedPreferencesProvider).asData?.value;
  if (prefs == null) return CeremonyItemCosts.defaults;
  final sittings = <CeremonySittingPace>[];
  for (final entry in prefs.entries) {
    if (!entry.key.startsWith(ceremonySittingPaceKeyPrefix)) continue;
    final id = entry.key.substring(ceremonySittingPaceKeyPrefix.length);
    final sitting = CeremonySittingPace.fromStored(id, entry.value);
    if (sitting != null) sittings.add(sitting);
  }
  return learnCeremonyItemCosts(sittings);
});

/// Records one completed sitting's pace.
///
/// One key per sitting, written once by the device that completed it, so a
/// concurrent sitting on another device never collides with it.
Future<void> recordCeremonySitting(Ref ref, CeremonySittingPace pace) =>
    syncedPrefs(ref).set(ceremonySittingPaceKey(pace.id), pace.toStored());
