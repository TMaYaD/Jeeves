/// The Sublist order (issue #1305).
///
/// The order is one synced preference, `someday_sublist_order`: a JSON list of
/// Tag ids. Ids with no live Sublist are ignored, and a Sublist the order does
/// not mention follows in name order — so a new Sublist appears at the end
/// without a write.
@TestOn('!browser')
library;

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/synced_preferences_provider.dart';
import 'package:jeeves/providers/tags_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

const _userId = 'test-user';

void main() {
  setUpAll(configureSqliteForTests);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  late GtdDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = GtdDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    // Hold a listener: the Sublist stream starts on the first read, and the
    // order provider has to see its emissions.
    container.listen(orderedSublistsProvider, (previous, next) {});
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> sublist(String id, String name) => db.tagDao.upsertTag(
        TagsCompanion(
          id: Value(id),
          name: Value(name),
          type: const Value('sublist'),
          userId: const Value(_userId),
        ),
      );

  Future<void> storeOrder(List<String> ids) async {
    await container.read(syncedPreferencesProvider.future);
    await container
        .read(syncedPreferencesProvider.notifier)
        .set(kSublistOrderPrefKey, ids);
  }

  /// The Sublist names in order, once the read has settled.
  Future<List<String>> namesWhen(List<String> expected) async {
    List<String> names = const [];
    for (var attempt = 0; attempt < 100; attempt++) {
      names = container
          .read(orderedSublistsProvider)
          .map((tag) => tag.name)
          .toList();
      if (names.join('|') == expected.join('|')) return names;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return names;
  }

  test('with no stored order the Sublists are in name order', () async {
    await sublist('books', 'Books to read');
    await sublist('trips', 'Trips to take');
    await sublist('appliances', 'Appliances to buy');

    expect(
      await namesWhen(['Appliances to buy', 'Books to read', 'Trips to take']),
      ['Appliances to buy', 'Books to read', 'Trips to take'],
    );
  });

  test('the stored order comes first', () async {
    await sublist('books', 'Books to read');
    await sublist('trips', 'Trips to take');
    await storeOrder(['trips', 'books']);

    expect(
      await namesWhen(['Trips to take', 'Books to read']),
      ['Trips to take', 'Books to read'],
      reason: 'the order the user set is the order they see',
    );
  });

  test('a Sublist the order does not mention follows, by name', () async {
    await sublist('books', 'Books to read');
    await sublist('trips', 'Trips to take');
    await sublist('appliances', 'Appliances to buy');
    await storeOrder(['trips']);

    expect(
      await namesWhen(['Trips to take', 'Appliances to buy', 'Books to read']),
      ['Trips to take', 'Appliances to buy', 'Books to read'],
    );
  });

  test('an id with no live Sublist is ignored', () async {
    await sublist('books', 'Books to read');
    await sublist('trips', 'Trips to take');
    await storeOrder(['gone', 'trips']);

    expect(
      await namesWhen(['Trips to take', 'Books to read']),
      ['Trips to take', 'Books to read'],
    );
  });
}
