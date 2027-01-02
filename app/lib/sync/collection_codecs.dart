/// Per-collection column↔field codecs, and the one canonical value encoding.
///
/// The collections this slice carries, named exactly after their tables. A
/// codec answers two questions: which columns travel on the wire for this
/// collection, and how a reduced field map becomes a row in the domain store.
///
/// ## Value encodings (protocol surface)
///
/// Byte-identical convergence makes these encodings part of the protocol — the
/// initial upload reuses these codecs, so it cannot emit anything else.
///
/// * **Drift `dateTime` columns** encode as an ISO-8601 UTC instant with
///   sub-millisecond precision **truncated** (never rounded), always exactly
///   three fractional digits, trailing `Z`: `2026-07-28T05:12:03.042Z`. Not raw
///   [DateTime.toIso8601String], whose fractional width varies with microsecond
///   content — two devices formatting the same instant must produce the same
///   bytes. The corollary is that sub-millisecond precision is not carried: an
///   author whose local row held microseconds sees them truncated once the
///   value round-trips through the log.
/// * **TEXT timestamp columns pass through.** `todos.done_at`,
///   `time_logs.started_at` / `ended_at`, `focus_sessions.started_at` /
///   `ended_at` and `user_preferences.updated_at` are declared TEXT; their raw
///   stored strings travel as opaque JSON strings, byte for byte. The codec
///   neither parses nor normalises them, so the truncation rule above governs
///   `dateTime` columns *only*.
/// * **Text, int, bool and null pass through** as JSON natives.
///
/// ## The tolerant timestamp grammar
///
/// [parseTimestampUtcMs] is the *reading* half of the instant encoding, and it
/// lives here for the same reason [encodeInstant] does: it is protocol surface.
/// [encodeInstant] answers "what does a Drift `dateTime` become on the wire";
/// this answers "which stored strings are the same instant as that". The
/// initial upload needs it because a store written before the encoding existed
/// holds microsecond-bearing and offset-bearing strings that must map onto the
/// millisecond-truncated wire value rather than being refused. [rawAsText] is
/// the one spelling for a value a column kind refused, so a report names the
/// offending value the same way wherever it is produced.
///
/// The grammar is deliberately wider than what [encodeInstant] emits, and stays
/// that way: a store written under one spelling must still be read under
/// another. It used to be pinned by golden vectors shared with a server-side
/// serialiser; both retired with the mirrored schema (#556), so this function is
/// now the single definition. Widening it is a protocol decision — every peer
/// reading a value this accepts has to accept it too.
library;

/// The collections this slice carries, named after their tables.
const String todosCollection = 'todos';
const String actionsCollection = 'actions';
const String tagsCollection = 'tags';

/// The `tags` field that names the Tag which took a merged or folded Tag's
/// links.
///
/// Carried only by the tombstone of such a Tag, at the tombstone's clock. It
/// lives only in merge state, not in the `tags` table, so it is not in the
/// codec's `columns`.
const String tagMergedIntoField = 'merged_into_tag_id';

const String capturesCollection = 'captures';
const String timeLogsCollection = 'time_logs';
const String sprintsCollection = 'sprints';
const String focusSessionsCollection = 'focus_sessions';
const String todoTagsCollection = 'todo_tags';
const String captureOutcomesCollection = 'capture_outcomes';
const String captureTagsCollection = 'capture_tags';
const String focusSessionTasksCollection = 'focus_session_tasks';
const String focusSessionDispositionsCollection = 'focus_session_dispositions';
const String focusSessionPlanningBypassesCollection =
    'focus_session_planning_bypasses';
const String focusSessionReschedulesCollection = 'focus_session_reschedules';
const String outcomeBypassDecisionsCollection = 'outcome_bypass_decisions';
const String userPreferencesCollection = 'user_preferences';
const String placesCollection = 'places';
const String timeWindowsCollection = 'time_windows';
const String projectsCollection = 'projects';
const String outcomeStartsAfterCollection = 'outcome_starts_after';

