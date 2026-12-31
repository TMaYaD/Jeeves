/// On-device Nirvana import: converts parsed items and writes them to the
/// local Drift database via [TagDao], [TodoDao] and [CaptureDao].
///
/// **Every write goes through a DAO**, so every imported entity describes itself
/// on the op-log seam and therefore syncs (issue #610). Raw `into(...)`/`update`
/// statements here would commit rows that author nothing — an import a peer
/// could never see.
///
/// **A batch is the transaction and the capturing scope.**
/// [nirvanaImportTaskBatchSize] tasks commit their rows and author their ops
/// together, then the next batch opens a fresh scope; the folder-tag prologue
/// is a scope of its own. The import is
/// *not* all-or-nothing across the file, deliberately: `GtdDatabase.capturing`
/// emits only after its transaction commits, and until each op is signed and
/// queued it lives only in memory, so one whole-file scope would leave a
/// multi-thousand-op import minutes of post-commit exposure in which a kill
/// loses every op while keeping every row — unrecoverably, since the
/// initial-upload marker would already be set. Per-batch scopes make an
/// interruption a *partial* import instead: item ids are deterministic
/// ([_deterministicTodoId], `todoTagIdFor`), so re-running the same export
/// converges on the same entities and completes what was left. Nothing surfaces
/// that state to the user yet (issue #642).
///
/// A consequence worth stating: the prologue commits folder tags before any
/// task batch, so an interruption between them leaves Tags with no Tasks. That
/// is harmless — an empty Tag converges on peers like any other entity — and it
/// resolves on the re-run.
///
/// This module has no dependency on [ApiService] and requires no network
/// access, so it works for unauthenticated offline users.
library;

import 'dart:convert';

import 'package:drift/drift.dart';
import '../utils/uuid.dart';
import 'package:uuid/enums.dart' show Namespace;

import '../database/gtd_database.dart';
import '../models/intent.dart';
import 'import_progress.dart';
import 'jeeves_export.dart' show isJeevesExport, importJeevesExport;
import 'nirvana_item.dart';
import 'nirvana_parser.dart';

/// Tasks per capturing scope — and therefore per transaction, and per burst of
/// authored ops.
///
/// Public because it is an observable property of the import rather than an
/// internal tuning knob: it is the granularity at which an interrupted import
/// stops, so the interruption/resume tests assert against it instead of
/// hard-coding a second copy of the number.
const nirvanaImportTaskBatchSize = 200;

class ImportResult {
  const ImportResult({
    required this.importedCount,
    required this.skippedCount,
    required this.folderTagsCreated,
    this.failedRecords = const <ImportFailure>[],
  });

  final int importedCount;
  final int skippedCount;
  final int folderTagsCreated;

  /// Records the import could not take, each named with the reason.
  ///
  /// Empty for an import that took everything it was given. Not empty means
  /// the file carried something this device would not have — and the user is
  /// told which, because "some of it did not import" is not an answer.
  final List<ImportFailure> failedRecords;
}

/// One thing an import could not take: what it was, and why.
///
/// **A failure is named, never counted.** "3 records failed" leaves the user
/// with nothing to act on; "todos/8f3c… — the store would not take that
/// value" points at the record in their own file.
class ImportFailure {
  const ImportFailure({required this.record, required this.reason});

  /// What could not be taken — a collection and an id ("todos/8f3c…"), or a
  /// description of the unit that failed.
  final String record;

  /// Why it could not be taken, in the words the failure used.
  final String reason;

  @override
  String toString() => '$record — $reason';
}

