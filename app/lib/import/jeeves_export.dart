/// Jeeves-native data export, and its silent re-import.
///
/// **The format is the op-log wire encoding.** An export is nothing more than
/// every GTD collection's rows, each field encoded exactly as
/// `sync/collection_codecs.dart` would put it on the wire (a Drift `dateTime`
/// through [encodeInstant]; TEXT / int / bool pass through). Reusing that one
/// canonical encoding is what lets [importJeevesExport] replay a row straight
/// back through the seam every DAO writes through — authoring an op per row —
/// without a second, drifting serialisation to keep in step.
///
/// **What travels: GTD data only.** The eleven collections below are every
/// syncable collection *except* `user_preferences`. An export carries Captures,
/// Outcomes, Actions, Tags (Labels, Areas, Contexts, Folders, Persons),
/// TimeLogs, FocusSessions and their junctions — never the user's preferences,
/// and never any credential (auth material lives in a separate secure store, not
/// the domain database at all).
///
/// **Import is silent.** A Jeeves export re-enters through the very same call
/// [importNirvanaLocally] serves, detected by its [jeevesExportEnvelopeKey]
/// envelope — which a Nirvana JSON export (a bare top-level list) can never
/// match. No surface names this format or the fact that the app can produce it.
///
/// **Every imported row authors an op, so an import reaches the user's other
/// devices** (the principle issue #610 established for the Nirvana import). Each
/// row is both written into the local Drift table *and* described through
/// `GtdDatabase.opCapture` inside a `capturing` scope; on an un-enrolled device
/// the seam simply drops the op, so the import still works fully offline.
///
/// **A batch is the transaction and the capturing scope**, exactly as in the
/// Nirvana import ([nirvanaImportTaskBatchSize]) and for the same reason: it
/// bounds how many signed-but-unqueued ops a process death can strand, and the
/// row ids are the export's own — deterministic — so re-running the same export
/// converges rather than duplicating.
///
/// **An import always finishes.** A file is a snapshot of somebody's data, and
/// one record in it that this build cannot take — a value a column will not
/// hold, a key that resolves to nothing — must not stop the rest of the file
/// from arriving. A record that cannot be written is named and set aside, the
/// rest of its batch still lands, and the summary says what was left out and
/// why. A batch that fails whole is retaken one record at a time, so the
/// records that are fine still arrive and the one that is not is named rather
/// than taking the file down with it.
///
/// **An import says where it is.** A file with thousands of records takes
/// minutes — every record is written *and* described on the op log, and
/// signing is not cheap — so the import reports its progress
/// ([ImportProgress]) and the views refresh per batch. An import that cannot
/// say how far it has got looks exactly like an import that has stopped.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;

import 'package:drift/drift.dart';

import '../database/gtd_database.dart';
import '../models/place_area.dart';
import '../models/time_window_hours.dart';
import '../sync/collection_codecs.dart';
import 'import_progress.dart';
import 'nirvana_local_import.dart' show ImportFailure, ImportResult;
import 'nirvana_parser.dart' show ParseError;

/// The export format version, carried under [jeevesExportEnvelopeKey]. Bumped
/// only for a breaking change to the on-disk shape; [importJeevesExport] is
/// tolerant of missing fields, so an additive column change does not need one.
///
/// **Renaming a collection is a breaking change and needs a bump**, because the
/// collection names are the JSON keys: see [jeevesExportCollectionRenames].
const int jeevesExportVersion = 1;

/// Collection names this build no longer uses, mapped to the name it does.
///
/// The collection names *are* the export's JSON keys, so renaming a collection
/// renames a key and every file written before the rename spells it the old
/// way. This table is how such a file stays readable: [importJeevesExport]
/// resolves every key it finds through here before looking up a codec, so an
/// old spelling lands in the right table instead of being skipped.
///
/// A rename therefore lands in three places at once — the codec constant, an
/// entry here, and a [jeevesExportVersion] bump. Leaving the entry out is the
/// silent-data-loss case this table exists to make impossible: a key with no
/// codec and no rename is refused, never dropped.
const Map<String, String> jeevesExportCollectionRenames = <String, String>{};

