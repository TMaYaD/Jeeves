import 'package:drift/drift.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/collection_codecs.dart';
import 'package:jeeves/sync/ids.dart';

const startsAfterUserId = 'local';
final _at = DateTime.utc(2026, 12, 1, 9);

/// A Project called "Move house" with the id `house`.
Future<void> seedHouse(GtdDatabase db) =>
    db.into(db.projects).insert(ProjectsCompanion(
        id: const Value('house'),
        userId: const Value(startsAfterUserId),
        name: const Value('Move house'),
        createdAt: Value(_at)));

/// An Outcome of `house`, made [minute] minutes in.
Future<void> seedOutcome(
  GtdDatabase db,
  String id,
  String title, {
  int minute = 0,
  String intent = 'next',
  String? doneAt,
  String? projectId = 'house',
}) =>
    db.into(db.todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title),
        userId: const Value(startsAfterUserId),
        createdAt: Value(_at.add(Duration(minutes: minute))),
        lastClarifiedAt: Value(_at),
        intent: Value(intent),
        doneAt: Value(doneAt),
        projectId: Value(projectId)));

/// "[later] starts after [earlier]", written straight to the table as sync
/// leaves it.
Future<void> seedLink(GtdDatabase db, String later, String earlier,
        {int minute = 0}) =>
    db.into(db.outcomeStartsAfter).insert(OutcomeStartsAfterCompanion(
        id: Value(startsAfterIdFor(later, earlier)),
        outcomeId: Value(later),
        startsAfterOutcomeId: Value(earlier),
        linkedAt: Value(encodeInstant(_at.add(Duration(minutes: minute)))!),
        userId: const Value(startsAfterUserId)));

/// The stored links as `later>earlier`, sorted.
Future<List<String>> storedLinks(GtdDatabase db) async => [
      for (final row in await db.select(db.outcomeStartsAfter).get())
        '${row.outcomeId}>${row.startsAfterOutcomeId}',
    ]..sort();

/// The four Outcomes of the design: "Book the van" and "Pack" come before
/// "Hand over the keys".
Future<void> seedMoveHouse(GtdDatabase db) async {
  await seedHouse(db);
  await seedOutcome(db, 'quotes', 'Get quotes', minute: 0);
  await seedOutcome(db, 'pack', 'Pack', minute: 1);
  await seedOutcome(db, 'van', 'Book the van', minute: 2);
  await seedOutcome(db, 'keys', 'Hand over the keys', minute: 3);
}

/// [seedMoveHouse] with the design's links: "Book the van" starts after "Get
/// quotes", and "Hand over the keys" after "Book the van" and "Pack".
Future<void> seedMoveHouse2(GtdDatabase db) async {
  await seedOutcome(db, 'quotes', 'Get quotes', minute: 0);
  await seedOutcome(db, 'pack', 'Pack', minute: 1);
  await seedOutcome(db, 'van', 'Book the van', minute: 2);
  await seedOutcome(db, 'keys', 'Hand over the keys', minute: 3);
  await seedLink(db, 'van', 'quotes', minute: 1);
  await seedLink(db, 'keys', 'van', minute: 2);
  await seedLink(db, 'keys', 'pack', minute: 3);
}
