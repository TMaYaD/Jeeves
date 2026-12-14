/// The estimate ledger's provider: the counted Outcomes read into the two
/// periods (issue #51).
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/providers/clock_provider.dart';
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/estimates_provider.dart';

import '../test_helpers.dart';

const _userId = 'test-user';

void main() {
  setUpAll(configureSqliteForTests);

  late GtdDatabase db;
  late DateTime now;
  late ProviderContainer container;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = GtdDatabase(NativeDatabase.memory());
    now = DateTime.utc(2026, 12, 12, 9);
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => now),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  /// A Done Outcome with an estimate and a stint against it.
  Future<void> seedCounted(
    String id, {
    required DateTime doneAt,
    int estimateMinutes = 30,
    int loggedMinutes = 45,
  }) async {
    await db
        .into(db.todos)
        .insert(
          TodosCompanion(
            id: Value(id),
            title: Value('outcome $id'),
            userId: const Value(_userId),
            timeEstimate: Value(estimateMinutes),
            doneAt: Value(doneAt.toUtc().toIso8601String()),
            createdAt: Value(doneAt),
            updatedAt: Value(doneAt),
          ),
        );
    final started = doneAt.toUtc();
    await db
        .into(db.timeLogs)
        .insert(
          TimeLogsCompanion(
            id: Value('log-$id'),
            userId: const Value(_userId),
            taskId: Value(id),
            startedAt: Value(started.toIso8601String()),
            endedAt: Value(
              started.add(Duration(minutes: loggedMinutes)).toIso8601String(),
            ),
          ),
        );
  }

  Future<void> settle() async {
    container.listen(
      estimatesSummaryProvider,
      (_, _) {},
      fireImmediately: true,
    );
    for (var i = 0; i < 200; i++) {
      final value = container.read(estimatesSummaryProvider);
      if (value.hasValue) return;
      await Future<void>.delayed(Duration.zero);
    }
  }

  test('the counted Outcomes are read from the store', () async {
    await seedCounted('a', doneAt: now.subtract(const Duration(days: 1)));
    await settle();

    final counted = container.read(countedOutcomesProvider).value!;
    expect(counted.length, 1);
    expect(counted.single.outcomeId, 'a');
  });

  test('an empty store reads as an empty ledger', () async {
    await settle();

    final summary = container.read(estimatesSummaryProvider).value!;
    expect(summary.hasEverCountedOutcome, isFalse);
    expect(summary.isEmpty, isTrue);
  });

  test('the last seven days and the last thirty days are read apart', () async {
    await seedCounted('recent', doneAt: now.subtract(const Duration(days: 2)));
    await seedCounted('older', doneAt: now.subtract(const Duration(days: 20)));
    await settle();

    final summary = container.read(estimatesSummaryProvider).value!;
    expect(summary.last7Days.figure.outcomeCount, 1);
    expect(summary.last30Days.figure.outcomeCount, 2);
    expect(summary.hasEverCountedOutcome, isTrue);
    expect(summary.isEmpty, isFalse);
  });

  test('an Outcome from long ago is still a measured Outcome', () async {
    await seedCounted(
      'ancient',
      doneAt: now.subtract(const Duration(days: 400)),
    );
    await settle();

    final summary = container.read(estimatesSummaryProvider).value!;
    expect(summary.hasEverCountedOutcome, isTrue);
    expect(summary.isEmpty, isTrue);
  });
}