/// The filename each Outcome page was first written under (field `file_stem`),
/// so a session sheet can link to it. It lives only in merge state, with no codec,
/// so the projector skips it.
const String vaultOutcomePageNamesCollection = 'vault_outcome_page_names';

/// The vault's own bookkeeping: these never enter an op log, so every upload
/// route leaves them out.
const Set<String> vaultOnlyCollections = {vaultOutcomePageNamesCollection};

/// How a column's SQL value maps to and from its JSON field value.
enum FieldKind {
  /// Pass-through string — including the TEXT timestamp columns.
  text,
  integer,
  boolean,

  /// Drift `dateTime`: canonical ISO-8601 UTC, three fractional digits, `Z`.
  instant,
}

/// The canonical wire form of a Drift `dateTime` value.
///
/// Truncates rather than rounds so the encoding is a pure function of the
/// millisecond floor: rounding would make two neighbouring instants collide or
/// diverge depending on their microsecond tail.
String? encodeInstant(DateTime? value) {
  if (value == null) return null;
  final utc = value.toUtc();
  final millis = utc.millisecondsSinceEpoch; // floor: microseconds discarded
  final truncated = DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
  final year = truncated.year.toString().padLeft(4, '0');
  final month = truncated.month.toString().padLeft(2, '0');
  final day = truncated.day.toString().padLeft(2, '0');
  final hour = truncated.hour.toString().padLeft(2, '0');
  final minute = truncated.minute.toString().padLeft(2, '0');
  final second = truncated.second.toString().padLeft(2, '0');
  final ms = truncated.millisecond.toString().padLeft(3, '0');
  return '$year-$month-${day}T$hour:$minute:$second.${ms}Z';
}

/// The inverse of [encodeInstant]; null for an absent or unparseable value.
DateTime? decodeInstant(Object? value) {
  if (value is! String) return null;
  return DateTime.tryParse(value)?.toUtc();
}

// --- the tolerant timestamp grammar ---------------------------------------

/// `[ \t]` rather than `\s`: Dart's and Python's regex engines disagree about
/// which exotic code points `\s` covers, and a grammar the two sides read
/// differently is exactly the divergence the frozen spec exists to prevent.
final RegExp timestampPattern = RegExp(
  r'^[ \t]*(\d{4})-(\d{2})-(\d{2})[Tt ](\d{2}):(\d{2})'
  r'(?::(\d{2})(?:\.(\d+))?)?[ \t]*(Z|z|[+-]\d{2}(?::?\d{2})?)?[ \t]*$',
);

/// Signed minutes east of UTC, or null when the offset is out of range.
int? _offsetMinutes(String? raw) {
  if (raw == null || raw == 'Z' || raw == 'z') return 0;
  final sign = raw.startsWith('-') ? -1 : 1;
  final digits = raw.substring(1).replaceAll(':', '');
  final hours = int.parse(digits.substring(0, 2));
  final minutes = digits.length > 2 ? int.parse(digits.substring(2, 4)) : 0;
  if (hours > 23 || minutes > 59) return null;
  return sign * (hours * 60 + minutes);
}

String _pad(int value, int width) => value.toString().padLeft(width, '0');

String? _formatInstant(DateTime moment) {
  final utc = moment.toUtc();
  // The intersection of what Dart's and Python's date types can both represent
  // and format.
  if (utc.year < 1 || utc.year > 9999) return null;
  return '${_pad(utc.year, 4)}-${_pad(utc.month, 2)}-${_pad(utc.day, 2)}'
      'T${_pad(utc.hour, 2)}:${_pad(utc.minute, 2)}:${_pad(utc.second, 2)}'
      '.${_pad(utc.millisecond, 3)}Z';
}

