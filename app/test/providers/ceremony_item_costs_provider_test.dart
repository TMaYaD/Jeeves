/// Tests for the learned per-item ceremony costs, as the provider reads them
/// from the synced preferences.
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/ceremony_item_cost.dart';
import 'package:jeeves/models/ceremony_sitting_pace.dart';
import 'package:jeeves/providers/ceremony_item_costs_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';

import '../test_helpers.dart';

Map<String, dynamic> _pace({
  required int outcomeCount,
  required int outcomeForegroundMs,
  int captureCount = 5,
  int captureForegroundMs = 5 * 60000,
}) =>
    {
      'ceremony': 'weekly_review',
      'completed_at': DateTime.utc(2026, 1, 1).toIso8601String(),
      'capture_count': captureCount,
      'capture_foreground_ms': captureForegroundMs,
      'outcome_count': outcomeCount,
      'outcome_foreground_ms': outcomeForegroundMs,
    };

void main() {
  setUpAll(configureSqliteForTests);

  late Directory storeDirectory;
  late GtdDatabase db;
  late ProviderContainer container;
  late SyncedPreferencesNotifier prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storeDirectory = await Directory.systemTemp.createTemp('ceremony-costs-');
    db = GtdDatabase(NativeDatabase(File('${storeDirectory.path}/prefs.sqlite')));
    container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    await container.read(syncedPreferencesProvider.future);
    prefs = container.read(syncedPreferencesProvider.notifier);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
    await storeDirectory.delete(recursive: true);
  });

  test('no rows leave the costs at the defaults', () {
    expect(container.read(ceremonyItemCostsProvider), CeremonyItemCosts.defaults);
  });

  test('5 seeded rows are learned', () async {
    for (var index = 0; index < 5; index++) {
      await prefs.set(
        ceremonySittingPaceKey('sitting-$index'),
        _pace(outcomeCount: 5, outcomeForegroundMs: 5 * 5000),
      );
    }
    final costs = container.read(ceremonyItemCostsProvider);
    expect(costs.outcomeCost, const Duration(seconds: 5));
    expect(costs.captureCost, const Duration(minutes: 1));
  });

  test('a malformed row is ignored', () async {
    for (var index = 0; index < 5; index++) {
      await prefs.set(
        ceremonySittingPaceKey('sitting-$index'),
        _pace(outcomeCount: 5, outcomeForegroundMs: 5 * 5000),
      );
    }
    await prefs.set(ceremonySittingPaceKey('broken'), 'nonsense');
    expect(
      container.read(ceremonyItemCostsProvider).outcomeCost,
      const Duration(seconds: 5),
    );
  });

  test('a tombstoned row is ignored', () async {
    for (var index = 0; index < 5; index++) {
      await prefs.set(
        ceremonySittingPaceKey('sitting-$index'),
        _pace(outcomeCount: 5, outcomeForegroundMs: 5 * 5000),
      );
    }
    await prefs.remove(ceremonySittingPaceKey('sitting-0'));
    // Four qualifying sittings are not enough: the default holds.
    expect(
      container.read(ceremonyItemCostsProvider).outcomeCost,
      kOutcomeReviewCost,
    );
  });
}
