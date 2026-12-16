/// A Sublist's review frequency across devices (issue #1306).
///
/// The frequency and the last-review time are synced preferences, and each
/// Sublist has a key of its own. So two devices that change two different
/// Sublists both keep their change: the rows merge key by key, and neither
/// device's write drops the other's.
///
/// The key itself converging is proved in `convergence_test.dart`. These cases
/// go through the app's own writer and reader, so the user sees the
/// frequency the other device set.
@TestOn('!browser')
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/providers/auth_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/sublist_review_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';
import 'harness/sim_device.dart';
import 'harness/sim_workspace.dart';

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  ProviderContainer appOver(SimDevice device) {
    final c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(device.domain),
    ]);
    c.read(currentUserIdProvider.notifier).setUserId(device.userId);
    addTearDown(c.dispose);
    return c;
  }

  test('the frequency one device sets is the frequency the other reads',
      () async {
    final workspace = await SimWorkspace.create();
    addTearDown(workspace.close);
    final appA = appOver(workspace.a);
    final appB = appOver(workspace.b);
    await appA.read(syncedPreferencesProvider.future);
    await appB.read(syncedPreferencesProvider.future);

    await setSublistReviewEveryWeeks(
        appA.read(syncedPreferencesProvider.notifier), 'books', 4);
    await workspace.syncAll();
    await pumpEventQueue();

    final prefsB = appB.read(syncedPreferencesProvider).asData!.value;
    expect(sublistReviewEveryWeeks(prefsB, 'books'), 4);
  });

  test('two devices changing two Sublists both keep their change', () async {
    final workspace = await SimWorkspace.create();
    addTearDown(workspace.close);
    final appA = appOver(workspace.a);
    final appB = appOver(workspace.b);
    await appA.read(syncedPreferencesProvider.future);
    await appB.read(syncedPreferencesProvider.future);

    // Device A slows one Sublist down; device B stops reviewing another.
    await setSublistReviewEveryWeeks(
        appA.read(syncedPreferencesProvider.notifier), 'books', 4);
    await setSublistReviewEveryWeeks(
        appB.read(syncedPreferencesProvider.notifier), 'trips', kSublistReviewNever);
    await workspace.syncAll();
    await pumpEventQueue();

    for (final app in [appA, appB]) {
      final prefs = app.read(syncedPreferencesProvider).asData!.value;
      expect(sublistReviewEveryWeeks(prefs, 'books'), 4,
          reason: 'the Sublist device A slowed down is slowed down everywhere');
      expect(sublistReviewEveryWeeks(prefs, 'trips'), kSublistReviewNever,
          reason: 'the Sublist device B stopped reviewing is not reviewed '
              'anywhere');
    }
  });

  test('a completed review on one device is a last review on the other',
      () async {
    final workspace = await SimWorkspace.create();
    addTearDown(workspace.close);
    final appA = appOver(workspace.a);
    final appB = appOver(workspace.b);
    await appA.read(syncedPreferencesProvider.future);
    await appB.read(syncedPreferencesProvider.future);

    await stampSublistsReviewed(
        appA.read(syncedPreferencesProvider.notifier),
        ['books'],
        DateTime.utc(2026, 12, 16, 9));
    await workspace.syncAll();
    await pumpEventQueue();

    final prefsB = appB.read(syncedPreferencesProvider).asData!.value;
    expect(sublistLastReviewedAtUtc(prefsB, 'books'), DateTime.utc(2026, 12, 16, 9));
  });
}