/// The collection this build would store [nameInFile] in, or `null` if it does
/// not recognise the name at all — the inverse of writing the key on export.
///
/// A current name resolves to itself; a superseded one resolves through
/// [jeevesExportCollectionRenames]. `user_preferences` resolves to `null` here
/// even though it is a real collection, because an export never carries it.
///
/// [renames] defaults to the real table; a test passes its own to exercise a
/// rename before the table has any entry.
String? resolveJeevesExportCollection(
  String nameInFile, {
  Map<String, String> renames = jeevesExportCollectionRenames,
}) {
  final current = renames[nameInFile] ?? nameInFile;
  return jeevesExportCollections.contains(current) ? current : null;
}

/// The top-level key whose presence *is* the format discriminator. A Nirvana
/// JSON export is a bare list, so it decodes to a `List`, never a `Map` carrying
/// this key — the two formats cannot be confused.
const String jeevesExportEnvelopeKey = 'jeeves_export';

/// The top-level key holding the per-collection row lists.
const String jeevesExportCollectionsKey = 'collections';

/// Rows per capturing scope — and therefore per transaction and per burst of
/// authored ops. The Jeeves-import analogue of [nirvanaImportTaskBatchSize].
const int jeevesImportBatchSize = 200;

/// The GTD collections an export carries, in foreign-key dependency order
/// (parents before children) so an import writes a referenced row before the
/// rows that point at it.
///
/// `user_preferences` is deliberately absent: an export is GTD data only.
/// Foreign-key enforcement is latent in the domain store today (issue #637), so
/// the order is not load-bearing for insert success — it is honest bookkeeping
/// that stays correct if enforcement is ever switched on.
const List<String> jeevesExportCollections = <String>[
  tagsCollection,
  // Before the Outcomes that are in them (issue #1761).
  projectsCollection,
  todosCollection,
  capturesCollection,
  // The places and the time windows an Action may point at (issue #239),
  // before the Actions that point at them.
  placesCollection,
  timeWindowsCollection,
  actionsCollection,
  focusSessionsCollection,
  timeLogsCollection,
  sprintsCollection,
  todoTagsCollection,
  // After the Outcomes at both of its ends (issue #1334).
  outcomeStartsAfterCollection,
  captureOutcomesCollection,
  captureTagsCollection,
  focusSessionTasksCollection,
  focusSessionDispositionsCollection,
  focusSessionPlanningBypassesCollection,
  focusSessionReschedulesCollection,
  outcomeBypassDecisionsCollection,
];

// ---------------------------------------------------------------------------
// Export
// ---------------------------------------------------------------------------

/// Build the export document for [userId] from the domain store [db].
///
/// Returns a JSON-encodable map. Every collection's rows are filtered to
/// [userId] — an export is *this* user's data — and every field is encoded to
/// its canonical wire form, so the document round-trips through
/// [importJeevesExport] with byte-identical fidelity.
Future<Map<String, Object?>> buildJeevesExport({
  required GtdDatabase db,
  required String userId,
}) async {
  final collections = <String, Object?>{};
  for (final name in jeevesExportCollections) {
    final codec = collectionCodecs[name]!;
    final rows = await db.customSelect(
      'SELECT * FROM "${codec.table}" WHERE "user_id" = ?',
      variables: [Variable<String>(userId)],
    ).get();
    collections[name] = [for (final row in rows) _encodeRow(codec, row)];
  }
  return {
    jeevesExportEnvelopeKey: jeevesExportVersion,
    jeevesExportCollectionsKey: collections,
  };
}

/// [buildJeevesExport] serialised to a pretty-printed JSON string.
String encodeJeevesExportJson(Map<String, Object?> document) =>
    const JsonEncoder.withIndent('  ').convert(document);

/// One stored row → its wire field map, `id` included.
///
/// [QueryRow.readNullable] decodes through the database's own `SqlTypes`, so a
/// `dateTime` column comes back as a [DateTime] regardless of whether the store
/// keeps it as text or as an integer — and [encodeInstant] then pins it to the
/// canonical three-fraction-digit `Z` spelling the log uses.
Map<String, Object?> _encodeRow(CollectionCodec codec, QueryRow row) {
  final out = <String, Object?>{'id': row.read<String>('id')};
  codec.columns.forEach((column, kind) {
    out[column] = switch (kind) {
      FieldKind.text => row.readNullable<String>(column),
      FieldKind.integer => row.readNullable<int>(column),
      FieldKind.boolean => row.readNullable<bool>(column),
      FieldKind.instant => encodeInstant(row.readNullable<DateTime>(column)),
    };
  });
  return out;
}