/// `YYYY-MM-DDTHH:MM:SS.mmmZ`, or null when the rules refuse the value.
///
/// Accepts a [DateTime] — Dart has no zone-less value, so one carrying local
/// time is converted with `toUtc()` rather than reinterpreted — or a string
/// under the tolerant grammar frozen in the spec, where a zone-less string *is*
/// read as UTC. The instant truncates, never rounds, to millisecond precision:
/// milliseconds are the client-authorship grain, and a server-minted microsecond
/// value reaches the device carrying the same microseconds, so both sides
/// truncate identically.
String? parseTimestampUtcMs(Object? value) {
  if (value is DateTime) return _formatInstant(value);
  if (value is! String) return null;

  final match = timestampPattern.firstMatch(value);
  if (match == null) return null;
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  final hour = int.parse(match.group(4)!);
  final minute = int.parse(match.group(5)!);
  final second = match.group(6) == null ? 0 : int.parse(match.group(6)!);
  final fraction = match.group(7) ?? '';
  final millis =
      fraction.isEmpty ? 0 : int.parse('${fraction}000'.substring(0, 3));
  if (month < 1 || month > 12 || day < 1) return null;
  if (hour > 23 || minute > 59 || second > 59) return null;
  final offset = _offsetMinutes(match.group(8));
  if (offset == null) return null;

  // DateTime.utc normalises out-of-range components (Feb 30 becomes Mar 2), so
  // the round-trip check below is what rejects an impossible date.
  final base = DateTime.utc(year, month, day, hour, minute, second, millis);
  if (base.year != year || base.month != month || base.day != day) return null;
  return _formatInstant(base.subtract(Duration(minutes: offset)));
}

/// One shared spelling for a value a column kind refused (the spec's
/// `raw_as_text`), so every report names the offending value identically.
String rawAsText(Object? value) {
  if (value == null) return 'null';
  if (value is bool) return value ? 'true' : 'false';
  if (value is int) return '$value';
  if (value is double) {
    if (value.isFinite && value == value.roundToDouble()) {
      return '${value.toInt()}';
    }
    // Deliberately not formatted: shortest-round-trip float formatting is not
    // guaranteed identical across the two languages.
    return '<number>';
  }
  if (value is String) return value;
  return '<unknown>';
}

/// One collection's column contract.
class CollectionCodec {
  const CollectionCodec({
    required this.collection,
    required this.table,
    required this.columns,
    required this.requiredColumns,
    required this.identityColumns,
  });

  /// Collection name; also the domain table name.
  final String collection;

  /// The domain table the projector writes.
  final String table;

  /// Every synced column except `id`, which is always the entity id.
  final Map<String, FieldKind> columns;

  /// Columns a row cannot be inserted without. An entity whose live fields do
  /// not yet satisfy these is **held back**, not errored: out-of-causal-order
  /// arrival is routine, and reduced state converges.
  ///
  /// A deleted entity comes back only when the fields written after the
  /// deletion can build a whole row, meaning every column here. Otherwise it
  /// stays deleted.
  final Set<String> requiredColumns;

  /// How the projector locates the row this entity already occupies. `id` for
  /// owned entities; the domain pair for junctions and for the KV collection,
  /// whose `id` column is the sync row identifier rather than the domain key —
  /// which is what lets a `focus_session_tasks.id` or `user_preferences.id` a
  /// pre-#550 device minted at random be realigned onto its derivation.
  final List<String> identityColumns;

  bool get identifiedById =>
      identityColumns.length == 1 && identityColumns.single == 'id';

  /// Whether [liveFields] hold every one of [requiredColumns].
  bool canBuildRowFrom(Iterable<String> liveFields) =>
      requiredColumns.difference(liveFields.toSet()).isEmpty;
}

const Map<String, FieldKind> _junctionUserId = {'user_id': FieldKind.text};

