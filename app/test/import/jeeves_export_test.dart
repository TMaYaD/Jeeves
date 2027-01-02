import 'dart:convert';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jeeves/database/gtd_database.dart';
import 'package:jeeves/import/import_progress.dart';
import 'package:jeeves/import/jeeves_export.dart';
import 'package:jeeves/import/nirvana_local_import.dart';
import 'package:jeeves/import/nirvana_parser.dart' show ParseError;
import 'package:jeeves/providers/database_provider.dart';
import 'package:jeeves/providers/import_provider.dart';
import 'package:jeeves/services/export_service.dart';
import 'package:jeeves/sync/domain_op_capture.dart'
    show NoopDomainOpCapture, RecordingDomainOpCapture;
import 'package:jeeves/sync/hlc.dart';
import 'package:jeeves/sync/host/hosted_capture.dart';
import 'package:jeeves/sync/ids.dart' show startsAfterIdFor;

import '../test_helpers.dart';

const _userId = 'alice';

GtdDatabase _openInMemory({RecordingDomainOpCapture? recorder}) => GtdDatabase(
      NativeDatabase.memory(),
      opCapture: recorder ?? const NoopDomainOpCapture(),
    );

/// Whole-second UTC instant, so the value survives whichever datetime storage
/// mode the store uses without a truncation surprise in the assertions.
DateTime _utc(int day, int hour, int minute, int second) =>
    DateTime.utc(2026, 7, day, hour, minute, second);

/// Seeds one representative row in every exported collection, exercising
/// instants, TEXT timestamps, nulls, booleans, and every junction. A
/// `user_preferences` row is seeded too — it must NOT appear in an export.
Future<void> _seed(GtdDatabase db, {String userId = _userId}) async {
  // --- tags: one of every discriminator ---
  await db.into(db.tags).insert(TagsCompanion(
      id: const Value('tag-label'),
      name: const Value('urgent-this-week'),
      color: const Value('#ff0000'),
      type: const Value('context'),
      userId: Value(userId)));
  await db.into(db.tags).insert(TagsCompanion(
      id: const Value('tag-area'),
      name: const Value('Health'),
      type: const Value('area'),
      userId: Value(userId)));
  await db.into(db.tags).insert(TagsCompanion(
      id: const Value('tag-project'),
      name: const Value('Quarterly plan'),
      type: const Value('project'),
      userId: Value(userId)));
  await db.into(db.tags).insert(TagsCompanion(
      id: const Value('tag-person'),
      name: const Value('Trixy'),
      type: const Value('person'),
      userId: Value(userId)));

  // --- a Project, and the Outcome below that is in it ---
  await db.into(db.projects).insert(ProjectsCompanion(
      id: const Value('project-1'),
      userId: Value(userId),
      name: const Value('Move house'),
      lastUsedAt: const Value('2026-07-28T05:00:00.000Z'),
      createdAt: Value(_utc(28, 5, 0, 0))));

  // --- todos: a next Outcome with instants, and a done maybe Outcome ---
  await db.into(db.todos).insert(TodosCompanion(
      id: const Value('todo-next'),
      title: const Value('Draft the hiring plan'),
      notes: const Value('Two paragraphs, no more'),
      priority: const Value(2),
      dueDate: Value(_utc(30, 9, 0, 0)),
      createdAt: Value(_utc(28, 5, 12, 3)),
      updatedAt: Value(_utc(28, 6, 0, 0)),
      intent: const Value('next'),
      timeEstimate: const Value(30),
      energyLevel: const Value('medium'),
      captureSource: const Value('manual'),
      userId: Value(userId),
      lastClarifiedAt: Value(_utc(28, 6, 0, 0)),
      projectId: const Value('project-1')));
  await db.into(db.todos).insert(TodosCompanion(
      id: const Value('todo-done'),
      title: const Value('Renew passport'),
      notes: const Value.absent(),
      createdAt: Value(_utc(20, 8, 0, 0)),
      doneAt: const Value('2026-07-27T10:00:00.000Z'),
      intent: const Value('maybe'),
      userId: Value(userId)));

  // --- captures: an Inbox one (unclarified) and a clarified one ---
  await db.into(db.captures).insert(CapturesCompanion(
      id: const Value('cap-inbox'),
      title: const Value('random thought'),
      captureSource: const Value('voice'),
      createdAt: Value(_utc(28, 7, 0, 0)),
      userId: Value(userId)));
  await db.into(db.captures).insert(CapturesCompanion(
      id: const Value('cap-clarified'),
      title: const Value('call the dentist'),
      createdAt: Value(_utc(26, 7, 0, 0)),
      clarifiedAt: Value(_utc(27, 9, 0, 0)),
      userId: Value(userId)));

  // --- the named places and time windows an Action may point at ---
  await db.into(db.places).insert(PlacesCompanion(
      id: const Value('place-1'),
      userId: Value(userId),
      kind: const Value('named'),
      name: const Value('Hardware store'),
      latitudeMicrodegrees: const Value(52000000),
      longitudeMicrodegrees: const Value(13000000),
      radiusMeters: const Value(300),
      createdAt: Value(_utc(28, 4, 0, 0))));
  await db.into(db.timeWindows).insert(TimeWindowsCompanion(
      id: const Value('tw-1'),
      userId: Value(userId),
      name: const Value('Store hours'),
      hours: const Value('[{"day":1,"start":"11:00","end":"20:00"}]'),
      createdAt: Value(_utc(28, 4, 1, 0))));

  // --- actions: a current and a planned, on the next Outcome ---
  await db.into(db.actions).insert(ActionsCompanion(
      id: const Value('act-current'),
      outcomeId: const Value('todo-next'),
      userId: Value(userId),
      actionText: const Value('write the intro'),
      role: const Value('current'),
      energyLevel: const Value('low'),
      timeEstimate: const Value(15),
      placeId: const Value('place-1'),
      timeWindowId: const Value('tw-1'),
      createdAt: Value(_utc(28, 5, 30, 0))));
  await db.into(db.actions).insert(ActionsCompanion(
      id: const Value('act-planned'),
      outcomeId: const Value('todo-next'),
      userId: Value(userId),
      actionText: const Value('circulate for review'),
      role: const Value('planned'),
      position: const Value(0),
      createdAt: Value(_utc(28, 5, 31, 0))));

  // --- focus session (open), a time log, and the plan/disposition junctions ---
  await db.into(db.focusSessions).insert(FocusSessionsCompanion(
      id: const Value('fs-1'),
      userId: Value(userId),
      startedAt: const Value('2026-07-28T08:00:00.000Z'),
      currentTaskId: const Value('todo-next')));
  await db.into(db.timeLogs).insert(TimeLogsCompanion(
      id: const Value('tl-1'),
      userId: Value(userId),
      taskId: const Value('todo-next'),
      actionId: const Value('act-current'),
      startedAt: const Value('2026-07-28T08:05:00.000Z'),
      endedAt: const Value('2026-07-28T08:30:00.000Z'),
      focusSessionId: const Value('fs-1')));
  await db.into(db.sprints).insert(SprintsCompanion(
      id: const Value('sp-1'),
      userId: Value(userId),
      actionId: const Value('act-current'),
      startedAt: const Value('2026-07-28T08:05:00.000Z'),
      endedAt: const Value('2026-07-28T08:25:00.000Z'),
      plannedDurationMinutes: const Value(20)));

  // --- junctions ---
  await db.into(db.todoTags).insert(TodoTagsCompanion(
      id: const Value('tt-1'),
      todoId: const Value('todo-next'),
      tagId: const Value('tag-project'),
      userId: Value(userId)));
  await db.into(db.captureOutcomes).insert(CaptureOutcomesCompanion(
      id: const Value('co-1'),
      captureId: const Value('cap-clarified'),
      outcomeId: const Value('todo-done'),
      createdAt: Value(_utc(27, 9, 0, 0)),
      userId: Value(userId)));
  await db.into(db.captureTags).insert(CaptureTagsCompanion(
      id: const Value('ct-1'),
      captureId: const Value('cap-inbox'),
      tagId: const Value('tag-label'),
      userId: Value(userId)));
  await db.into(db.focusSessionTasks).insert(FocusSessionTasksCompanion(
      id: const Value('fst-1'),
      focusSessionId: const Value('fs-1'),
      taskId: const Value('todo-next'),
      position: const Value(0),
      disposition: const Value('rollover'),
      userId: Value(userId)));
  await db.into(db.focusSessionDispositions).insert(
      FocusSessionDispositionsCompanion(
          id: const Value('fsd-1'),
          focusSessionId: const Value('fs-1'),
          taskId: const Value('todo-done'),
          disposition: const Value('maybe'),
          userId: Value(userId)));

  // --- the Bypassed Outcome rows ---
  await db.into(db.focusSessionPlanningBypasses).insert(
      FocusSessionPlanningBypassesCompanion(
          id: const Value('fspb-1'),
          focusSessionId: const Value('fs-1'),
          taskId: const Value('todo-done'),
          recordedAt: Value(_utc(28, 8, 0, 0)),
          userId: Value(userId)));
  await db.into(db.focusSessionReschedules).insert(
      FocusSessionReschedulesCompanion(
          id: const Value('fsr-1'),
          focusSessionId: const Value('fs-1'),
          taskId: const Value('todo-next'),
          recordedAt: Value(_utc(28, 8, 10, 0)),
          userId: Value(userId)));
  await db.into(db.outcomeBypassDecisions).insert(OutcomeBypassDecisionsCompanion(
      id: const Value('osd-1'),
      taskId: const Value('todo-done'),
      decision: const Value('maybe'),
      decidedAt: Value(_utc(28, 9, 0, 0)),
      userId: Value(userId)));
  await db.into(db.outcomeStartsAfter).insert(OutcomeStartsAfterCompanion(
      id: Value(startsAfterIdFor('todo-next', 'todo-done')),
      outcomeId: const Value('todo-next'),
      startsAfterOutcomeId: const Value('todo-done'),
      linkedAt: const Value('2026-07-28T06:30:00.000Z'),
      userId: Value(userId)));

  // --- a preference: MUST be excluded from the export ---
  await db.into(db.userPreferences).insert(UserPreferencesCompanion(
      id: const Value('pref-1'),
      userId: Value(userId),
      key: const Value('clarify_mode'),
      value: const Value('"nToM"'),
      updatedAt: const Value('2026-07-28T00:00:00.000Z')));
}