// ---------------------------------------------------------------------------
// Detection
// ---------------------------------------------------------------------------

/// Whether [content] is a Jeeves export rather than a Nirvana one.
///
/// True only for a JSON object carrying the [jeevesExportEnvelopeKey] envelope
/// and a [jeevesExportCollectionsKey] map. A Nirvana JSON export decodes to a
/// list; a CSV export is not JSON at all — both are false here.
///
/// **The envelope's value is deliberately not judged here.** An export this
/// build cannot read is still a Jeeves export, and saying so is what routes it
/// to [importJeevesExport] and its specific refusal. Screening the version out
/// at detection would drop the file through to the Nirvana parser, which would
/// fail with an error about the wrong format entirely.
bool isJeevesExport(String content) {
  final Object? decoded;
  try {
    decoded = jsonDecode(content);
  } catch (_) {
    return false;
  }
  return decoded is Map &&
      decoded[jeevesExportEnvelopeKey] != null &&
      decoded[jeevesExportCollectionsKey] is Map;
}

// ---------------------------------------------------------------------------
// Import
// ---------------------------------------------------------------------------

/// A single row queued for import: which collection it belongs to, its entity
/// id, and its raw (already wire-encoded) field map from the export.
class _PendingRow {
  const _PendingRow(this.codec, this.id, this.raw);
  final CollectionCodec codec;
  final String id;
  final Map<Object?, Object?> raw;
}