/// Perform an on-device Nirvana import.
///
/// [bytes] is the raw file content. [filename] is used for format detection.
/// [format] overrides auto-detection when set to 'csv' or 'json'.
/// [userId] is the local user id (may be 'local' for unauthenticated users).
/// [db] is the local Drift database.
///
/// [onProgress], if given, is called as the import advances. A file with
/// thousands of items takes minutes, and an import that cannot say how far it
/// has got looks exactly like one that has stopped.
///
/// Throws [ParseError] on structurally invalid files.
Future<ImportResult> importNirvanaLocally({
  required Uint8List bytes,
  required String filename,
  required String format,
  required String userId,
  required GtdDatabase db,
  ImportProgressCallback? onProgress,
}) async {
  // Decode bytes — try UTF-8 first, fall back to latin-1.
  String content;
  try {
    content = utf8.decode(bytes);
  } catch (_) {
    // Latin-1 fallback: treat each byte as a Unicode code point directly.
    content = String.fromCharCodes(bytes);
  }

  // A Jeeves-native export round-trips through this same entry point, silently:
  // it is detected by its envelope — which a Nirvana JSON export (a bare list)
  // can never carry — and nothing in the UI or copy distinguishes it. The
  // Nirvana `format` hint is ignored here on purpose; the content decides.
  if (isJeevesExport(content)) {
    return importJeevesExport(
      content: content,
      userId: userId,
      db: db,
      onProgress: onProgress,
    );
  }

  final effectiveFormat =
      format == 'auto' ? detectFormat(filename, content) : format;

  final (List<NirvanaItem> items, int skipped) = switch (effectiveFormat) {
    'json' => parseJson(content),
    _ => parseCsv(content),
  };

  if (items.isEmpty) {
    return ImportResult(
        importedCount: 0, skippedCount: skipped, folderTagsCreated: 0);
  }

  // Build folder lookups from parsed items.
  // JSON format: nirvana item UUID → folder name
  final idToFolder = <String, String>{};
  // CSV format: folder name → folder name
  final nameToFolder = <String, String>{};
  final allFolderNames = <String>{};

  for (final item in items) {
    // 'project' is Nirvana's word for the item that becomes a Folder here.
    if (item.type == 'project') {
      allFolderNames.add(item.name);
      idToFolder[item.id] = item.name;
      nameToFolder[item.name] = item.name;
    }
  }

  int importedCount = 0;
  int folderTagsCreated = 0;

  // In-memory caches for tag ids — avoids redundant SELECTs when the same tag
  // appears on many tasks. They live **outside** the scopes so they survive
  // across batch boundaries; the tags themselves were committed by an earlier
  // scope, so a later batch's junction rows always reference live rows.
  final folderTagIds = <String, String>{};
  final contextTagIds = <String, String>{};
  final personTagIds = <String, String>{};

  // --- Scope 1: folder tags ---
  await db.capturing(() async {
    final existingTagRows = await (db.select(db.tags)
          ..where((t) => t.type.equals(folderTagType)))
        .get();
    final existingFolderNames = {for (final t in existingTagRows) t.name};

    // Map folder name → tag id (pre-existing OR newly inserted).
    folderTagIds.addAll({
      for (final t in existingTagRows) t.name: t.id,
    });

    for (final folderName in allFolderNames) {
      if (!existingFolderNames.contains(folderName)) {
        final tagId = await db.tagDao.findOrCreateTag(
          folderName,
          folderTagType,
          userId,
        );
        folderTagIds[folderName] = tagId;
        folderTagsCreated++;
      }
    }
  });

  // --- Scopes 2..N: one task batch each ---
  final tasks = items.where((i) => i.type == 'task').toList();

  for (var batchStart = 0;
      batchStart < tasks.length;
      batchStart += nirvanaImportTaskBatchSize) {
    final batch = tasks.skip(batchStart).take(nirvanaImportTaskBatchSize);

    await db.capturing(() async {
      for (final item in batch) {
        final todoId = _deterministicTodoId(item);
        final now = _importInstant();

        // Unclarified Nirvana rows (Inbox and any unrecognised state) become
        // Captures, not unclarified todos (issue #184, ADR-0006). Their
        // tag links become Capture tag hints — mirroring Alembic 0026 step 3,
        // which copies `todo_tags` of migrated rows into `capture_tags`.
        if (!item.clarified) {
          await _importInboxCapture(
            db,
            item,
            userId: userId,
            now: now,
            idToFolder: idToFolder,
            nameToFolder: nameToFolder,
            folderTagIds: folderTagIds,
            contextTagIds: contextTagIds,
            personTagIds: personTagIds,
          );
          importedCount++;
          continue;
        }

        final dueDate = item.dueDate != null
            ? DateTime.tryParse(item.dueDate!)?.toUtc()
            : null;

        // Normalize at the import boundary: blank/whitespace → null so IS NOT
        // NULL checks don't produce phantom Waiting For items.
        final trimmedWaitingFor = item.waitingFor?.trim();
        final effectiveWaitingFor =
            (trimmedWaitingFor == null || trimmedWaitingFor.isEmpty)
                ? null
                : trimmedWaitingFor;

        // Compare existing vs incoming person-tag set so re-importing the
        // same export is a no-op on the todo row and junction table.
        final existingPersonNames =
            await _existingPersonTagNamesForTodo(db, todoId);
        final incomingPersonNames = effectiveWaitingFor != null
            ? {effectiveWaitingFor}
            : <String>{};
        final personTagsChanged = existingPersonNames != incomingPersonNames;

        // One read serves both decisions below: whether this is a first import
        // or a re-import, and which lastClarifiedAt to carry forward.
        final existingRow = await (db.select(db.todos)
              ..where((t) => t.id.equals(todoId)))
            .getSingleOrNull();

        // Preserve lastClarifiedAt when unchanged; stamp now on any mutation
        // (both additions and removals count as clarification events).
        final DateTime? computedLastClarifiedAt =
            personTagsChanged ? now : existingRow?.lastClarifiedAt;

        // The columns the export owns, written on both the insert and the
        // update path. Everything absent here is deliberately left to the
        // insert path's defaults or, on a re-import, to whatever the user has
        // since made it.
        final exportOwnedColumns = TodosCompanion(
          title: Value(item.name),
          notes: Value(item.notes),
          doneAt: item.doneAt != null
              ? Value(item.doneAt!.toUtc().toIso8601String())
              : const Value(null),
          dueDate: Value(dueDate),
          timeEstimate: Value(item.timeEstimate),
          energyLevel: Value(item.energyLevel),
          lastClarifiedAt: Value(computedLastClarifiedAt),
          captureSource: const Value('nirvana_import'),
          userId: Value(userId),
          updatedAt: Value(now),
        );

        // [TodoDao.upsertOutcome] inserts or updates in place — never
        // INSERT OR REPLACE (issue #641) — and describes the write on the
        // op-log seam, which is what makes an imported Outcome reach the user's
        // other devices (issue #610). `createColumns` carries the two birth
        // facts a re-import must not restate.
        await db.todoDao.upsertOutcome(
          id: todoId,
          createColumns: exportOwnedColumns.copyWith(
            // The next/waiting bucket state, stated outright rather than leaned
            // on the column default — the maybe/trash buckets are applied
            // through TodoDao below.
            intent: Value(Intent.next.value),
            createdAt: Value(now),
          ),
          updateColumns: exportOwnedColumns,
        );

        if (personTagsChanged) {
          // Through the DAO so a *removal* leaves a tombstone rather than mere
          // row absence: row absence is what lets a replayed assignment
          // silently re-attach the delegate on a peer.
          final targetPersonTagIds = <String>{};
          if (effectiveWaitingFor != null) {
            final personTagId = personTagIds[effectiveWaitingFor] ??
                await db.tagDao.createPersonTag(effectiveWaitingFor, userId);
            personTagIds[effectiveWaitingFor] = personTagId;
            targetPersonTagIds.add(personTagId);
          }
          // [TodoDao.setPersonTagsForTodo], not [setPersonTagsAndStamp]: the
          // conditional `last_clarified_at` above is the import's own rule, and
          // the stamping variant would override it unconditionally.
          await db.todoDao
              .setPersonTagsForTodo(todoId, targetPersonTagIds, userId);
        }
        if (item.intent == 'maybe') {
          await db.todoDao.deferTaskToMaybe(todoId, now: now);
        } else if (item.intent == 'trash') {
          await db.todoDao.setIntent(todoId, Intent.trash, now: now);
        }

        // Resolve folder tag for this task.
        String? folderTagId;
        if (item.parentId != null && idToFolder.containsKey(item.parentId)) {
          folderTagId = folderTagIds[idToFolder[item.parentId]!];
        } else if (item.parentName != null &&
            nameToFolder.containsKey(item.parentName)) {
          folderTagId = folderTagIds[nameToFolder[item.parentName]!];
        }

        if (folderTagId != null) {
          await db.tagDao.assignTag(todoId, folderTagId, userId);
        }

        // Upsert generic (context) tags.
        for (final tagName in item.tags) {
          final tagId = contextTagIds[tagName] ??
              await db.tagDao.findOrCreateTag(tagName, 'context', userId);
          contextTagIds[tagName] = tagId;
          await db.tagDao.assignTag(todoId, tagId, userId);
        }

        importedCount++;
      }
    });
    // Say how far the import has got. A file with thousands of items takes
    // minutes, and an import that cannot say so looks exactly like one that
    // has stopped.
    onProgress?.call(ImportProgress(
      processedRows: batchStart + batch.length,
      totalRows: tasks.length,
    ));
  }

  return ImportResult(
    importedCount: importedCount,
    skippedCount: skipped,
    folderTagsCreated: folderTagsCreated,
  );
}

