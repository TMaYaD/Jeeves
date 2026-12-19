import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/clarify_layout.dart';
import 'package:jeeves/providers/clarify_layout_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

ProviderContainer _container() {
  final db = GtdDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final container = ProviderContainer(
    overrides: [databaseProvider.overrideWithValue(db)],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  setUpAll(configureSqliteForTests);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('defaults to guided when nothing is persisted', () async {
    final container = _container();
    expect(container.read(clarifyLayoutProvider), ClarifyLayout.guided);

    await container.read(syncedPreferencesProvider.future);
    await Future<void>.delayed(Duration.zero);

    expect(container.read(clarifyLayoutProvider), ClarifyLayout.guided);
  });

  test('setLayout updates state and persists under the wire key', () async {
    final container = _container();
    await container.read(syncedPreferencesProvider.future);

    await container
        .read(clarifyLayoutProvider.notifier)
        .setLayout(ClarifyLayout.allOnOneScreen);

    expect(container.read(clarifyLayoutProvider), ClarifyLayout.allOnOneScreen);
    expect(
      container
          .read(syncedPreferencesProvider)
          .asData!
          .value
          .get<String>('clarify_layout'),
      'allOnOneScreen',
    );
  });

  test('re-derives when synced preferences change (another device)', () async {
    final container = _container();
    await container.read(syncedPreferencesProvider.future);
    expect(container.read(clarifyLayoutProvider), ClarifyLayout.guided);

    await container
        .read(syncedPreferencesProvider.notifier)
        .set('clarify_layout', 'allOnOneScreen');
    await Future<void>.delayed(Duration.zero);

    expect(container.read(clarifyLayoutProvider), ClarifyLayout.allOnOneScreen);
  });

  test('an unrecognised persisted value reads as guided', () async {
    final container = _container();
    await container.read(syncedPreferencesProvider.future);
    await container
        .read(syncedPreferencesProvider.notifier)
        .set('clarify_layout', 'someFutureLayout');
    await Future<void>.delayed(Duration.zero);

    expect(container.read(clarifyLayoutProvider), ClarifyLayout.guided);
  });
}