/// Import a Jeeves export [content] into the domain store [db] for [userId].
///
/// Every row's `user_id` is remapped to [userId] — the importing account owns
/// what it imports, exactly as the Nirvana import stamps its own `userId`. Rows
/// are written in [jeevesExportCollections] order, batched into `capturing`
/// scopes so each batch commits and authors together.
///
/// [onProgress], if given, is called as the import advances — once per batch,
/// with the number of records finished and the number the file carried. An
/// import that reports nothing is an import the user has to guess at.
///
/// The returned [ImportResult] reuses the Nirvana shape so no calling surface
/// changes: [ImportResult.importedCount] counts the Outcomes imported (the
/// "tasks" the existing copy speaks of), [ImportResult.skippedCount] the rows
/// the file carried but this device did not keep, `folderTagsCreated` stays
/// zero, and [ImportResult.failedRecords] names every record that could not
/// be taken and says why.
///
/// **A file this build cannot fully read is refused, never partially
/// imported.** The migration this format exists for is one-shot, so an import
/// that reports success over a smaller database is the worst available
/// outcome — worse than an error the user can act on. Four checks run before
/// a single row is written, and each throws [ParseError]:
///
/// * the [jeevesExportEnvelopeKey] version is missing, not an integer, or not a
///   version that has ever existed;
/// * that version is newer than [jeevesExportVersion], so the file may carry
///   shapes this build has no code for;
/// * the file carries a non-empty collection that resolves to no codec
///   ([resolveJeevesExportCollection]) — the renamed-collection case;
/// * the file carries a collection whose value is not a list of rows at all,
///   under any name — its records could not be written either way.
///
/// An *empty* unrecognised collection is tolerated: there is nothing to drop,
/// so refusing would only punish a file written by a build that added a
/// collection this one lacks.
///
/// Throws [ParseError] if [content] is not a structurally valid export.
Future<ImportResult> importJeevesExport({
  required String content,
  required String userId,
  required GtdDatabase db,
  Map<String, String> renames = jeevesExportCollectionRenames,
  ImportProgressCallback? onProgress,
}) async {
  final Object? decoded;
  try {
    decoded = jsonDecode(content);
  } catch (e) {
    throw ParseError('Invalid JSON: $e');
  }
  if (decoded is! Map || decoded[jeevesExportCollectionsKey] is! Map) {
    throw const ParseError('Not a Jeeves export');
  }
  _checkVersion(decoded[jeevesExportEnvelopeKey]);
  final collections = decoded[jeevesExportCollectionsKey] as Map;

  // Resolve the file's own keys — not this build's name list — so a key this
  // build cannot place is seen rather than passed over. Walking the build's
  // list instead is what made a renamed collection indistinguishable from an
  // empty one.
  final rowsByCollection = <String, List<Object?>>{};
  final unplaceable = <String>[];
  final malformed = <String>[];
  final collided = <String>[];
  final spellingsByCollection = <String, List<String>>{};
  for (final entry in collections.entries) {
    final key = entry.key;
    final rows = entry.value;
    // A collection is a list of rows. Any other value is not this format, and
    // whatever it was meant to carry cannot be written — the same silent loss
    // as an unplaceable name, reached by a different route. Refuse it whether
    // or not this build recognises the name.
    if (rows is! List) {
      malformed.add('$key');
      continue;
    }
    final resolved = key is String
        ? resolveJeevesExportCollection(key, renames: renames)
        : null;
    if (resolved == null) {
      // Nothing to lose in an empty one; a non-empty one would be dropped.
      if (rows.isNotEmpty) unplaceable.add('$key');
      continue;
    }
    // Two spellings of one collection (a retired name and its current one)
    // resolve to the same destination. Keeping either list would overwrite the
    // other and lose its rows with no error, so refuse. An empty list loses
    // nothing and yields to the non-empty one.
    final spellings = spellingsByCollection.putIfAbsent(resolved, () => []);
    spellings.add('$key');
    final existing = rowsByCollection[resolved];
    if (existing != null && existing.isNotEmpty && rows.isNotEmpty) {
      if (!collided.contains(resolved)) collided.add(resolved);
      continue;
    }
    if (existing == null || existing.isEmpty) rowsByCollection[resolved] = rows;
  }
  if (unplaceable.isNotEmpty || malformed.isNotEmpty || collided.isNotEmpty) {
    unplaceable.sort();
    malformed.sort();
    collided.sort();
    final faults = <String>[
      if (unplaceable.isNotEmpty)
        'collections Jeeves cannot place: ${unplaceable.join(', ')}',
      if (malformed.isNotEmpty)
        'collections that are not lists of records: ${malformed.join(', ')}',
      if (collided.isNotEmpty)
        'collections that duplicate another spelling of the same collection: '
            '${[
          for (final name in collided)
            '$name (${(spellingsByCollection[name]!..sort()).join(' and ')})'
        ].join(', ')}',
    ];
    throw ParseError(
      'This export carries ${faults.join('; and ')}. Nothing was imported — '
      'importing would have dropped those records silently.',
    );
  }

  // Flatten into one ordered work list so a fixed-size batch can span a
  // collection boundary the way the Nirvana import's task batches do — the
  // parents-first order is preserved because collections are appended in it.
  final work = <_PendingRow>[];
  var skippedRowCount = 0;
  for (final name in jeevesExportCollections) {
    final codec = collectionCodecs[name]!;
    final rows = rowsByCollection[name];
    if (rows == null) continue;
    for (final entry in rows) {
      // A row with no usable id cannot be written or located. It is counted
      // rather than passed over, so the summary never reports a clean import
      // over a file some of whose rows did not survive it.
      final id = entry is Map ? entry['id'] : null;
      if (entry is! Map || id is! String) {
        skippedRowCount++;
        continue;
      }
      work.add(_PendingRow(codec, id, entry));
    }
  }

  var importedOutcomeCount = 0;
  final failures = <ImportFailure>[];
  final totalRowCount = work.length;
  var processedRowCount = 0;
  for (var start = 0; start < work.length; start += jeevesImportBatchSize) {
    final batch = work.skip(start).take(jeevesImportBatchSize).toList();
    final taken = await _takeBatch(db, batch, userId, failures);
    importedOutcomeCount += taken.importedOutcomes;
    skippedRowCount += taken.skipped;
    processedRowCount += batch.length;
    onProgress?.call(ImportProgress(
      processedRows: processedRowCount,
      totalRows: totalRowCount,
    ));
    // The rows just committed are visible now, not only when the whole file
    // is done: an import that takes minutes must not look like a screen that
    // has stopped.
    _notifyAllViews(db);
  }

  // Imported Labels are written under the stored Label value, so the fold
  // merges them into any same-name Label of the importing account. It runs whether or not anything was
  // retyped: a pull between two batches may have folded a Tag a later batch
  // links to. The rows are committed by now, so a failure here is not the
  // import's: the startup fold and the next pull's reconcile repeat it.
  try {
    await db.tagDao.retypeRetiredLabelTags();
    await db.tagDao.foldDuplicateTags(userId: userId);
  } catch (error, stackTrace) {
    debugPrint('Import label fold failed: $error\n$stackTrace');
  }

  _notifyAllViews(db);
  return ImportResult(
    importedCount: importedOutcomeCount,
    skippedCount: skippedRowCount,
    folderTagsCreated: 0,
    failedRecords: failures,
  );
}