/// Every collection's codec, keyed by collection name.
const Map<String, CollectionCodec> collectionCodecs = {
  todosCollection: CollectionCodec(
    collection: todosCollection,
    table: 'todos',
    columns: {
      'title': FieldKind.text,
      'notes': FieldKind.text,
      'priority': FieldKind.integer,
      'due_date': FieldKind.instant,
      'created_at': FieldKind.instant,
      'updated_at': FieldKind.instant,
      // Declared TEXT on the table, so it passes through opaque.
      'done_at': FieldKind.text,
      'intent': FieldKind.text,
      'time_estimate': FieldKind.integer,
      'energy_level': FieldKind.text,
      'capture_source': FieldKind.text,
      'location_id': FieldKind.text,
      'user_id': FieldKind.text,
      'last_clarified_at': FieldKind.instant,
      'last_next_action_completion_at': FieldKind.instant,
      // The Project the Outcome is in (issue #1761). Not required: most
      // Outcomes have none, and an older peer never sends it.
      'project_id': FieldKind.text,
    },
    requiredColumns: {'title', 'created_at', 'user_id'},
    identityColumns: ['id'],
  ),
  actionsCollection: CollectionCodec(
    collection: actionsCollection,
    table: 'actions',
    columns: {
      'outcome_id': FieldKind.text,
      'user_id': FieldKind.text,
      'text': FieldKind.text,
      'role': FieldKind.text,
      'position': FieldKind.integer,
      'energy_level': FieldKind.text,
      'time_estimate': FieldKind.integer,
      'time_context': FieldKind.text,
      'timeboxed': FieldKind.boolean,
      // The place the Action is at and the window it is gated by (issue
      // #239). Both nullable: a peer on an older build skips an unknown field
      // (ADR-0039), and a row that names a place which no longer exists reads
      // as "no place" rather than hiding the Action.
      'place_id': FieldKind.text,
      'time_window_id': FieldKind.text,
      'created_at': FieldKind.instant,
      'updated_at': FieldKind.instant,
      'done_at': FieldKind.instant,
      // The mark that says an Action was stopped at its Timeboxed limit
      // (issue #49). Nullable: a peer on an older build skips a field it
      // does not know (ADR-0039) and reads the row as an ordinary
      // superseded Action.
      'stopped_at_limit_at': FieldKind.instant,
    },
    requiredColumns: {'outcome_id', 'user_id', 'text', 'role', 'created_at'},
    identityColumns: ['id'],
  ),
  tagsCollection: CollectionCodec(
    collection: tagsCollection,
    table: 'tags',
    columns: {
      'name': FieldKind.text,
      'color': FieldKind.text,
      'type': FieldKind.text,
      'user_id': FieldKind.text,
      'removed_at': FieldKind.instant,
    },
    requiredColumns: {'name', 'type', 'user_id'},
    identityColumns: ['id'],
  ),
  capturesCollection: CollectionCodec(
    collection: capturesCollection,
    table: 'captures',
    columns: {
      'title': FieldKind.text,
      'notes': FieldKind.text,
      'capture_source': FieldKind.text,
      'source_app_name': FieldKind.text,
      'source_link': FieldKind.text,
      'source_package': FieldKind.text,
      'source_package_label': FieldKind.text,
      'created_at': FieldKind.instant,
      'clarified_at': FieldKind.instant,
      'updated_at': FieldKind.instant,
      'user_id': FieldKind.text,
    },
    requiredColumns: {'title', 'created_at', 'user_id'},
    identityColumns: ['id'],
  ),
  timeLogsCollection: CollectionCodec(
    collection: timeLogsCollection,
    table: 'time_logs',
    columns: {
      'user_id': FieldKind.text,
      'task_id': FieldKind.text,
      'action_id': FieldKind.text,
      // TEXT columns: opaque pass-through, never parsed.
      'started_at': FieldKind.text,
      'ended_at': FieldKind.text,
      'focus_session_id': FieldKind.text,
    },
    requiredColumns: {'user_id', 'task_id', 'started_at'},
    identityColumns: ['id'],
  ),
  sprintsCollection: CollectionCodec(
    collection: sprintsCollection,
    table: 'sprints',
    columns: {
      'user_id': FieldKind.text,
      'action_id': FieldKind.text,
      // TEXT columns holding canonical millisecond instants: opaque pass-through.
      'started_at': FieldKind.text,
      'ended_at': FieldKind.text,
      'planned_duration_minutes': FieldKind.integer,
    },
    requiredColumns: {'user_id', 'started_at', 'planned_duration_minutes'},
    identityColumns: ['id'],
  ),
  focusSessionsCollection: CollectionCodec(
    collection: focusSessionsCollection,
    table: 'focus_sessions',
    columns: {
      'user_id': FieldKind.text,
      'started_at': FieldKind.text,
      'ended_at': FieldKind.text,
      'current_task_id': FieldKind.text,
    },
    requiredColumns: {'user_id', 'started_at'},
    identityColumns: ['id'],
  ),
  todoTagsCollection: CollectionCodec(
    collection: todoTagsCollection,
    table: 'todo_tags',
    columns: {
      'todo_id': FieldKind.text,
      'tag_id': FieldKind.text,
      ..._junctionUserId,
    },
    requiredColumns: {'todo_id', 'tag_id', 'user_id'},
    identityColumns: ['todo_id', 'tag_id'],
  ),
  captureOutcomesCollection: CollectionCodec(
    collection: captureOutcomesCollection,
    table: 'capture_outcomes',
    columns: {
      'capture_id': FieldKind.text,
      'outcome_id': FieldKind.text,
      'created_at': FieldKind.instant,
      ..._junctionUserId,
    },
    requiredColumns: {'capture_id', 'outcome_id', 'created_at', 'user_id'},
    identityColumns: ['capture_id', 'outcome_id'],
  ),
  captureTagsCollection: CollectionCodec(
    collection: captureTagsCollection,
    table: 'capture_tags',
    columns: {
      'capture_id': FieldKind.text,
      'tag_id': FieldKind.text,
      ..._junctionUserId,
    },
    requiredColumns: {'capture_id', 'tag_id', 'user_id'},
    identityColumns: ['capture_id', 'tag_id'],
  ),
  focusSessionTasksCollection: CollectionCodec(
    collection: focusSessionTasksCollection,
    table: 'focus_session_tasks',
    columns: {
      'focus_session_id': FieldKind.text,
      'task_id': FieldKind.text,
      'position': FieldKind.integer,
      'disposition': FieldKind.text,
      'pinned_start_at': FieldKind.instant,
      'added_during_execution_at': FieldKind.instant,
      'batch_id': FieldKind.text,
      'batch_suggestion_declined_at': FieldKind.instant,
      ..._junctionUserId,
    },
    requiredColumns: {'focus_session_id', 'task_id', 'position', 'user_id'},
    identityColumns: ['focus_session_id', 'task_id'],
  ),
  focusSessionDispositionsCollection: CollectionCodec(
    collection: focusSessionDispositionsCollection,
    table: 'focus_session_dispositions',
    columns: {
      'focus_session_id': FieldKind.text,
      'task_id': FieldKind.text,
      'disposition': FieldKind.text,
      ..._junctionUserId,
    },
    requiredColumns: {'focus_session_id', 'task_id', 'user_id'},
    identityColumns: ['focus_session_id', 'task_id'],
  ),
  focusSessionPlanningBypassesCollection: CollectionCodec(
    collection: focusSessionPlanningBypassesCollection,
    table: 'focus_session_planning_bypasses',
    columns: {
      'focus_session_id': FieldKind.text,
      'task_id': FieldKind.text,
      'recorded_at': FieldKind.instant,
      ..._junctionUserId,
    },
    requiredColumns: {
      'focus_session_id',
      'task_id',
      'recorded_at',
      'user_id',
    },
    identityColumns: ['focus_session_id', 'task_id'],
  ),
  focusSessionReschedulesCollection: CollectionCodec(
    collection: focusSessionReschedulesCollection,
    table: 'focus_session_reschedules',
    columns: {
      'focus_session_id': FieldKind.text,
      'task_id': FieldKind.text,
      'recorded_at': FieldKind.instant,
      ..._junctionUserId,
    },
    requiredColumns: {'focus_session_id', 'task_id', 'recorded_at', 'user_id'},
    identityColumns: ['focus_session_id', 'task_id'],
  ),
  outcomeBypassDecisionsCollection: CollectionCodec(
    collection: outcomeBypassDecisionsCollection,
    table: 'outcome_bypass_decisions',
    columns: {
      'task_id': FieldKind.text,
      'decision': FieldKind.text,
      'decided_at': FieldKind.instant,
      'user_id': FieldKind.text,
    },
    requiredColumns: {'task_id', 'decision', 'decided_at', 'user_id'},
    identityColumns: ['id'],
  ),
  // The KV collection. Its entity id is `preferenceEntityId(workspace, key)`
  // (the shipped KV policy), and its `value` field is the one the
  // Conflict Strategy registry arbitrates. Identity is the domain key
  // `(user_id, key)` rather than `id`: the DAO now mints the row under the
  // derivation, and locating by the domain key is what still realigns a row a
  // pre-#550 device created at random — the same correction it applies to
  // `focus_session_tasks.id`.
  userPreferencesCollection: CollectionCodec(
    collection: userPreferencesCollection,
    table: 'user_preferences',
    columns: {
      'user_id': FieldKind.text,
      'key': FieldKind.text,
      'value': FieldKind.text,
      'updated_at': FieldKind.text,
    },
    requiredColumns: {'user_id', 'key', 'updated_at'},
    identityColumns: ['user_id', 'key'],
  ),
  // The named places (issue #239). Ordinary id-addressed entities: the row id
  // is the entity id, and the fields merge last-write-wins. The point is
  // carried as microdegrees and the area as a radius in metres, because the
  // wire format has no float.
  placesCollection: CollectionCodec(
    collection: placesCollection,
    table: 'places',
    columns: {
      'user_id': FieldKind.text,
      // named | pin — a pin belongs to the one Action that points at it.
      'kind': FieldKind.text,
      'name': FieldKind.text,
      'latitude_microdegrees': FieldKind.integer,
      'longitude_microdegrees': FieldKind.integer,
      'radius_meters': FieldKind.integer,
      'created_at': FieldKind.instant,
      'updated_at': FieldKind.instant,
      // The hours a named place carries (issue #1074): the window that gives
      // them, or the place's own hours, and the zone they are read on. All
      // three are optional, so an older peer skips them and reads a place
      // with no hours — which hides nothing.
      'time_window_id': FieldKind.text,
      'hours': FieldKind.text,
      'time_zone': FieldKind.text,
    },
    requiredColumns: {
      'user_id',
      'kind',
      'latitude_microdegrees',
      'longitude_microdegrees',
      'radius_meters',
      'created_at',
    },
    identityColumns: ['id'],
  ),
  // The named time windows (issue #239). The hours travel as the canonical
  // JSON the model encodes, byte for byte.
  timeWindowsCollection: CollectionCodec(
    collection: timeWindowsCollection,
    table: 'time_windows',
    columns: {
      'user_id': FieldKind.text,
      'name': FieldKind.text,
      'hours': FieldKind.text,
      'created_at': FieldKind.instant,
      'updated_at': FieldKind.instant,
    },
    requiredColumns: {'user_id', 'name', 'hours', 'created_at'},
    identityColumns: ['id'],
  ),
  // The Projects (issue #1761). Fields merge last-write-wins and Projects are
  // never folded by name.
  projectsCollection: CollectionCodec(
    collection: projectsCollection,
    table: 'projects',
    columns: {
      'user_id': FieldKind.text,
      'name': FieldKind.text,
      'project_place': FieldKind.text,
      // Declared TEXT on the table, so it passes through opaque.
      'last_used_at': FieldKind.text,
      'created_at': FieldKind.instant,
      'updated_at': FieldKind.instant,
    },
    requiredColumns: {'user_id', 'name', 'created_at'},
    identityColumns: ['id'],
  ),
  // What an Outcome starts after (issue #1334). A junction whose domain
  // identity is the pair, so the same link made on two devices is one entity.
  // `linked_at` is declared TEXT on the table, so it passes through opaque and
  // both devices order links the same way.
  outcomeStartsAfterCollection: CollectionCodec(
    collection: outcomeStartsAfterCollection,
    table: 'outcome_starts_after',
    columns: {
      'outcome_id': FieldKind.text,
      'starts_after_outcome_id': FieldKind.text,
      'linked_at': FieldKind.text,
      ..._junctionUserId,
    },
    requiredColumns: {
      'outcome_id',
      'starts_after_outcome_id',
      'linked_at',
      'user_id',
    },
    identityColumns: ['outcome_id', 'starts_after_outcome_id'],
  ),
};