// ---------------------------------------------------------------------------
// Private helpers
// ---------------------------------------------------------------------------

/// Import one unclarified Nirvana row as an Inbox [Captures] row plus its tag
/// hints. Uses the same deterministic id as [_deterministicTodoId] so a
/// re-import lands on the exact row Alembic 0026 migrated (which preserved
/// `todos.id` as `captures.id`); a re-import updates that row in place to
/// stay idempotent.
Future<void> _importInboxCapture(
  GtdDatabase db,
  NirvanaItem item, {
  required String userId,
  required DateTime now,
  required Map<String, String> idToFolder,
  required Map<String, String> nameToFolder,
  required Map<String, String> folderTagIds,
  required Map<String, String> contextTagIds,
  required Map<String, String> personTagIds,
}) async {
  final captureId = _deterministicTodoId(item);

  // Preserve clarification across a re-import: if this Capture was already
  // imported and the user has since clarified it (clarified_at stamped, and
  // possibly capture_outcomes carved out), a fresh import must not reset it to
  // the Inbox. [CaptureDao.upsertCapture] updates in place rather than
  // INSERT OR REPLACE, and describes the write on the op-log seam so the
  // imported Capture reaches the user's other devices (issue #610). Neither
  // companion names `clarified_at`, so a brand-new Capture keeps the NULL
  // default (unclarified — in the Inbox) and a clarified one keeps its stamp.
  final exportOwnedColumns = CapturesCompanion(
    title: Value(item.name),
    notes: Value(item.notes),
    captureSource: const Value('nirvana_import'),
    userId: Value(userId),
    updatedAt: Value(now),
  );
  await db.captureDao.upsertCapture(
    id: captureId,
    createColumns: exportOwnedColumns.copyWith(createdAt: Value(now)),
    updateColumns: exportOwnedColumns,
  );

  // Folder tag hint.
  String? folderTagId;
  if (item.parentId != null && idToFolder.containsKey(item.parentId)) {
    folderTagId = folderTagIds[idToFolder[item.parentId]!];
  } else if (item.parentName != null &&
      nameToFolder.containsKey(item.parentName)) {
    folderTagId = folderTagIds[nameToFolder[item.parentName]!];
  }
  if (folderTagId != null) {
    await db.captureDao.assignTagHint(captureId, folderTagId, userId);
  }

  // Context (generic) tag hints.
  for (final tagName in item.tags) {
    final tagId = contextTagIds[tagName] ??
        await db.tagDao.findOrCreateTag(tagName, 'context', userId);
    contextTagIds[tagName] = tagId;
    await db.captureDao.assignTagHint(captureId, tagId, userId);
  }

  // Person (Waiting For) tag hint.
  final trimmedWaitingFor = item.waitingFor?.trim();
  if (trimmedWaitingFor != null && trimmedWaitingFor.isNotEmpty) {
    final personTagId = personTagIds[trimmedWaitingFor] ??
        await db.tagDao.createPersonTag(trimmedWaitingFor, userId);
    personTagIds[trimmedWaitingFor] = personTagId;
    await db.captureDao.assignTagHint(captureId, personTagId, userId);
  }
}

