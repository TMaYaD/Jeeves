/// A Folder crosses the wire under the old spelling, and lands as a Folder.
///
/// The app stores a Folder as `folder`. Every released build stores and reads
/// `project`, and a released build that never updates must keep reading the
/// Folders it already has (ADR-0039: skew is permanent), so the wire keeps
/// `project` and the two ends of the translation do the work.
///
/// This is the journey the acceptance criterion asks for: one Device authors a
/// Folder, another Device reads it, and both the wire value and the stored
/// value are checked — a build that only got one of the two right would pass a
/// narrower test.
@TestOn('!browser')
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/sync/collection_codecs.dart'
    show folderTagWireType, tagsCollection;
import 'package:jeeves/sync/ids.dart' show jeevesWorkspaceNamespace;
import 'package:uuid/uuid.dart';

import '../test_helpers.dart';
import 'harness/sim_device.dart';
import 'harness/sim_workspace.dart';

const String _userId = 'sim-user';

String _id(String label) =>
    const Uuid().v5(jeevesWorkspaceNamespace, 'sim/$label');

/// The value the wire holds for [entityId]'s `type` field, as the raw JSON the
/// reduced state stores.
Future<String?> wireType(SimDevice device, String entityId) async {
  final row = await device.database
      .customSelect(
        'SELECT value_json FROM reduced_fields '
        "WHERE collection = ? AND entity_id = ? AND field = 'type'",
        variables: [Variable<String>(tagsCollection), Variable<String>(entityId)],
      )
      .getSingleOrNull();
  return row?.read<String>('value_json');
}

void main() {
  setUpAll(configureSqliteForTests);

  late SimWorkspace workspace;
  late SimDevice a;
  late SimDevice b;

  setUp(() async {
    workspace = await SimWorkspace.create();
    addTearDown(workspace.close);
    a = workspace.a;
    b = workspace.b;
    await workspace.syncAll();
  });

  test('a Folder travels as the wire spelling and is stored as a Folder',
      () async {
    final tagId = _id('folder');
    final outcomeId = _id('outcome');

    await a.domain.tagDao.upsertTag(TagsCompanion(
      id: Value(tagId),
      name: Value('Garden'),
      type: Value(folderTagType),
      userId: const Value(_userId),
    ));
    await a.domain.todoDao.insertOutcome(
      id: outcomeId,
      title: 'Grow tomatoes',
      userId: _userId,
      now: a.clock.asDateTime,
    );
    await a.domain.tagDao.assignTag(outcomeId, tagId, _userId);

    // The op that leaves this Device carries the wire spelling, so a Device
    // on a released build still reads it as its Folder.
    expect(await wireType(a, tagId), '"$folderTagWireType"');
    // ... and the row this Device stores is a Folder.
    final local = await a.domain.select(a.domain.tags).get();
    expect(local.singleWhere((t) => t.id == tagId).type, folderTagType);

    await workspace.syncAll();

    // The other Device stores it as a Folder, and its Folder surfaces see it.
    final remote = await b.domain.select(b.domain.tags).get();
    expect(remote.singleWhere((t) => t.id == tagId).type, folderTagType);
    expect(
      await b.domain.tagDao.watchByType(folderTagType).first,
      hasLength(1),
      reason: 'the Folder surfaces read the stored value',
    );
    // The Outcome's Folder link survives the crossing.
    final links = await b.domain.select(b.domain.todoTags).get();
    expect(
      links.where((l) => l.todoId == outcomeId).map((l) => l.tagId),
      [tagId],
    );
    // The wire value is the same on both Devices: an old build reads it too.
    expect(await wireType(b, tagId), '"$folderTagWireType"');
  });

  test('a Folder that arrives under the wire spelling is stored as a Folder',
      () async {
    // What a Device on a released build authors: an op whose type is the old
    // spelling, with no local row to back it.
    final tagId = _id('old-folder');
    await a.domain.capturing(() async {
      a.domain.opCapture.write(
        collection: tagsCollection,
        entityId: tagId,
        fields: {
          'name': 'Roof',
          'type': folderTagWireType,
          'user_id': _userId,
        },
      );
    });

    await workspace.syncAll();

    final remote = await b.domain.select(b.domain.tags).get();
    expect(remote.singleWhere((t) => t.id == tagId).type, folderTagType);
    expect(
      await b.domain.tagDao.watchByType(folderTagType).first,
      hasLength(1),
    );
  });
}