/// What became of one record in the file.
enum _RecordOutcome {
  /// Written and described on the op log.
  imported,

  /// Not taken, and not a failure either: the row could not be located (an
  /// unresolvable junction key), so this device had nothing to keep.
  skipped,

  /// The store would not take it. Named in the summary, with the reason.
  failed,
}

/// Take a batch of records: one transaction, one capturing scope, one burst
/// of authored ops.
///
/// **A batch that fails is retaken one record at a time.** The batch is the
/// transaction, so a failure anywhere in it takes the whole thing down — and
/// the failure that matters is not always the record's own: a change that
/// cannot be staged on the log takes its batch with it, rows and all, because
/// the rows and the changes that describe them commit together. Retaking the
/// batch record by record means the records that are fine still arrive, and
/// the one that is not is named rather than taking the rest of the file down
/// with it.
Future<({int importedOutcomes, int skipped})> _takeBatch(
  GtdDatabase db,
  List<_PendingRow> batch,
  String userId,
  List<ImportFailure> failures,
) async {
  var importedOutcomes = 0;
  var skipped = 0;
  // The failures of this attempt are held aside until the attempt is known to
  // have stuck: a batch that fails and is retaken record by record supersedes
  // them, and a failure the retry then took is not a failure at all.
  final attemptFailures = <ImportFailure>[];
  void count(_PendingRow row, _RecordOutcome outcome) {
    if (outcome == _RecordOutcome.imported &&
        row.codec.collection == todosCollection) {
      importedOutcomes++;
    }
    if (outcome == _RecordOutcome.skipped) skipped++;
  }

  try {
    final outcomes = <_RecordOutcome>[];
    await db.capturing(() async {
      for (final row in batch) {
        outcomes.add(await _takeRecord(db, row, userId, attemptFailures));
      }
    });
    // Counted here, and not before: the scope has committed, so the rows it
    // wrote are in the store. A scope that fails takes its rows with it, and
    // a record this device did not keep is never counted.
    for (var i = 0; i < outcomes.length; i++) {
      count(batch[i], outcomes[i]);
    }
    failures.addAll(attemptFailures);
    return (importedOutcomes: importedOutcomes, skipped: skipped);
  } catch (_) {
    // The batch could not be taken whole. Start again, one record at a time.
    importedOutcomes = 0;
    skipped = 0;
    for (final row in batch) {
      var outcome = _RecordOutcome.failed;
      try {
        await db.capturing(() async {
          outcome = await _takeRecord(db, row, userId, failures);
        });
        // The scope committed: the row is in the store, so it counts.
        count(row, outcome);
      } catch (error) {
        // The scope did not commit: either the row rolled back with it, or
        // its change could not be described on the log. Either way the record
        // is not among the imported, so it does not count. Name it, so the
        // user knows it is missing.
        failures.add(ImportFailure(
          record: _recordName(row),
          reason: _describeFailure(error),
        ));
      }
    }
    return (importedOutcomes: importedOutcomes, skipped: skipped);
  }
}

/// Take one record: write it, then describe it on the op log.
///
/// The op is described only once the row is persisted, so the log never
/// asserts a row this device did not keep.
///
/// **A record the store will not take is named and set aside, not fatal.** The
/// file is a snapshot of somebody's data; one record in it that this build
/// cannot hold must not stop the rest of it from arriving.
Future<_RecordOutcome> _takeRecord(
  GtdDatabase db,
  _PendingRow row,
  String userId,
  List<ImportFailure> failures,
) async {
  final fields = _importFields(row.codec, row.raw, userId);
  // A value the app cannot read is refused before the row is written and
  // before the op is authored: a record this device did not keep must not
  // be asserted to the other devices either.
  final refusal = _refusedValue(row.codec, fields);
  if (refusal != null) {
    failures.add(ImportFailure(
      record: _recordName(row),
      reason: refusal,
    ));
    return _RecordOutcome.failed;
  }
  try {
    // Author the op only if the local row was actually persisted. When
    // [_writeRow] cannot locate the row (an unresolvable junction key),
    // it skips both the write and the count, so the op log never asserts a
    // row this device did not keep and importedCount never overstates.
    if (!await _writeRow(db, row.codec, row.id, fields)) {
      return _RecordOutcome.skipped;
    }
  } catch (error) {
    failures.add(ImportFailure(
      record: _recordName(row),
      reason: _describeFailure(error),
    ));
    return _RecordOutcome.failed;
  }
  // The op that makes this row reach the user's other devices. On an
  // un-enrolled device the seam drops it; on an enrolled one it syncs.
  db.opCapture.write(
    collection: row.codec.collection,
    entityId: row.id,
    fields: fields,
  );
  return _RecordOutcome.imported;
}