/// A deterministic todo ID derived from the Nirvana item's id (UUID v5 under a
/// Jeeves namespace).  Makes re-importing the same export idempotent.
String _deterministicTodoId(NirvanaItem item) =>
    uuid.v5(Namespace.url.value, 'jeeves://nirvana_import/${item.id}');

/// The import's own clock, minted at the grain the op log carries: UTC, floored
/// to whole milliseconds.
///
/// A bare `DateTime.now()` is local-time and microsecond-grained, and
/// `encodeInstant` normalises both away on the wire. That was invisible while
/// the import authored nothing, but now that it does, a peer's projector would
/// write back `2026-07-31T17:01:13.709Z` where this store holds
/// `2026-07-31T22:31:13.709570 +05:30` — the same instant under two spellings,
/// which the text `ORDER BY created_at` in the GTD list reads as two different
/// orderings. Minting the value at the wire's grain makes the row a peer
/// projects byte-identical to the row the importer kept.
DateTime _importInstant() => DateTime.fromMillisecondsSinceEpoch(
      DateTime.now().millisecondsSinceEpoch,
      isUtc: true,
    );

/// Returns the set of person-tag names currently linked to [todoId].
Future<Set<String>> _existingPersonTagNamesForTodo(
    GtdDatabase db, String todoId) async {
  final rows = await (db.select(db.todoTags).join([
    innerJoin(db.tags, db.tags.id.equalsExp(db.todoTags.tagId)),
  ])
        ..where(
            db.todoTags.todoId.equals(todoId) &
            db.tags.type.equals('person')))
      .get();
  return {for (final r in rows) r.readTable(db.tags).name};
}