void main() {
  setUpAll(() {
    configureSqliteForTests();
    // Each case opens a source and a restored store; separate in-memory
    // executors make the shared-executor race the warning guards against
    // impossible here.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  group('detection', () {
    test('recognises a Jeeves export and rejects Nirvana / CSV', () async {
      final db = _openInMemory();
      addTearDown(db.close);
      await _seed(db);
      final json =
          encodeJeevesExportJson(await buildJeevesExport(db: db, userId: _userId));

      expect(isJeevesExport(json), isTrue);
      // Nirvana JSON is a bare list; CSV is not JSON at all.
      expect(isJeevesExport('[{"name":"x","type":0,"state":1}]'), isFalse);
      expect(isJeevesExport('NAME,TYPE,STATE\nBuy milk,task,next'), isFalse);
      expect(isJeevesExport('not json'), isFalse);
    });
  });

  group('export contents', () {
    test('carries GTD collections but never user_preferences', () async {
      final db = _openInMemory();
      addTearDown(db.close);
      await _seed(db);

      final doc = await buildJeevesExport(db: db, userId: _userId);
      final collections = doc[jeevesExportCollectionsKey] as Map;

      expect(doc[jeevesExportEnvelopeKey], jeevesExportVersion);
      for (final name in jeevesExportCollections) {
        expect(collections.containsKey(name), isTrue, reason: 'missing $name');
      }
      expect(collections.containsKey('user_preferences'), isFalse);
      // Instants are the canonical three-fraction-digit Z spelling.
      final todoNext = (collections['todos'] as List)
          .cast<Map>()
          .firstWhere((r) => r['id'] == 'todo-next');
      expect(todoNext['due_date'], '2026-07-30T09:00:00.000Z');
      expect(todoNext.containsKey('clarified'), isFalse);
      // A TEXT timestamp passes through untouched.
      final todoDone = (collections['todos'] as List)
          .cast<Map>()
          .firstWhere((r) => r['id'] == 'todo-done');
      expect(todoDone['done_at'], '2026-07-27T10:00:00.000Z');
      expect(todoDone['notes'], isNull);
    });

    test('only the requested user\'s rows travel', () async {
      final db = _openInMemory();
      addTearDown(db.close);
      await _seed(db, userId: 'alice');
      // A second user's tag in the same store, with a distinct id.
      await db.into(db.tags).insert(TagsCompanion(
          id: const Value('tag-bob'),
          name: const Value('Bob only'),
          type: const Value('label'),
          userId: const Value('bob')));

      final doc = await buildJeevesExport(db: db, userId: 'alice');
      final tags = (doc[jeevesExportCollectionsKey] as Map)['tags'] as List;
      // Alice seeded four tags; Bob's must not be here.
      expect(tags.length, 4);
      expect(tags.cast<Map>().any((t) => t['id'] == 'tag-bob'), isFalse);
    });
  });

  group('round-trip', () {
    test('export → import → export is byte-identical', () async {
      final source = _openInMemory();
      addTearDown(source.close);
      await _seed(source);
      final doc1 = await buildJeevesExport(db: source, userId: _userId);
      final json1 = encodeJeevesExportJson(doc1);

      final restored = _openInMemory();
      addTearDown(restored.close);
      await importJeevesExport(content: json1, userId: _userId, db: restored);

      final doc2 = await buildJeevesExport(db: restored, userId: _userId);
      // Deep equality over the whole document proves every field of every
      // collection round-tripped without loss or reinterpretation.
      expect(json1, encodeJeevesExportJson(doc2));
    });

    test('a file from before Projects imports with no Project', () async {
      final source = _openInMemory();
      addTearDown(source.close);
      await _seed(source);
      final document = jsonDecode(encodeJeevesExportJson(
              await buildJeevesExport(db: source, userId: _userId)))
          as Map<String, dynamic>;
      final collections =
          document[jeevesExportCollectionsKey] as Map<String, dynamic>;
      collections.remove('projects');
      for (final row in collections['todos'] as List) {
        (row as Map<String, dynamic>).remove('project_id');
      }

      final restored = _openInMemory();
      addTearDown(restored.close);
      final result = await importJeevesExport(
          content: jsonEncode(document), userId: _userId, db: restored);

      expect(result.importedCount, 2);
      expect(await restored.select(restored.projects).get(), isEmpty);
      expect(
        (await restored.select(restored.todos).get()).map((t) => t.projectId),
        everyElement(isNull),
      );
    });

    test('restores actual rows into an empty store', () async {
      final source = _openInMemory();
      addTearDown(source.close);
      await _seed(source);
      final json =
          encodeJeevesExportJson(await buildJeevesExport(db: source, userId: _userId));

      final restored = _openInMemory();
      addTearDown(restored.close);
      final result =
          await importJeevesExport(content: json, userId: _userId, db: restored);

      expect(result.importedCount, 2); // two Outcomes
      expect(await restored.select(restored.todos).get(), hasLength(2));
      expect(await restored.select(restored.actions).get(), hasLength(2));
      expect(await restored.select(restored.captures).get(), hasLength(2));
      expect(await restored.select(restored.tags).get(), hasLength(4));
      expect(await restored.select(restored.timeLogs).get(), hasLength(1));
      expect(await restored.select(restored.sprints).get(), hasLength(1));
      expect(await restored.select(restored.focusSessions).get(), hasLength(1));
      expect(await restored.select(restored.todoTags).get(), hasLength(1));
      expect(
          await restored.select(restored.focusSessionTasks).get(), hasLength(1));
      // A preference is never carried, so none is created.
      expect(await restored.select(restored.userPreferences).get(), isEmpty);
    });

    test('a removed Person travels in the export and comes back removed',
        () async {
      final source = _openInMemory();
      addTearDown(source.close);
      await _seed(source);
      await source.tagDao.upsertTag(TagsCompanion(
        id: const Value('tag-person'),
        removedAt: Value(_utc(30, 9, 0, 0)),
      ));

      final json = encodeJeevesExportJson(
          await buildJeevesExport(db: source, userId: _userId));
      final doc = jsonDecode(json) as Map<String, Object?>;
      final tags =
          (doc[jeevesExportCollectionsKey] as Map)['tags'] as List;
      final person = tags.cast<Map<String, Object?>>()
          .firstWhere((t) => t['id'] == 'tag-person');
      expect(person['removed_at'], '2026-07-30T09:00:00.000Z');

      final restored = _openInMemory();
      addTearDown(restored.close);
      await importJeevesExport(content: json, userId: _userId, db: restored);

      final row = (await restored.select(restored.tags).get())
          .firstWhere((t) => t.id == 'tag-person');
      expect(row.removedAt, _utc(30, 9, 0, 0));
    });

    test('re-importing the same export creates no duplicates', () async {
      final source = _openInMemory();
      addTearDown(source.close);
      await _seed(source);
      final json =
          encodeJeevesExportJson(await buildJeevesExport(db: source, userId: _userId));

      final restored = _openInMemory();
      addTearDown(restored.close);
      await importJeevesExport(content: json, userId: _userId, db: restored);
      await importJeevesExport(content: json, userId: _userId, db: restored);

      expect(await restored.select(restored.todos).get(), hasLength(2));
      expect(await restored.select(restored.todoTags).get(), hasLength(1));
      expect(await restored.select(restored.tags).get(), hasLength(4));
    });

    test('a file with retired-type Labels lands them as the stored Label value',
        () async {
      // The second name is over the 100-character limit the typed write
      // enforces: the import must still return its summary.
      final content = jsonEncode({
        jeevesExportEnvelopeKey: jeevesExportVersion,
        jeevesExportCollectionsKey: {
          'tags': [
            {'id': 'a', 'name': 'Home', 'type': 'label', 'user_id': _userId},
            {
              'id': 'b',
              'name': 'x' * 150,
              'type': 'label',
              'user_id': _userId,
            },
          ],
        },
      });
      final restored = _openInMemory();
      addTearDown(restored.close);
      await restored.into(restored.tags).insert(TagsCompanion(
          id: const Value('0-mine'),
          name: const Value('Home'),
          type: const Value('context'),
          userId: const Value(_userId)));

      final result =
          await importJeevesExport(content: content, userId: _userId, db: restored);

      expect(result.failedRecords, isEmpty);
      final live = await restored.select(restored.tags).get();
      expect(live.where((t) => t.type == 'label'), isEmpty);
      expect(live.where((t) => t.name == 'Home'), hasLength(1));
    });

    test('the importing account owns every imported row', () async {
      final source = _openInMemory();
      addTearDown(source.close);
      await _seed(source, userId: 'alice');
      final json =
          encodeJeevesExportJson(await buildJeevesExport(db: source, userId: 'alice'));

      final restored = _openInMemory();
      addTearDown(restored.close);
      await importJeevesExport(content: json, userId: 'bob', db: restored);

      final todos = await restored.select(restored.todos).get();
      expect(todos.map((t) => t.userId).toSet(), {'bob'});
      final links = await restored.select(restored.todoTags).get();
      expect(links.map((l) => l.userId).toSet(), {'bob'});
    });
  });

  group('silent dispatch through the Nirvana entry point', () {
    test('a Jeeves export imported via importNirvanaLocally lands', () async {
      final source = _openInMemory();
      addTearDown(source.close);
      await _seed(source);
      final json =
          encodeJeevesExportJson(await buildJeevesExport(db: source, userId: _userId));

      final restored = _openInMemory();
      addTearDown(restored.close);
      // 'backup.json' — a JSON filename, so Nirvana auto-detection would try the
      // list parser and fail; success proves the envelope sniff routed it to the
      // Jeeves importer instead.
      final result = await importNirvanaLocally(
        bytes: Uint8List.fromList(utf8.encode(json)),
        filename: 'backup.json',
        format: 'auto',
        userId: _userId,
        db: restored,
      );

      expect(result.importedCount, 2);
      expect(await restored.select(restored.todos).get(), hasLength(2));
    });
  });

  group('sync', () {
    test('every imported row authors an op so it reaches other devices',
        () async {
      final source = _openInMemory();
      addTearDown(source.close);
      await _seed(source);
      final json =
          encodeJeevesExportJson(await buildJeevesExport(db: source, userId: _userId));

      final recorder = RecordingDomainOpCapture();
      final restored = _openInMemory(recorder: recorder);
      addTearDown(restored.close);
      await importJeevesExport(content: json, userId: _userId, db: restored);

      final authored = recorder.keys.toSet();
      // At least one op per collection the export carried.
      for (final collection in jeevesExportCollections) {
        expect(
          authored.any((k) => k.startsWith('$collection/')),
          isTrue,
          reason: 'no op authored for $collection',
        );
      }
      // The preference collection authored nothing — it was never exported.
      expect(authored.any((k) => k.startsWith('user_preferences/')), isFalse);
    });

    test('a row that cannot be located is skipped — no local row, and no op',
        () async {
      // A junction whose domain key is unresolvable (a non-String tag_id): the
      // importer can neither locate nor write it, so it must author no op and
      // not count it — otherwise a peer would receive a row this device never
      // kept, and importedCount would overstate.
      final malformed = jsonEncode({
        jeevesExportEnvelopeKey: jeevesExportVersion,
        jeevesExportCollectionsKey: {
          'todos': [
            {
              'id': 'todo-x',
              'title': 'Keep me',
              'created_at': '2026-07-28T05:00:00.000Z',
              'user_id': _userId,
              'intent': 'next',
              'clarified': true,
            }
          ],
          'todo_tags': [
            {
              'id': 'tt-bad',
              'todo_id': 'todo-x',
              'tag_id': 123, // not a String — _identity cannot locate the row
              'user_id': _userId,
            }
          ],
        },
      });

      final recorder = RecordingDomainOpCapture();
      final db = _openInMemory(recorder: recorder);
      addTearDown(db.close);
      final result =
          await importJeevesExport(content: malformed, userId: _userId, db: db);

      // The valid Outcome landed; the unlocatable junction did not.
      expect(await db.select(db.todos).get(), hasLength(1));
      expect(await db.select(db.todoTags).get(), isEmpty);
      // importedCount counts only the Outcome that was actually written, and
      // the junction is reported as skipped rather than vanishing silently.
      expect(result.importedCount, 1);
      expect(result.skippedCount, 1);
      // The op log asserts the Outcome but never the skipped junction.
      final authored = recorder.keys.toSet();
      expect(authored, contains('todos/todo-x'));
      expect(authored.any((k) => k.startsWith('todo_tags/')), isFalse);
    });
  });

  group('a file this build cannot fully read is refused', () {
    // The migration these files exist for is one-shot, so the failure that
    // matters is not an error — it is an import that reports success over a
    // smaller database. Every case here asserts both halves: it throws, and it
    // wrote nothing.

    /// An otherwise-valid one-Outcome export, with [envelope] under the
    /// version key and [extra] merged into its collections.
    String exportWith({
      Object? envelope = jeevesExportVersion,
      Map<String, Object?> extra = const {},
    }) =>
        jsonEncode({
          jeevesExportEnvelopeKey: envelope,
          jeevesExportCollectionsKey: {
            'todos': [
              {
                'id': 'todo-x',
                'title': 'Keep me',
                'created_at': '2026-07-28T05:00:00.000Z',
                'user_id': _userId,
                'intent': 'next',
                'clarified': true,
              }
            ],
            ...extra,
          },
        });

    /// Import [json] into a fresh recording store, expecting a [ParseError]
    /// whose message contains [messageContains], and assert that nothing was
    /// written and no op authored.
    Future<void> expectRefusal(String json, String messageContains) async {
      final recorder = RecordingDomainOpCapture();
      final db = _openInMemory(recorder: recorder);
      addTearDown(db.close);

      await expectLater(
        importJeevesExport(content: json, userId: _userId, db: db),
        throwsA(isA<ParseError>().having(
          (e) => e.message,
          'message',
          contains(messageContains),
        )),
      );

      // Refusal is all-or-nothing: the valid Outcome in the file did not land
      // either, so the user cannot be left holding half a migration.
      expect(await db.select(db.todos).get(), isEmpty);
      expect(recorder.keys, isEmpty);
    }

    test('a collection with no codec and no rename entry — the renamed case',
        () async {
      // Exactly the #715/#716 shape in reverse: a key this build has never
      // heard of, carrying rows. Walking this build's name list would have
      // skipped it as if the collection were empty.
      await expectRefusal(
        exportWith(extra: {
          'outcomes': [
            {'id': 'o-1', 'title': 'Would have vanished', 'user_id': _userId}
          ],
        }),
        'outcomes',
      );
    });

    test('two spellings of one collection, both with rows, are refused',
        () async {
      // A retired name and its current one resolve to the same destination.
      // Keeping one list would silently overwrite the other.
      final db = _openInMemory(recorder: RecordingDomainOpCapture());
      addTearDown(db.close);
      final json = jsonEncode({
        jeevesExportEnvelopeKey: jeevesExportVersion,
        jeevesExportCollectionsKey: {
          'old_todos': [
            {'id': 'a', 'title': 'A', 'user_id': _userId}
          ],
          'todos': [
            {'id': 'b', 'title': 'B', 'user_id': _userId}
          ],
        },
      });
      await expectLater(
        importJeevesExport(
          content: json,
          userId: _userId,
          db: db,
          renames: const {'old_todos': 'todos'},
        ),
        throwsA(isA<ParseError>().having(
            (e) => e.message, 'message', contains('old_todos'))),
      );
      expect(await db.select(db.todos).get(), isEmpty);
    });

    test('an empty second spelling does not hide or lose the populated one',
        () async {
      final db = _openInMemory(recorder: RecordingDomainOpCapture());
      addTearDown(db.close);
      final json = jsonEncode({
        jeevesExportEnvelopeKey: jeevesExportVersion,
        jeevesExportCollectionsKey: {
          'old_todos': [
            {
              'id': 'a',
              'title': 'A',
              'created_at': '2026-07-28T05:00:00.000Z',
              'user_id': _userId,
            }
          ],
          'todos': <Object?>[],
        },
      });
      final result = await importJeevesExport(
        content: json,
        userId: _userId,
        db: db,
        renames: const {'old_todos': 'todos'},
      );
      expect(result.importedCount, 1);
    });

    test('every unplaceable collection is named, not just the first', () async {
      await expectRefusal(
        exportWith(extra: {
          'outcomes': [
            {'id': 'o-1', 'user_id': _userId}
          ],
          'outcome_tags': [
            {'id': 'ot-1', 'user_id': _userId}
          ],
        }),
        'outcome_tags, outcomes',
      );
    });

    test('a collection that is not a list of records — a name this build knows',
        () async {
      // A recognised key whose value is an object, not an array. The lookup
      // succeeds and the value is still unusable, so passing over it drops
      // every record it was meant to carry just as quietly as a rename would.
      await expectRefusal(
        exportWith(extra: {
          'todo_tags': {'id': 'tt-1', 'user_id': _userId},
        }),
        'todo_tags',
      );
    });

    test('a collection that is not a list of records — a name it does not',
        () async {
      // The unrecognised-name path used to test `rows is List && isNotEmpty`,
      // so a non-list value under an unknown key fell through both guards and
      // was ignored in silence.
      await expectRefusal(
        exportWith(extra: {
          'outcomes': {'id': 'o-1', 'user_id': _userId},
        }),
        'outcomes',
      );
    });

    test('a newer format version', () async {
      await expectRefusal(
        exportWith(envelope: jeevesExportVersion + 1),
        'format v${jeevesExportVersion + 1}',
      );
    });

    test('a fractional version is not rounded down into a version we read',
        () async {
      // Truncating would read 1.5 as v1 and import a document that is not in
      // v1 — the guard silently back to being a decoration. A whole-valued
      // double is refused on the same rule: an export writes the version as an
      // integer, so anything else is a file we cannot vouch for.
      for (final envelope in <Object?>[jeevesExportVersion + 0.5, 1.0]) {
        final recorder = RecordingDomainOpCapture();
        final db = _openInMemory(recorder: recorder);
        addTearDown(db.close);
        await expectLater(
          importJeevesExport(
              content: exportWith(envelope: envelope),
              userId: _userId,
              db: db),
          throwsA(isA<ParseError>()),
          reason: 'envelope $envelope must be refused, not truncated',
        );
        expect(await db.select(db.todos).get(), isEmpty,
            reason: 'envelope $envelope wrote rows anyway');
        expect(recorder.keys, isEmpty);
      }
    });

    test('a version that is missing, non-numeric, or nonsense', () async {
      for (final envelope in <Object?>[null, 'one', true, 0, -1]) {
        final recorder = RecordingDomainOpCapture();
        final db = _openInMemory(recorder: recorder);
        addTearDown(db.close);
        await expectLater(
          importJeevesExport(
              content: exportWith(envelope: envelope),
              userId: _userId,
              db: db),
          throwsA(isA<ParseError>()),
          reason: 'envelope $envelope must be refused',
        );
        expect(await db.select(db.todos).get(), isEmpty,
            reason: 'envelope $envelope wrote rows anyway');
      }
    });

    test('the refusal reaches the user through the import surface', () async {
      // The whole point is that the user is told. Drive the real entry point
      // and the real notifier, and assert the message lands in ImportState.
      final db = _openInMemory();
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      final json = exportWith(envelope: jeevesExportVersion + 1);
      await container.read(importNotifierProvider.notifier).importFile(
            Uint8List.fromList(utf8.encode(json)),
            'backup.json',
            'auto',
          );

      final state = container.read(importNotifierProvider);
      expect(state.result, isNull);
      expect(state.error, contains('format v${jeevesExportVersion + 1}'));
      expect(await db.select(db.todos).get(), isEmpty);
    });

    test('an empty unplaceable collection is tolerated, not refused', () async {
      // Nothing to drop, so refusing would only reject a file written by a
      // build that carries a collection this one does not.
      final db = _openInMemory();
      addTearDown(db.close);
      final result = await importJeevesExport(
        content: exportWith(extra: {'outcomes': <Object?>[]}),
        userId: _userId,
        db: db,
      );

      expect(result.importedCount, 1);
      expect(await db.select(db.todos).get(), hasLength(1));
    });

    test('a real export is still accepted unchanged', () async {
      // The guards must not have narrowed what a genuine file may contain.
      final source = _openInMemory();
      addTearDown(source.close);
      await _seed(source);
      final json = encodeJeevesExportJson(
          await buildJeevesExport(db: source, userId: _userId));

      final restored = _openInMemory();
      addTearDown(restored.close);
      final result =
          await importJeevesExport(content: json, userId: _userId, db: restored);

      expect(result.importedCount, 2);
      expect(result.skippedCount, 0);
    });
  });

  group('rows the file carried but this device did not keep are counted', () {
    test('a row with no usable id is skipped and reported', () async {
      final json = jsonEncode({
        jeevesExportEnvelopeKey: jeevesExportVersion,
        jeevesExportCollectionsKey: {
          'todos': [
            {
              'id': 'todo-x',
              'title': 'Keep me',
              'created_at': '2026-07-28T05:00:00.000Z',
              'user_id': _userId,
              'intent': 'next',
              'clarified': true,
            },
            {'title': 'No id at all', 'user_id': _userId},
            'not even a row',
          ],
        },
      });

      final db = _openInMemory();
      addTearDown(db.close);
      final result =
          await importJeevesExport(content: json, userId: _userId, db: db);

      expect(result.importedCount, 1);
      // Previously these two vanished behind a zero skippedCount, so the
      // summary read as a clean import of a file it had not fully taken.
      expect(result.skippedCount, 2);
      expect(await db.select(db.todos).get(), hasLength(1));
    });

  });

  group('the rename table', () {
    // The table is empty until the #715/#716 vocabulary rename lands. These
    // guard its shape so the entries that rename adds cannot be malformed, and
    // pin the resolver the importer routes every key through.

    test('resolves current names to themselves and strangers to null', () {
      for (final name in jeevesExportCollections) {
        expect(resolveJeevesExportCollection(name), name);
      }
      expect(resolveJeevesExportCollection('outcomes'), isNull);
      // A real collection, but never exported — so not placeable from a file.
      expect(resolveJeevesExportCollection('user_preferences'), isNull);
      expect(resolveJeevesExportCollection(''), isNull);
    });

    test('every entry retires a name and targets a live collection', () {
      jeevesExportCollectionRenames.forEach((oldName, newName) {
        expect(jeevesExportCollections, contains(newName),
            reason: '$oldName renames to $newName, which no build carries');
        expect(jeevesExportCollections, isNot(contains(oldName)),
            reason: '$oldName is still a live collection, so it is not a '
                'rename — the entry would shadow the real one');
        expect(resolveJeevesExportCollection(oldName), newName);
      });
    });

    test('a rename is only ever reachable behind a version bump', () {
      // A renamed key can only appear in a file older than the rename, and the
      // rename is a breaking change to the keys — so a build that carries
      // entries must read more than one format version.
      if (jeevesExportCollectionRenames.isNotEmpty) {
        expect(jeevesExportVersion, greaterThan(1));
      }
    });
  });

  group('the export action (real container, real store)', () {
    test('ExportService.buildJson yields an export that imports back', () async {
      // Drive the exact call the developer-options Export item triggers, through
      // a real ProviderContainer over a real database — no mocks. The only piece
      // not exercised here is the FilePicker.saveFile platform channel, which is
      // the thin untestable shell (as the Import-from-Nirvana screen's picker is).
      final db = _openInMemory();
      addTearDown(db.close);
      // currentUserIdProvider defaults to 'local', so seed that user.
      await _seed(db, userId: 'local');

      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      final json = await container.read(exportServiceProvider).buildJson();
      expect(isJeevesExport(json), isTrue);

      final restored = _openInMemory();
      addTearDown(restored.close);
      final result =
          await importJeevesExport(content: json, userId: 'local', db: restored);
      expect(result.importedCount, 2);
      expect(await restored.select(restored.todos).get(), hasLength(2));
      expect(await restored.select(restored.tags).get(), hasLength(4));
    });
  });

  // The import is how a user gets their data back, so it has to *finish*:
  // say where it is, set aside what it cannot take, and say what it left out.
  //
  // Before this, one record the store would not hold stopped the whole file
  // with an error that named neither the record nor its position — and since
  // the file was read in the same order every time, every re-run stopped at
  // the same record. The user saw an import that ran, and ran, and never
  // finished: the symptom this group exists to end.
  group('an import that finishes', () {
    /// A file of [outcomeCount] Outcomes, [tagCount] Tags, and one junction
    /// per Outcome — the shape a real export has.
    String fileOf({required int outcomeCount, required int tagCount}) =>
        jsonEncode({
          jeevesExportEnvelopeKey: jeevesExportVersion,
          jeevesExportCollectionsKey: {
            'tags': [
              for (var i = 0; i < tagCount; i++)
                {
                  'id': 'tag-$i',
                  'name': 'tag $i',
                  'type': 'context',
                  'user_id': _userId,
                }
            ],
            'todos': [
              for (var i = 0; i < outcomeCount; i++)
                {
                  'id': 'todo-$i',
                  'title': 'Outcome $i',
                  'notes': 'Notes for outcome $i',
                  'created_at': '2026-07-28T05:00:00.000Z',
                  'updated_at': '2026-07-28T05:00:00.000Z',
                  'user_id': _userId,
                  'intent': 'next',
                }
            ],
            'todo_tags': [
              for (var i = 0; i < outcomeCount; i++)
                {
                  'id': 'tt-$i',
                  'todo_id': 'todo-$i',
                  'tag_id': 'tag-${i % tagCount}',
                  'user_id': _userId,
                }
            ],
          },
        });

    test('a file with a thousand records lands, and says how far it got',
        () async {
      // A thousand records is a real person's data, and it spans several
      // batches — the shape the import has to survive at.
      const outcomeCount = 400;
      const tagCount = 400;
      final content = fileOf(outcomeCount: outcomeCount, tagCount: tagCount);

      final recorder = RecordingDomainOpCapture();
      final db = _openInMemory(recorder: recorder);
      addTearDown(db.close);

      final reports = <ImportProgress>[];
      final stopwatch = Stopwatch()..start();
      await importJeevesExport(
        content: content,
        userId: _userId,
        db: db,
        onProgress: reports.add,
      );
      stopwatch.stop();

      // The import finished, and finished inside a budget: an import whose
      // cost grows with the file is fine, an import that does not come back
      // is not. (The suite's own 60s per-test budget is the outer bound;
      // this is the claim about the work itself.)
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 45)),
          reason: 'a thousand records took ${stopwatch.elapsed}');

      // Everything landed — no duplicates, nothing lost.
      expect(await db.select(db.todos).get(), hasLength(outcomeCount));
      expect(await db.select(db.tags).get(), hasLength(tagCount));
      expect(await db.select(db.todoTags).get(), hasLength(outcomeCount));

      // And the import said where it was, the whole way: the reports only
      // ever move forward, and the last one is the end of the file.
      expect(reports, isNotEmpty);
      for (var i = 1; i < reports.length; i++) {
        expect(reports[i].processedRows,
            greaterThanOrEqualTo(reports[i - 1].processedRows),
            reason: 'progress went backwards');
      }
      expect(reports.last.processedRows, reports.last.totalRows);
      expect(reports.last.totalRows, outcomeCount + tagCount + outcomeCount);
      expect(reports.last.fraction, 1);
    });

    test('a record the store will not take is named, and the rest lands',
        () async {
      // A record with no created_at: the column is NOT NULL, so the store
      // will not take it. That is the shape a bad record in a real file has
      // — a value this build cannot hold.
      final content = jsonEncode({
        jeevesExportEnvelopeKey: jeevesExportVersion,
        jeevesExportCollectionsKey: {
          'todos': [
            {
              'id': 'todo-good',
              'title': 'Keep me',
              'created_at': '2026-07-28T05:00:00.000Z',
              'user_id': _userId,
              'intent': 'next',
            },
            {
              'id': 'todo-bad',
              'title': 'No created_at here',
              'user_id': _userId,
              'intent': 'next',
            },
          ],
        },
      });

      final recorder = RecordingDomainOpCapture();
      final db = _openInMemory(recorder: recorder);
      addTearDown(db.close);

      final result = await importJeevesExport(
        content: content,
        userId: _userId,
        db: db,
      );

      // The import finished — it did not stop at the bad record.
      expect(await db.select(db.todos).get(), hasLength(1));
      expect(result.importedCount, 1);

      // And it named the record it left out, and why.
      expect(result.failedRecords, hasLength(1));
      expect(result.failedRecords.single.record, 'todos/todo-bad');
      expect(result.failedRecords.single.reason, contains('created_at'),
          reason: 'the reason must point at the value the store refused');

      // The bad record is not on the op log either: a record this device
      // did not keep is never asserted to the other devices.
      expect(recorder.keys, isNot(contains('todos/todo-bad')));
      expect(recorder.keys, contains('todos/todo-good'));
    });

    test('a time window whose hours the app cannot read is named, and not '
        'written', () async {
      // The store would take any text in the hours column, but the app
      // cannot read hours that are not a valid set of hours: the window
      // would be dead here, and dead on every other device the import
      // syncs it to. The DAO refuses such hours on a write, and the import
      // refuses them the same way.
      final content = jsonEncode({
        jeevesExportEnvelopeKey: jeevesExportVersion,
        jeevesExportCollectionsKey: {
          'time_windows': [
            {
              'id': 'tw-good',
              'name': 'Store hours',
              'hours': '[{"day":1,"start":"11:00","end":"20:00"}]',
              'created_at': '2026-07-28T05:00:00.000Z',
              'user_id': _userId,
            },
            {
              'id': 'tw-bad',
              'name': 'Broken hours',
              'hours': '[{"day":1,"start":"25:00","end":"26:00"}]',
              'created_at': '2026-07-28T05:00:00.000Z',
              'user_id': _userId,
            },
          ],
        },
      });

      final recorder = RecordingDomainOpCapture();
      final db = _openInMemory(recorder: recorder);
      addTearDown(db.close);

      final result = await importJeevesExport(
        content: content,
        userId: _userId,
        db: db,
      );

      // The readable window landed; the unreadable one did not.
      final windows = await db.select(db.timeWindows).get();
      expect([for (final window in windows) window.id], ['tw-good']);

      // And it was named, with the reason.
      expect(result.failedRecords, hasLength(1));
      expect(result.failedRecords.single.record, 'time_windows/tw-bad');
      expect(result.failedRecords.single.reason, contains('hours'),
          reason: 'the reason must point at the value that was refused');

      // And it is not on the op log: a record this device did not keep is
      // never asserted to the other devices.
      expect(recorder.keys, isNot(contains('time_windows/tw-bad')));
      expect(recorder.keys, contains('time_windows/tw-good'));
    });

    test('a place whose point is off the globe is named, and not written',
        () async {
      // The store would take any integer in the coordinate columns, but a
      // point off the globe is not a place: the app cannot read it, so the
      // Action that points at it would silently lose its place — here, and
      // on every other device the import syncs it to. The DAO refuses such
      // a point on a write, and the import refuses it the same way.
      final content = jsonEncode({
        jeevesExportEnvelopeKey: jeevesExportVersion,
        jeevesExportCollectionsKey: {
          'places': [
            {
              'id': 'place-good',
              'name': 'Hardware store',
              'kind': 'named',
              'latitude_microdegrees': 52000000,
              'longitude_microdegrees': 13000000,
              'radius_meters': 300,
              'created_at': '2026-07-28T05:00:00.000Z',
              'user_id': _userId,
            },
            {
              'id': 'place-off-globe',
              'name': 'Nowhere',
              'kind': 'named',
              'latitude_microdegrees': 91000000,
              'longitude_microdegrees': 13000000,
              'radius_meters': 300,
              'created_at': '2026-07-28T05:00:00.000Z',
              'user_id': _userId,
            },
            {
              'id': 'place-off-globe-longitude',
              'name': 'Nowhere else',
              'kind': 'named',
              'latitude_microdegrees': 52000000,
              'longitude_microdegrees': 181000000,
              'radius_meters': 300,
              'created_at': '2026-07-28T05:00:00.000Z',
              'user_id': _userId,
            },
          ],
        },
      });

      final recorder = RecordingDomainOpCapture();
      final db = _openInMemory(recorder: recorder);
      addTearDown(db.close);

      final result = await importJeevesExport(
        content: content,
        userId: _userId,
        db: db,
      );

      // The readable place landed; the two off the globe did not.
      final places = await db.select(db.places).get();
      expect([for (final place in places) place.id], ['place-good']);

      // And each was named, with the reason.
      expect(result.failedRecords, hasLength(2));
      expect(
        [for (final failure in result.failedRecords) failure.record],
        containsAll([
          'places/place-off-globe',
          'places/place-off-globe-longitude',
        ]),
      );
      for (final failure in result.failedRecords) {
        expect(failure.reason, contains('point'),
            reason: 'the reason must point at the value that was refused');
      }

      // And they are not on the op log: a record this device did not keep
      // is never asserted to the other devices.
      expect(recorder.keys, isNot(contains('places/place-off-globe')));
      expect(recorder.keys, isNot(contains('places/place-off-globe-longitude')));
      expect(recorder.keys, contains('places/place-good'));
    });

    test('the failures reach the user through the import surface', () async {
      // The whole point is that the user is told. Drive the real entry point
      // and the real notifier: the import finishes, and what it left out
      // arrives in the state the screen reads.
      final db = _openInMemory();
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      final content = jsonEncode({
        jeevesExportEnvelopeKey: jeevesExportVersion,
        jeevesExportCollectionsKey: {
          'todos': [
            {
              'id': 'todo-good',
              'title': 'Keep me',
              'created_at': '2026-07-28T05:00:00.000Z',
              'user_id': 'local',
              'intent': 'next',
            },
            {
              'id': 'todo-bad',
              'title': 'No created_at here',
              'user_id': 'local',
              'intent': 'next',
            },
          ],
        },
      });

      await container.read(importNotifierProvider.notifier).importFile(
            Uint8List.fromList(utf8.encode(content)),
            'backup.json',
            'auto',
          );

      final state = container.read(importNotifierProvider);
      expect(state.error, isNull,
          reason: 'the import finished; it did not fail');
      expect(state.result != null, isTrue);
      expect(state.result!.failedRecords.single.record, 'todos/todo-bad');
      expect(state.result!.importedCount, 1);
    });

    test('a partial import followed by a re-run completes it, with no '
        'duplicates', () async {
      // What an interruption leaves: the first run saw only part of the file.
      final partial = fileOf(outcomeCount: 100, tagCount: 10);
      final whole = fileOf(outcomeCount: 400, tagCount: 10);

      final db = _openInMemory();
      addTearDown(db.close);

      await importJeevesExport(content: partial, userId: _userId, db: db);
      expect(await db.select(db.todos).get(), hasLength(100));

      await importJeevesExport(content: whole, userId: _userId, db: db);

      // The re-run landed on the rows the first run wrote and completed the
      // rest: every Outcome is there, exactly once.
      final todos = await db.select(db.todos).get();
      expect(todos, hasLength(400));
      expect(todos.map((t) => t.id).toSet(), hasLength(400),
          reason: 'a re-run duplicated a row');
      expect(await db.select(db.todoTags).get(), hasLength(400));
    });
  });

  // The rows and the changes that describe them commit together, so a change
  // the log will not take takes its rows with it. The import has to notice
  // that the row is gone: counting a record whose change never committed
  // reports a record this device did not keep.
  group('a capture that will not stage the log\'s changes', () {
    late GtdDatabase db;

    setUp(() async {
      // The production capture over a real store. Nothing is faked: the
      // outbox refuses one record's change, and the refusal happens where it
      // happens in production — inside the transaction, before the commit.
      final clock = HlcClock(memberIdHex: '0' * 32, nowMs: () => 1700000000000);
      db = GtdDatabase(
        NativeDatabase.memory(),
        opCapture: HostedDomainOpCapture(clock: clock),
      );
      await db.customStatement(
        "CREATE TRIGGER refuse_one_change BEFORE INSERT ON pending_changes "
        "WHEN NEW.change_json LIKE '%\"entity_id\":\"todo-bad\"%' "
        "BEGIN SELECT RAISE(ABORT, 'the outbox refused this change'); END",
      );
    });

    tearDown(() async => db.close());

    test('the batch is taken back, the records are retaken one at a time, '
        'and the count is true', () async {
      final content = jsonEncode({
        jeevesExportEnvelopeKey: jeevesExportVersion,
        jeevesExportCollectionsKey: {
          'todos': [
            {
              'id': 'todo-good',
              'title': 'Keep me',
              'created_at': '2026-07-28T05:00:00.000Z',
              'user_id': _userId,
              'intent': 'next',
            },
            {
              'id': 'todo-bad',
              'title': 'The outbox will not take this one',
              'created_at': '2026-07-28T05:00:00.000Z',
              'user_id': _userId,
              'intent': 'next',
            },
          ],
        },
      });

      final result = await importJeevesExport(
        content: content,
        userId: _userId,
        db: db,
      );

      // The sibling landed. The batch could not be staged whole, so it was
      // taken back and the records retaken one at a time — and one bad record
      // did not take the other down with it.
      final todos = await db.select(db.todos).get();
      expect(todos.map((t) => t.id), ['todo-good']);

      // The record the outbox refused is not here: its change could not be
      // staged, so the row went with it.
      expect(todos.map((t) => t.id), isNot(contains('todo-bad')));

      // And the count says what the store holds: one record imported, not
      // two. The count is taken after the scope commits, so a record that
      // rolled back is never counted.
      expect(result.importedCount, 1);
      expect(result.skippedCount, 0);

      // It is named, so the user knows it is missing.
      expect(result.failedRecords, hasLength(1));
      expect(result.failedRecords.single.record, 'todos/todo-bad');
      expect(result.failedRecords.single.reason, contains('refused'),
          reason: 'the reason must say what the store refused');

      // And the log asserts only the row this device kept: the batch's
      // change for the sibling was rolled back with the batch and staged
      // again by the retry, so it is there exactly once.
      final staged = await db
          .customSelect('SELECT change_json FROM pending_changes')
          .get();
      expect(staged, hasLength(1));
      expect(staged.single.read<String>('change_json'),
          contains('"entity_id":"todo-good"'));
    });
  });
}