/// How a record is named in a failure report: its collection and its id.
String _recordName(_PendingRow row) => '${row.codec.collection}/${row.id}';

/// The reason this row's values are refused, or null when they are accepted.
///
/// The store's own constraints catch a value a column will not hold, but two
/// columns take a value the app cannot use. A window's hours are free text:
/// the column takes any string, and the app cannot read one that is not a
/// valid set of hours. A place's point is an integer that may lie off the
/// globe: the column takes any integer, and the app cannot read a point that
/// is not a point. Either record is dead — here, and on every other device
/// the import syncs it to — so both are checked with the same rule the DAO
/// applies, and the record is named and set aside rather than written.
String? _refusedValue(CollectionCodec codec, Map<String, Object?> fields) {
  switch (codec.collection) {
    case timeWindowsCollection:
      final hours = fields['hours'];
      if (hours is String && TimeWindowHours.tryParse(hours) != null) {
        return null;
      }
      return 'The time window hours are not a readable set of hours: "$hours".';
    case placesCollection:
      final latitude = _asStoredMicrodegrees(fields['latitude_microdegrees']);
      final longitude = _asStoredMicrodegrees(fields['longitude_microdegrees']);
      // A coordinate the file does not carry as a number is left to the
      // store, whose own constraint refuses the column it cannot hold.
      if (latitude == null || longitude == null) return null;
      if (PlaceArea.isPointOnGlobe(
        latitudeMicrodegrees: latitude,
        longitudeMicrodegrees: longitude,
      )) {
        return null;
      }
      return 'The place point is off the globe: '
          'latitude $latitude, longitude $longitude.';
    default:
      return null;
  }
}

/// The coordinate as the integer the row would hold, or null when the file
/// carries something that is not a number.
int? _asStoredMicrodegrees(Object? value) {
  if (value is int) return value;
  if (value is double) {
    if (!value.isFinite) return null;
    return value.toInt();
  }
  return null;
}

/// A failure reason a user can read: what went wrong, without the noise.
String _describeFailure(Object error) {
  final text = error.toString();
  const limit = 160;
  if (text.length <= limit) return text;
  return '${text.substring(0, limit - 1)}…';
}

/// Refuse a file whose envelope version this build has no code for.
///
/// The version is the one field that says what the rest of the document means,
/// so reading it is the difference between a guard and a decoration: it was
/// written on export from the start and never compared on import. A *newer*
/// file is the dangerous direction — its shapes are unknown here, and the
/// renames of [jeevesExportCollectionRenames] only run backwards.
///
/// Only an integer counts. Truncating a fractional version would read `1.5` as
/// v1 and import a document in a format that is not v1 — turning the guard back
/// into the decoration it was.
void _checkVersion(Object? raw) {
  final version = raw is int ? raw : null;
  if (version == null || version < 1) {
    throw ParseError(
      'This export does not say which format it is in '
      '("$jeevesExportEnvelopeKey": ${raw == null ? 'missing' : '$raw'}), '
      'so Jeeves cannot safely read it.',
    );
  }
  if (version > jeevesExportVersion) {
    throw ParseError(
      'This export is in format v$version, and this version of Jeeves reads '
      'up to v$jeevesExportVersion. Update Jeeves and import it again — '
      'nothing was imported.',
    );
  }
}

/// The wire field map to assert for one imported row: exactly the codec's
/// columns, taking each value verbatim from the export (it is already
/// wire-encoded), but overriding `user_id` with the importing account's.
Map<String, Object?> _importFields(
  CollectionCodec codec,
  Map<Object?, Object?> raw,
  String userId,
) {
  final fields = <String, Object?>{};
  codec.columns.forEach((column, _) {
    if (column == 'user_id') {
      fields[column] = userId;
    } else if (raw.containsKey(column)) {
      fields[column] = raw[column];
    }
  });
  // A file from a build that stored Labels as the retired value is written as
  // the stored Label value, so the row and its op never carry the retired one.
  if (codec.collection == tagsCollection &&
      fields['type'] == retiredLabelTagType) {
    fields['type'] = labelTagType;
  }
  return fields;
}

