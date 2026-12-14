/// The Follow-up day provider (#1304), over a real in-memory store.
///
/// The Next rule asks whether a wait's Follow-up is due, and that is a
/// question about the user's local calendar day. The day comes from the app
/// clock, so it moves when the clock crosses midnight; a from-date that
/// arrives is the other moment the answer can change, and the boundary tick
/// is what re-reads the Time contexts then.
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/models/time_context.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/time_context_provider.dart';

import '../test_helpers.dart';

const _userId = 'local';

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late ProviderContainer container;
  late DateTime Function() clock;

  void startContainer() {
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      clockProvider.overrideWith((ref) => () => clock()),
    ]);
  }

  setUp(() async {
    db = GtdDatabase(NativeDatabase.memory());
    clock = () => DateTime(2026, 12, 13, 22, 0);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  /// Seeds an Outcome whose current Action carries a from-date of [from].
  Future<void> seedWaitWithFromDate(String id, DateTime from) async {
    final now = DateTime.now();
    await db.into(db.todos).insert(TodosCompanion(
          id: Value(id),
          title: Value('Outcome $id'),
          intent: const Value('next'),
          userId: const Value(_userId),
          createdAt: Value(now),
          updatedAt: Value(now),
        ));
    await seedCurrentAction(db, outcomeId: id, text: 'Chase $id', userId: _userId);
    final action = (await db.actionDao.getCurrentAction(id))!;
    await db.actionDao
        .setTimeContext(action.id, TimeContext.create(fromDate: from));
  }

  test('the day is the local calendar day of the clock', () async {
    startContainer();

    expect(container.read(followUpDayProvider), DateTime(2026, 12, 13));
  });

  test('the clock moving inside a day leaves the day, and the readers, alone',
      () async {
    startContainer();
    final days = <DateTime>[];
    final sub = container.listen(followUpDayProvider, (_, next) {
      days.add(next);
    });
    addTearDown(sub.close);

    clock = () => DateTime(2026, 12, 13, 23, 30);
    // The tick re-reads the Time contexts, so the day is read again — and it
    // is the same day.
    container.invalidate(timeContextBoundaryTickProvider);
    await container.pump();

    expect(days, isEmpty);
    expect(container.read(followUpDayProvider), DateTime(2026, 12, 13));
  });

  test('the day moves when a from-date arrives', () async {
    await seedWaitWithFromDate('o1', DateTime(2026, 12, 14));
    startContainer();
    expect(container.read(followUpDayProvider), DateTime(2026, 12, 13));

    // The clock crosses into the day the from-date names.
    clock = () => DateTime(2026, 12, 14, 0, 5);
    container.invalidate(timeContextBoundaryTickProvider);
    await container.pump();

    expect(container.read(followUpDayProvider), DateTime(2026, 12, 14));
  });
}