/// Insert [id] into the codec's table from [fields], or update the row it
/// already occupies. Mirrors `DomainProjector`'s codec-driven upsert: an owned
/// entity is located by `id`, a junction by its domain pair, so a re-import
/// lands on the same row rather than duplicating it.
///
/// Returns whether the row is now persisted: `false` only when [_identity]
/// cannot locate it (an unresolvable junction key), so the caller can skip
/// authoring an op for a row this device never kept.
Future<bool> _writeRow(
  GtdDatabase db,
  CollectionCodec codec,
  String id,
  Map<String, Object?> fields,
) async {
  final values = <String, Variable<Object>>{'id': Variable<String>(id)};
  codec.columns.forEach((column, kind) {
    if (!fields.containsKey(column)) return;
    values[column] = _bind(kind, fields[column]);
  });

  final identity = _identity(codec, id, fields);
  if (identity == null) return false;

  final existing = await db
      .customSelect(
        'SELECT 1 FROM "${codec.table}" WHERE ${identity.sql} LIMIT 1',
        variables: identity.variables,
      )
      .getSingleOrNull();

  if (existing == null) {
    final columns = values.keys.map((c) => '"$c"').join(', ');
    final placeholders = List.filled(values.length, '?').join(', ');
    await db.customInsert(
      'INSERT INTO "${codec.table}" ($columns) VALUES ($placeholders)',
      variables: values.values.toList(),
    );
    return true;
  }

  final assignments = <String>[];
  final bound = <Variable<Object>>[];
  values.forEach((column, variable) {
    if (codec.identityColumns.contains(column)) return;
    assignments.add('"$column" = ?');
    bound.add(variable);
  });
  // The row already exists (identity matched); nothing to update but it is
  // persisted, so the caller still authors its op.
  if (assignments.isEmpty) return true;
  await db.customUpdate(
    'UPDATE "${codec.table}" SET ${assignments.join(', ')} '
    'WHERE ${identity.sql}',
    variables: [...bound, ...identity.variables],
  );
  return true;
}

/// How to locate the row this entity occupies: by `id` for an owned entity, by
/// the domain-key columns for a junction (all of which are text and present in
/// [fields], `user_id` already remapped).
({String sql, List<Variable<Object>> variables})? _identity(
  CollectionCodec codec,
  String id,
  Map<String, Object?> fields,
) {
  if (codec.identifiedById) {
    return (sql: '"id" = ?', variables: [Variable<String>(id)]);
  }
  final clauses = <String>[];
  final variables = <Variable<Object>>[];
  for (final column in codec.identityColumns) {
    final value = fields[column];
    if (value is! String) return null;
    clauses.add('"$column" = ?');
    variables.add(Variable<String>(value));
  }
  if (clauses.isEmpty) return null;
  return (sql: clauses.join(' AND '), variables: variables);
}

/// Bind a wire value for its column kind — the inverse of [_encodeRow], and the
/// same mapping `DomainProjector` binds with.
Variable<Object> _bind(FieldKind kind, Object? value) => switch (kind) {
      FieldKind.text => Variable<String>(value is String ? value : null),
      FieldKind.integer => Variable<int>(value is num ? value.toInt() : null),
      FieldKind.boolean => Variable<int>(
          value == null ? null : (value == true || value == 1 ? 1 : 0),
        ),
      FieldKind.instant => Variable<DateTime>(decodeInstant(value)),
    };

/// Refresh every domain surface the import may have written. The row writes go
/// through `customInsert` / `customUpdate` without an `updates:` set (as the
/// projector's do), so — exactly like a projected row — nothing refreshes until
/// these view notifies fire.
void _notifyAllViews(GtdDatabase db) {
  db.notifyTagsViewWrite();
  db.notifyTodosViewWrite(includeTodoTags: true);
  db.notifyProjectsViewWrite();
  db.notifyOutcomeStartsAfterViewWrite();
  db.notifyCapturesViewWrite();
  db.notifyPlacesViewWrite();
  db.notifyTimeWindowsViewWrite();
  db.notifyActionsViewWrite();
  db.notifyTimeLogsViewWrite();
  db.notifySprintsViewWrite();
  db.notifyFocusSessionsViewWrite();
}
