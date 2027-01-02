/// DAO for GTD views: next actions, waiting for, maybe, by-folder, by-area.
library;

import 'package:drift/drift.dart';

import '../../models/estimate_accuracy.dart';
import '../../models/follow_up_change.dart';
import '../../models/intent.dart';
import '../../models/outcome_filter.dart';
import '../../models/outcome_priority.dart';
import '../../models/outcome_title_match.dart';
import '../../models/time_choice.dart';
import '../../models/time_context.dart';
import '../../models/routing_kind.dart';
import '../../models/shown_follow_up.dart';
import '../../models/sublist_choice.dart';
import '../../sync/collection_codecs.dart';
import '../../sync/ids.dart' show startsAfterIdFor;
import '../gtd_database.dart';
import 'action_dao.dart' show ActionDao;
import 'capture_dao.dart' show captureOutcomeIdFor;
import 'focus_session_dao.dart'
    show
        FocusSessionDao,
        focusSessionPlanningBypassIdFor,
        focusSessionRescheduleIdFor;
import 'id_chunks.dart' show idChunks;
import 'tag_dao.dart' show todoTagIdFor;
import 'time_log_dao.dart' show TimeLogDao;

part 'todo_dao.g.dart';

/// The user's local calendar day — the day a **Follow-up** falls due on.
///
/// The read methods that decide Next membership take the day as an argument
/// and fall back to this, so a caller that knows the day (the app clock) and
/// one that does not (a plain read) answer the same question.
DateTime localToday() {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day);
}

/// The `from` date a stored Time context names, when the app can read the
/// value; NULL when it cannot.
///
/// The app reads a Time context with [TimeContext.tryParse]: a value it
/// cannot read names no Follow-up, so the wait stays on Waiting For. This
/// mirrors that parser — valid JSON, an object, no unknown key, a `from`
/// that is a real calendar date, a day set of distinct weekdays, and a
/// window the app can read — so a stored value the app would refuse names
/// no Follow-up here either. A value the app can read but whose `from` is
/// absent names no Follow-up either: there is no date to fall due on.
///
/// The `CASE` is required throughout: `json_extract` raises on malformed
/// JSON and SQLite does not promise to short-circuit `AND`, so one bad
/// stored value would otherwise fail the whole query.
///
/// Keep in step with [TimeContext.tryParse] — the shape it accepts is the
/// shape this accepts.
String _readableTimeContextFromSql(String column) => '''
CASE
  WHEN NOT json_valid($column) THEN NULL
  WHEN json_type($column) IS NOT 'object' THEN NULL
  WHEN EXISTS (
    SELECT 1 FROM json_each($column) k
    WHERE k.key NOT IN ('from', 'days', 'start', 'end')
  ) THEN NULL
  WHEN json_type($column, '\$.from') IS NOT NULL
    AND (
      json_type($column, '\$.from') IS NOT 'text'
      OR json_extract($column, '\$.from')
         NOT GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'
      OR CAST(substr(json_extract($column, '\$.from'), 6, 2) AS INTEGER)
         NOT BETWEEN 1 AND 12
      OR CAST(substr(json_extract($column, '\$.from'), 9, 2) AS INTEGER) < 1
      OR CAST(substr(json_extract($column, '\$.from'), 9, 2) AS INTEGER) > (
        CASE CAST(substr(json_extract($column, '\$.from'), 6, 2) AS INTEGER)
          WHEN 2 THEN 28 + (
            CASE WHEN CAST(substr(json_extract($column, '\$.from'), 1, 4) AS INTEGER) % 4 = 0
                   AND (CAST(substr(json_extract($column, '\$.from'), 1, 4) AS INTEGER) % 100 != 0
                        OR CAST(substr(json_extract($column, '\$.from'), 1, 4) AS INTEGER) % 400 = 0)
                 THEN 1 ELSE 0 END)
          WHEN 4 THEN 30 WHEN 6 THEN 30 WHEN 9 THEN 30 WHEN 11 THEN 30
          ELSE 31
        END)
    ) THEN NULL
  WHEN json_type($column, '\$.days') IS NOT NULL
    AND json_type($column, '\$.days') IS NOT 'array' THEN NULL
  WHEN json_type($column, '\$.days') IS NOT NULL
    AND json_array_length(json_extract($column, '\$.days')) = 0 THEN NULL
  WHEN json_type($column, '\$.days') IS NOT NULL
    AND EXISTS (
      SELECT 1 FROM json_each(json_extract($column, '\$.days')) d
      WHERE d.type IS NOT 'integer' OR d.value < 1 OR d.value > 7
    ) THEN NULL
  WHEN json_type($column, '\$.days') IS NOT NULL
    AND EXISTS (
      SELECT 1 FROM json_each(json_extract($column, '\$.days')) d
      WHERE (
        SELECT COUNT(*) FROM json_each(json_extract($column, '\$.days')) d2
        WHERE d2.value = d.value
      ) > 1
    ) THEN NULL
  WHEN json_type($column, '\$.start') IS NOT NULL
    AND json_type($column, '\$.end') IS NULL THEN NULL
  WHEN json_type($column, '\$.end') IS NOT NULL
    AND json_type($column, '\$.start') IS NULL THEN NULL
  WHEN json_type($column, '\$.start') IS NOT NULL
    AND (
      json_type($column, '\$.start') IS NOT 'text'
      OR json_type($column, '\$.end') IS NOT 'text'
      OR json_extract($column, '\$.start') NOT GLOB '[0-9][0-9]:[0-9][0-9]'
      OR json_extract($column, '\$.end') NOT GLOB '[0-9][0-9]:[0-9][0-9]'
      OR CAST(substr(json_extract($column, '\$.start'), 1, 2) AS INTEGER) > 24
      OR CAST(substr(json_extract($column, '\$.end'), 1, 2) AS INTEGER) > 24
      OR CAST(substr(json_extract($column, '\$.start'), 4, 2) AS INTEGER) > 59
      OR CAST(substr(json_extract($column, '\$.end'), 4, 2) AS INTEGER) > 59
      OR (
        CAST(substr(json_extract($column, '\$.start'), 1, 2) AS INTEGER) = 24
        AND substr(json_extract($column, '\$.start'), 4, 2) <> '00'
      )
      OR (
        CAST(substr(json_extract($column, '\$.end'), 1, 2) AS INTEGER) = 24
        AND substr(json_extract($column, '\$.end'), 4, 2) <> '00'
      )
      OR json_extract($column, '\$.start') >= json_extract($column, '\$.end')
      OR json_type($column, '\$.days') IS NULL
    ) THEN NULL
  ELSE json_extract($column, '\$.from')
END''';

/// Next's PersonBlocker arm (CONTEXT.md § Next): the Outcome waits on no
/// Person, or its **Follow-up** is due.
///
/// A wait — a PersonBlocked Outcome — is on Waiting For only until its
/// Follow-up is due. The Follow-up is due when the Outcome's current Action
/// has no named time window and its Time context's `from` date is today or
/// earlier on the user's local calendar: the same from-date the follow-up
/// notification uses (#692).
///
/// The current Action is the winning one — the row every other read shows
/// (ActionDao's winner rule) — so the list cannot judge a wait by an Action
/// the user never sees. A named window governs the Action's time, so the
/// Time context beside it names no Follow-up.
///
/// The stored Time context is canonical JSON whose `from` is `YYYY-MM-DD`
/// (models/time_context.dart), so the comparison against the caller's day is
/// a comparison of two date keys.
///
/// Binds one `?`: the local day as `YYYY-MM-DD`. A value the app cannot
/// read names no Follow-up
/// ([_readableTimeContextFromSql]), so the wait stays on Waiting For.
String nextPersonArmSql(String outcome) => '''
(
  NOT EXISTS (
    SELECT 1 FROM todo_tags tt
    JOIN tags tg ON tg.id = tt.tag_id
    WHERE tt.todo_id = $outcome.id AND tg.type = 'person'
  )
  OR EXISTS (
    SELECT 1 FROM actions fu
    WHERE fu.outcome_id = $outcome.id AND fu.role = 'current'
      AND fu.id = ${ActionDao.currentActionColumnSubquery('id', '$outcome.id')}
      AND fu.time_window_id IS NULL
      AND (${_readableTimeContextFromSql('fu.time_context')}) <= ?
  )
)''';

/// The SQL a query interpolates to apply an [OutcomeFilter].
///
/// Every value is a bound variable, never text in the SQL, and
/// [variables] are in the order the `?` placeholders appear in [condition].
class OutcomeFilterSql {
  const OutcomeFilterSql({required this.condition, required this.variables});

  /// The filter's active conditions, each in parentheses and joined by
  /// ` AND `; empty when the filter narrows nothing.
  final String condition;

  /// The bound values for [condition]'s placeholders, in their order.
  final List<Variable<Object>> variables;

  /// [condition] as a `WHERE` tail a query can interpolate unconditionally:
  /// `AND … `, or nothing at all when the filter narrows nothing.
  String get andCondition => condition.isEmpty ? '' : 'AND $condition ';
}

@DriftAccessor(tables: [Todos, Tags, TodoTags, Actions])
class TodoDao extends DatabaseAccessor<GtdDatabase> with _$TodoDaoMixin {
  TodoDao(super.db);

  /// Describe an Outcome write on the op-log seam. Only the columns this act
  /// actually changed: field-grain merge is what lets one device's `notes` edit
  /// and another's Action write both survive, and a whole-row re-assertion
  /// under a fresh clock would destroy that.
  void _captureTodo(String todoId, Map<String, Object?> fields) {
    if (fields.isEmpty) return;
    attachedDatabase.opCapture.write(
      collection: todosCollection,
      entityId: todoId,
      fields: fields,
    );
  }

  /// The whole synced row, as the op-log fields a create asserts. Read off the
  /// stored [row] rather than the caller's companion, so client defaults
  /// (`id`, `intent`) are carried at the value SQLite settled on.
  ///
  /// Exactly `collectionCodecs[todosCollection].columns` — the contract test
  /// pins the two sets equal, so a new synced column has one place to be added.
  static Map<String, Object?> _wholeTodoRowFields(Todo row) => {
        'title': row.title,
        'notes': row.notes,
        'priority': row.priority,
        'due_date': encodeInstant(row.dueDate),
        'created_at': encodeInstant(row.createdAt),
        'updated_at': encodeInstant(row.updatedAt),
        'done_at': row.doneAt,
        'intent': row.intent,
        'time_estimate': row.timeEstimate,
        'energy_level': row.energyLevel,
        'capture_source': row.captureSource,
        'location_id': row.locationId,
        'user_id': row.userId,
        'last_clarified_at': encodeInstant(row.lastClarifiedAt),
        'last_next_action_completion_at':
            encodeInstant(row.lastNextActionCompletionAt),
        'project_id': row.projectId,
      };

  /// The op-log fields a partial [companion] describes: only the columns it
  /// actually carries, so an update never re-asserts a column it left alone.
  static Map<String, Object?> _presentTodoFields(TodosCompanion companion) => {
        if (companion.title.present) 'title': companion.title.value,
        if (companion.notes.present) 'notes': companion.notes.value,
        if (companion.priority.present) 'priority': companion.priority.value,
        if (companion.dueDate.present)
          'due_date': encodeInstant(companion.dueDate.value),
        if (companion.createdAt.present)
          'created_at': encodeInstant(companion.createdAt.value),
        if (companion.updatedAt.present)
          'updated_at': encodeInstant(companion.updatedAt.value),
        if (companion.doneAt.present) 'done_at': companion.doneAt.value,
        if (companion.intent.present) 'intent': companion.intent.value,
        if (companion.timeEstimate.present)
          'time_estimate': companion.timeEstimate.value,
        if (companion.energyLevel.present)
          'energy_level': companion.energyLevel.value,
        if (companion.captureSource.present)
          'capture_source': companion.captureSource.value,
        if (companion.locationId.present)
          'location_id': companion.locationId.value,
        if (companion.userId.present) 'user_id': companion.userId.value,
        if (companion.lastClarifiedAt.present)
          'last_clarified_at': encodeInstant(companion.lastClarifiedAt.value),
        if (companion.lastNextActionCompletionAt.present)
          'last_next_action_completion_at':
              encodeInstant(companion.lastNextActionCompletionAt.value),
        if (companion.projectId.present) 'project_id': companion.projectId.value,
      };

  /// Insert the Outcome [id] from [createColumns], or — when it already exists —
  /// update it with exactly the columns [updateColumns] carries.
  ///
  /// The re-runnable write an id-addressed source of record needs: a Nirvana
  /// re-import lands on the same deterministic id and must refresh what the
  /// export owns while leaving everything else as the user has since made it.
  /// So [createColumns] carries the birth facts (`created_at`, the initial
  /// `intent` bucket) and [updateColumns] deliberately does not — a caller
  /// typically builds the former as the latter plus those.
  ///
  /// An UPDATE, never `INSERT OR REPLACE`: REPLACE is delete-then-insert in
  /// SQLite, so it re-defaults every column the companion omits (issue #641) and
  /// fires the declared ON DELETE CASCADE onto the Outcome's Actions and
  /// `capture_outcomes` provenance wherever foreign-key enforcement is on
  /// (latent today — issue #637).
  ///
  /// On the log, the create/update split is the same one [insertOutcome] and
  /// [updateFields] observe: a create asserts the whole codec column set so a
  /// peer that has never seen the Outcome can build it, while an update asserts
  /// only the fields it changed — a whole-row re-assertion under a fresh clock
  /// would clobber a peer's concurrent edit to a column this write never touched.
  Future<void> upsertOutcome({
    required String id,
    required TodosCompanion createColumns,
    required TodosCompanion updateColumns,
  }) async {
    await attachedDatabase.capturing(() async {
      final existing =
          await (select(todos)..where((t) => t.id.equals(id))).getSingleOrNull();
      if (existing == null) {
        await into(todos).insert(createColumns.copyWith(id: Value(id)));
        // Read back rather than trust the companion: `intent`
        // can come from client defaults, and the create assertion must carry
        // the value the row actually holds.
        final created =
            await (select(todos)..where((t) => t.id.equals(id))).getSingle();
        _captureTodo(id, _wholeTodoRowFields(created));
      } else {
        await (update(todos)..where((t) => t.id.equals(id)))
            .write(updateColumns);
        _captureTodo(id, _presentTodoFields(updateColumns));
      }
      attachedDatabase.notifyTodosViewWrite();
    });
  }

  // ---------------------------------------------------------------------------
  // Shared Todo read projection (ADR-0001 story 7 — Action-grain metadata)
  // ---------------------------------------------------------------------------

  /// D2 read rule for `energy_level`: the current Action's value, else the
  /// Outcome column. The COALESCE fallback exists for **Actionless Outcomes** —
  /// a supported, ordinary shape, not a leftover: an Outcome with no next action
  /// still has an effort estimate the user typed, and it must not blank out.
  /// Under the write-side mirror (D1) it resolves to the current Action's value
  /// as soon as one exists. [t] is the `todos` table's SQL alias in the
  /// enclosing query (`'todos'` or `'t'`).
  static String effectiveEnergyLevelSql(String t) =>
      'COALESCE('
      "${ActionDao.currentActionColumnSubquery('energy_level', '$t.id')}, "
      '$t.energy_level)';

  /// D2 read rule for `time_estimate`; see [effectiveEnergyLevelSql].
  static String effectiveTimeEstimateSql(String t) =>
      'COALESCE('
      "${ActionDao.currentActionColumnSubquery('time_estimate', '$t.id')}, "
      '$t.time_estimate)';

  /// The full `todos` column projection every Todo-producing query selects, so
  /// `todos.map(row.data)` hydrates the [Todo] model with **Action-grain**
  /// `energy_level` / `time_estimate` (D2) — leaving UI and providers untouched.
  /// The raw `todos.energy_level` / `time_estimate` columns remain the write
  /// mirror and the Actionless draft store (D1/D3).
  /// `last_next_action_completion_at` is retired (written and read by nothing
  /// else) but still projected so the column round-trips through sync. [t] is
  /// the `todos` table's SQL alias in the enclosing query.
  ///
  /// Queries carrying this projection must list `actions` in `readsFrom` so a
  /// synced Action write re-emits their watchers.
  ///
  /// Time spent is **not** here and no [Todo] carries it: it is a TimeLog
  /// derivation at the Outcome grain, and a surface that displays it reads
  /// [TimeLogDao.totalMinutesForTask] or [TimeLogDao.watchTotalMinutesByTask]
  /// for itself. Projecting it onto a row class would put a value on every
  /// [Todo] that only some queries had derived — the asymmetry the dropped
  /// `time_spent_minutes` column used to hide (issue #604).
  static String todoProjectionSql(String t) =>
      '$t.id, $t.title, $t.notes, $t.priority, $t.due_date, $t.created_at, '
      '$t.updated_at, $t.done_at, $t.intent, '
      '${effectiveTimeEstimateSql(t)} AS time_estimate, '
      '${effectiveEnergyLevelSql(t)} AS energy_level, '
      '$t.capture_source, $t.location_id, $t.user_id, $t.last_clarified_at, '
      '$t.last_next_action_completion_at, $t.project_id';

  /// The SQL that applies [filter] to a query over `todos`: the Labels, the
  /// energy levels and the time-estimate ceiling, in that order.
  ///
  /// One fragment for every filtered list and Search, so the sidebar's filters
  /// mean the same thing everywhere:
  ///
  /// * Labels are AND — the `COUNT(DISTINCT tag_id) = n` shape requires every
  ///   selected Label.
  /// * Energy levels are OR — an Outcome matches any selected level, and one
  ///   with no energy matches none.
  /// * The ceiling passes an estimate at or under it. An estimate of NULL
  ///   compares to nothing, so an unestimated Outcome drops out while a
  ///   ceiling is set.
  ///
  /// Energy and estimate are the effective values the projection reads: the
  /// current Action's, or the Outcome's own when it has none
  /// ([effectiveEnergyLevelSql], [effectiveTimeEstimateSql]).
  ///
  /// The conditions name `todos`, so the fragment needs a query over `todos`
  /// around it. Its placeholders come after the enclosing query's own, so it
  /// goes last in the `WHERE` and its variables last in the variable list.
  static OutcomeFilterSql outcomeFilterSql(OutcomeFilter filter) {
    final conditions = <String>[];
    final variables = <Variable<Object>>[];
    if (filter.labelTagIds.isNotEmpty) {
      final labelTagIds = filter.labelTagIds;
      final placeholders = List.filled(labelTagIds.length, '?').join(', ');
      conditions.add(
        '((SELECT COUNT(DISTINCT tag_id) FROM todo_tags '
        'WHERE todo_id = todos.id '
        'AND tag_id IN ($placeholders)) = ${labelTagIds.length})',
      );
      variables.addAll(labelTagIds.map((id) => Variable<String>(id)));
    }
    if (filter.energyLevels.isNotEmpty) {
      final energyLevels = filter.energyLevels;
      final placeholders = List.filled(energyLevels.length, '?').join(', ');
      conditions
          .add("(${effectiveEnergyLevelSql('todos')} IN ($placeholders))");
      variables.addAll(energyLevels.map((level) => Variable<String>(level)));
    }
    final ceilingMinutes = filter.timeEstimateCeilingMinutes;
    if (ceilingMinutes != null) {
      conditions.add("(${effectiveTimeEstimateSql('todos')} <= ?)");
      variables.add(Variable<int>(ceilingMinutes));
    }
    return OutcomeFilterSql(
      condition: conditions.join(' AND '),
      variables: variables,
    );
  }

  // ---------------------------------------------------------------------------
  // Single-todo helpers
  // ---------------------------------------------------------------------------

  /// Returns a single todo by [todoId], or null if not found.
  ///
  /// Carries the [todoProjectionSql] so the returned [Todo]'s `energyLevel` /
  /// `timeEstimate` resolve to the current Action (D2) — the task-detail
  /// editors read these, and their edits mirror back through
  /// [updateFields], so read and write stay on the same grain.
  Future<Todo?> getTodo(String todoId) {
    return customSelect(
      'SELECT ${todoProjectionSql('todos')} FROM todos WHERE todos.id = ?',
      variables: [Variable(todoId)],
      readsFrom: {todos, actions},
    ).getSingleOrNull().then((r) => r == null ? null : todos.map(r.data));
  }

  /// Stream that re-emits a single todo whenever it (or its current Action)
  /// changes; hydrated with Action-grain metadata via [todoProjectionSql].
  Stream<Todo?> watchTodo(String todoId) {
    return customSelect(
      'SELECT ${todoProjectionSql('todos')} FROM todos WHERE todos.id = ?',
      variables: [Variable(todoId)],
      readsFrom: {todos, actions},
    ).watchSingleOrNull().map((r) => r == null ? null : todos.map(r.data));
  }

  // ---------------------------------------------------------------------------
  // GTD list watchers
  // ---------------------------------------------------------------------------

  /// SQL fragment matching Outcomes that have a current Action — the entity is
  /// the only next-action grain (ADR-0001 story 3). Only `role =
  /// 'current'` counts: a `planned` Action is not engageable (ADR-0004) and a
  /// `superseded` one is history.
  ///
  /// No `TRIM` guard: the Action entity's existence *is* the evidence, and
  /// blank Action text is unrepresentable — [ActionDao.applySetCurrentAction]
  /// rejects it and the backfills never mint it.
  static const _hasCurrentActionClause = '''
EXISTS (
  SELECT 1 FROM actions
  WHERE actions.outcome_id = todos.id AND actions.role = 'current'
)''';

  /// Stream of non-done todos filtered by [intent] and, optionally,
  /// by [filter] and by Next's PersonBlocker arm.
  ///
  /// [filter] is applied by [outcomeFilterSql], the single source of truth for
  /// what the sidebar's selections mean; [OutcomeFilter.none] narrows nothing.
  /// Callers like [watchNext] and [watchSomedayMaybe] vary only by [intent].
  ///
  /// When [nextFollowUpDay] is given the query also applies Next's
  /// PersonBlocker arm ([nextPersonArmSql]): the Outcome is on Next only when
  /// it waits on no Person or its **Follow-up** is due on that day. The day
  /// binds one variable, after the intent variable and before the filter's.
  /// Null by default so other lists (Someday/Maybe, …) keep their semantics.
  ///
  /// Watches `todos` and `actions` always and `todo_tags` when a Label filter
  /// or the PersonBlocker arm is active, so the stream re-emits when either
  /// side changes. The arm also reads `tags` (for `tg.type = 'person'`) and
  /// `actions` (for the current Action), so an Action written here or synced
  /// in from another device re-emits the list.
  Stream<List<Todo>> _watchByIntent({
    required Intent intent,
    OutcomeFilter filter = OutcomeFilter.none,
    DateTime? nextFollowUpDay,
  }) {
    final filterSql = outcomeFilterSql(filter);
    final extraWhere = nextFollowUpDay == null
        ? ''
        : ' AND ${nextPersonArmSql('todos')}';
    final followUpVar = nextFollowUpDay == null
        ? null
        : Variable<String>(TimeContext.dateKey(nextFollowUpDay));
    return customSelect(
      'SELECT ${todoProjectionSql('todos')} FROM todos '
      'WHERE todos.done_at IS NULL AND todos.intent = ?'
      '$extraWhere '
      '${filterSql.andCondition}'
      'ORDER BY todos.created_at',
      variables: [
        Variable(intent.value),
        ?followUpVar,
        ...filterSql.variables,
      ],
      readsFrom: {
        todos,
        actions,
        if (nextFollowUpDay != null || filter.labelTagIds.isNotEmpty) todoTags,
        if (nextFollowUpDay != null) tags,
      },
    ).watch().map((rows) => rows.map((r) => todos.map(r.data)).toList());
  }

  /// Stream of the active Outcomes that sit on Someday/Maybe or on Waiting
  /// For only — the pool the Daily Planning search offers below its Up Next
  /// matches.
  ///
  /// ```text
  /// done_at IS NULL ∧
  ///   (intent='maybe' ∨ (intent='next' ∧ PersonBlocked ∧ Follow-up not due))
  /// ```
  ///
  /// The second branch is exactly the set [watchNext] leaves out: a wait
  /// whose **Follow-up** is not due is on Waiting For and not on Next. Done
  /// and trashed Outcomes are excluded by `done_at` and by the Intent test;
  /// Inbox Captures are not Outcomes and never appear here.
  ///
  /// [followUpDay] is the local day the Follow-up is due on; it defaults to
  /// today. The day binds the first variable, before the filter's.
  ///
  /// [filter] is the filter sidebar's selection, applied by
  /// [outcomeFilterSql] as on every other filtered list.
  Stream<List<Todo>> watchOffUpNextPlanningCandidates({
    OutcomeFilter filter = OutcomeFilter.none,
    DateTime? followUpDay,
  }) {
    final day = followUpDay ?? localToday();
    final filterSql = outcomeFilterSql(filter);
    return customSelect(
      'SELECT ${todoProjectionSql('todos')} FROM todos '
      "WHERE done_at IS NULL AND ("
      "intent = 'maybe' OR "
      "(intent = 'next' AND NOT ${nextPersonArmSql('todos')})) "
      '${filterSql.andCondition}'
      'ORDER BY created_at',
      variables: [
        Variable<String>(TimeContext.dateKey(day)),
        ...filterSql.variables,
      ],
      readsFrom: {todos, todoTags, tags, actions},
    ).watch().map((rows) => rows.map((r) => todos.map(r.data)).toList());
  }

  /// Stream of Outcomes on the Next List.
  ///
  /// The Next List rule is:
  ///
  /// ```text
  /// Next = intent='next' ∧ done_at IS NULL ∧
  ///        (no PersonBlocker ∨ Follow-up due)
  /// ```
  ///
  /// A wait — an Outcome carrying a `Tag(type='person')` — is on Waiting For
  /// only until its **Follow-up** is due: its current Action's Time context
  /// has a `from` date of today or earlier on the user's local calendar.
  /// Until then the Outcome is on neither list, so the daily lists hold only
  /// what the user can act on today. See CONTEXT.md § Next / Waiting For.
  ///
  /// [followUpDay] is the local day the Follow-up is due on; it defaults to
  /// today, so a plain read answers for the user's current day.
  ///
  /// [filter] is the filter sidebar's selection, applied by
  /// [outcomeFilterSql]; the PersonBlocker arm applies under filtering too.
  Stream<List<Todo>> watchNext({
    OutcomeFilter filter = OutcomeFilter.none,
    DateTime? followUpDay,
  }) {
    return _watchByIntent(
      intent: Intent.next,
      filter: filter,
      nextFollowUpDay: followUpDay ?? localToday(),
    );
  }

  /// Stream of every active Outcome carrying [folderTagId], whatever its
  /// Intent (`next` or `maybe`): not done, not trashed.
  ///
  /// Unlike [watchNext] this applies no Next List rule and no context-tag
  /// filter — a Folder's page answers "what is in this folder", so a
  /// someday Outcome or an actionless person-blocked one still shows.
  Stream<List<Todo>> watchByFolder(String folderTagId) {
    return customSelect(
      'SELECT ${todoProjectionSql('todos')} FROM todos '
      'WHERE done_at IS NULL '
      "AND intent IN ('next', 'maybe') "
      'AND EXISTS (SELECT 1 FROM todo_tags tt '
      '            WHERE tt.todo_id = todos.id AND tt.tag_id = ?) '
      'ORDER BY created_at',
      variables: [Variable(folderTagId)],
      readsFrom: {todos, todoTags, actions},
    ).watch().map((rows) => rows.map((r) => todos.map(r.data)).toList());
  }

  /// Stream of every open Outcome a bulk add to [targetTagId] can offer.
  ///
  /// The list is the open Outcomes: not done, not trashed, `next` or `maybe`.
  /// Each row also carries the Outcome's current Folder — an Outcome holds at
  /// most one — and whether it already carries the target, so a selection page
  /// can mark the ones already there and name the Folder a confirm would move
  /// the Outcome out of.
  ///
  /// [filter] is the filter sidebar's selection, applied by
  /// [outcomeFilterSql] as on every other filtered list.
  Stream<List<BulkAddCandidate>> watchBulkAddCandidates(
    String targetTagId, {
    OutcomeFilter filter = OutcomeFilter.none,
  }) {
    final filterSql = outcomeFilterSql(filter);
    return customSelect(
      'SELECT ${todoProjectionSql('todos')}, '
      "(SELECT pt.tag_id FROM todo_tags pt "
      "JOIN tags ptag ON ptag.id = pt.tag_id "
      "WHERE pt.todo_id = todos.id AND ptag.type = '$folderTagType' LIMIT 1) "
      'AS folder_tag_id, '
      "(SELECT ptag.name FROM todo_tags pt "
      "JOIN tags ptag ON ptag.id = pt.tag_id "
      "WHERE pt.todo_id = todos.id AND ptag.type = '$folderTagType' LIMIT 1) "
      'AS folder_name, '
      'EXISTS (SELECT 1 FROM todo_tags it '
      'WHERE it.todo_id = todos.id AND it.tag_id = ?) AS in_target '
      'FROM todos '
      'WHERE done_at IS NULL '
      "AND intent IN ('next', 'maybe') "
      '${filterSql.andCondition}'
      'ORDER BY created_at',
      variables: [Variable(targetTagId), ...filterSql.variables],
      readsFrom: {todos, todoTags, tags, actions},
    ).watch().map((rows) => rows
        .map((row) => BulkAddCandidate(
              outcome: todos.map(row.data),
              folderTagId: row.read<String?>('folder_tag_id'),
              folderName: row.read<String?>('folder_name'),
              inTarget: row.read<int>('in_target') == 1,
            ))
        .toList());
  }

  /// The ids in [ids] that are still open Outcomes: not done, not trashed,
  /// and still Next or Someday/Maybe.
  ///
  /// Used to drop a ticked Outcome that a sync completed or trashed while
  /// the page was open. An Outcome that is merely hidden by a search term or
  /// a filter stays open, and stays ticked.
  ///
  /// The ids go in chunks: SQLite binds one variable per id, so a long
  /// selection would otherwise exceed the bound-variable ceiling and the
  /// lookup would fail.
  Future<Set<String>> openOutcomeIds(Set<String> ids) async {
    if (ids.isEmpty) return <String>{};
    final open = <String>{};
    for (final chunk in idChunks(ids)) {
      final rows = await (select(todos)
            ..where((t) =>
                t.id.isIn(chunk) &
                t.doneAt.isNull() &
                t.intent.isIn(['next', 'maybe'])))
          .map((t) => t.id)
          .get();
      open.addAll(rows);
    }
    return open;
  }

  /// Stream of "Waiting For" todos.
  ///
  /// Returns non-done, intent='next' todos that have at least one
  /// person-typed tag. [filter] is the filter sidebar's selection, applied by
  /// [outcomeFilterSql] as on every other filtered list.
  ///
  /// Stays bespoke (rather than wrapping [_watchByIntent]) because the
  /// "at least one person-typed tag" requirement is enforced by a JOIN onto
  /// `tags` filtered by `type='person'` — a JOIN shape the helper does not
  /// model.
  Stream<List<Todo>> watchPersonTagged({
    OutcomeFilter filter = OutcomeFilter.none,
  }) {
    final filterSql = outcomeFilterSql(filter);
    return customSelect(
      'SELECT DISTINCT ${todoProjectionSql('todos')} FROM todos '
      'JOIN todo_tags tt ON tt.todo_id = todos.id '
      'JOIN tags tg ON tg.id = tt.tag_id AND tg.type = ? '
      'WHERE todos.done_at IS NULL '
      'AND todos.intent = ? '
      '${filterSql.andCondition}'
      'ORDER BY todos.created_at',
      variables: [
        Variable('person'),
        Variable('next'),
        ...filterSql.variables,
      ],
      readsFrom: {todos, todoTags, tags, actions},
    ).watch().map((rows) => rows.map((row) => todos.map(row.data)).toList());
  }

  /// Stream of todos grouped by person-tag.
  ///
  /// Each todo appears once per person-tag it carries.  A todo with two
  /// person-tags appears in two entries.  Results are ordered by tag name
  /// then todo creation date — insertion order matches the grouped view.
  ///
  /// [filter] is the filter sidebar's selection, applied by
  /// [outcomeFilterSql] as in [watchPersonTagged]: a Person whose Outcomes
  /// are all filtered out has no group at all.
  Stream<Map<Tag, List<Todo>>> watchPersonTaggedGrouped({
    OutcomeFilter filter = OutcomeFilter.none,
  }) {
    final filterSql = outcomeFilterSql(filter);
    return customSelect(
      // Shared Todo projection (Action-grain energy/time via D2) plus the
      // person-tag columns this grouped view needs.
      'SELECT ${todoProjectionSql('todos')}, '
      '  tg.id AS ptag_id, tg.name AS ptag_name, '
      '  tg.color AS ptag_color, tg.user_id AS ptag_user_id '
      'FROM todos '
      'JOIN todo_tags tt ON tt.todo_id = todos.id '
      'JOIN tags tg ON tg.id = tt.tag_id AND tg.type = ? '
      'WHERE todos.done_at IS NULL '
      '  AND todos.intent = ? '
      '${filterSql.andCondition}'
      'ORDER BY tg.name, todos.created_at',
      variables: [
        Variable('person'),
        Variable('next'),
        ...filterSql.variables,
      ],
      readsFrom: {todos, todoTags, tags, actions},
    ).watch().map((rows) {
      final result = <Tag, List<Todo>>{};
      for (final row in rows) {
        final tag = Tag(
          id: row.read<String>('ptag_id'),
          name: row.read<String>('ptag_name'),
          color: row.readNullable<String>('ptag_color'),
          type: 'person',
          userId: row.read<String>('ptag_user_id'),
        );
        result.putIfAbsent(tag, () => []).add(todos.map(row.data));
      }
      return result;
    });
  }

  /// Stream of maybe-intent todos (intent = 'maybe', done_at IS NULL).
  ///
  /// Every todo is an Outcome, so all are eligible. This is the unfiltered
  /// read: the Someday/Maybe list itself is [watchSomedayDefaultList].
  Stream<List<Todo>> watchSomedayMaybe() {
    return _watchByIntent(intent: Intent.maybe);
  }

  /// Stream of the Someday/Maybe Outcomes in the **default list**: the
  /// `maybe` Outcomes in no Sublist.
  ///
  /// Someday/Maybe is the default list, so this is the list the Someday/Maybe
  /// screen and the nav count read. An Outcome in a Sublist is on that
  /// Sublist's own list instead.
  ///
  /// A link to a Tag that is not a live Sublist does not hold an Outcome out
  /// of this list: a Sublist that was deleted leaves its Outcomes here rather
  /// than in no list at all.
  ///
  /// [filter] is the filter sidebar's selection, applied by
  /// [outcomeFilterSql], the same rule every other filtered list follows.
  Stream<List<Todo>> watchSomedayDefaultList({
    OutcomeFilter filter = OutcomeFilter.none,
  }) {
    return _watchSomedayBySublist(sublistTagId: null, filter: filter);
  }

  /// Stream of the `maybe` Outcomes in the Sublist [sublistTagId].
  ///
  /// An Outcome is in a Sublist while it is `maybe`. The link itself is
  /// dormant: an Outcome moved to Next keeps it and comes back to this Sublist
  /// when it returns to Someday/Maybe.
  ///
  /// [filter] is the filter sidebar's selection, applied by
  /// [outcomeFilterSql] as on Someday/Maybe.
  Stream<List<Todo>> watchSublistOutcomes(
    String sublistTagId, {
    OutcomeFilter filter = OutcomeFilter.none,
  }) {
    return _watchSomedayBySublist(sublistTagId: sublistTagId, filter: filter);
  }

  /// The Someday/Maybe list, split by Sublist.
  ///
  /// A null [sublistTagId] is the default list: the `maybe` Outcomes in no
  /// Sublist. A Sublist id is that Sublist's own list.
  ///
  /// The join to `tags` matters twice: a link to a Tag that is not a Sublist
  /// does not count, and neither does a link to a Tag whose row is gone.
  ///
  /// The variables bind in the order the SQL reads them: the intent, then the
  /// Sublist id (only for a Sublist list), then the filter's.
  Stream<List<Todo>> _watchSomedayBySublist({
    String? sublistTagId,
    OutcomeFilter filter = OutcomeFilter.none,
  }) {
    final filterSql = outcomeFilterSql(filter);
    final sublistArm = sublistTagId == null
        ? 'AND NOT EXISTS (SELECT 1 FROM todo_tags '
            'JOIN tags ON tags.id = todo_tags.tag_id '
            "WHERE todo_tags.todo_id = todos.id AND tags.type = 'sublist')"
        : 'AND EXISTS (SELECT 1 FROM todo_tags '
            'JOIN tags ON tags.id = todo_tags.tag_id '
            'WHERE todo_tags.todo_id = todos.id AND tags.id = ? '
            "AND tags.type = 'sublist')";
    return customSelect(
      'SELECT ${todoProjectionSql('todos')} FROM todos '
      'WHERE todos.done_at IS NULL '
      'AND todos.intent = ? '
      '$sublistArm '
      '${filterSql.andCondition}'
      'ORDER BY todos.created_at',
      variables: [
        Variable(Intent.maybe.value),
        if (sublistTagId != null) Variable(sublistTagId),
        ...filterSql.variables,
      ],
      readsFrom: {todos, todoTags, tags, actions},
    ).watch().map((rows) => rows.map((r) => todos.map(r.data)).toList());
  }

  // ---------------------------------------------------------------------------
  // Done
  // ---------------------------------------------------------------------------

  /// Marks [todoId] as done by setting [done_at] to the current UTC timestamp.
  /// Also stamps [last_clarified_at] since marking done is a clarifying act.
  ///
  /// Achieving the Outcome also **terminates its current Action** as `done`
  /// (ADR-0001 story 4): the user finished that step in the act of finishing
  /// the Outcome, so the Action row records a real completion rather than a
  /// supersession. `planned` rows are left untouched as history, and the
  /// cursor is cleared with the Action-side write so both sides keep agreeing.
  ///
  /// [now] is injectable for deterministic testing; defaults to [DateTime.now].
  ///
  /// Returns the number of affected rows (0 if [todoId] not found, 1 on
  /// success). Inbox callers gate state advancement on a non-zero result.
  Future<int> markDone(String todoId, {DateTime? now}) async {
    final ts = (now ?? DateTime.now()).toUtc();
    final tsIso = ts.toIso8601String();
    late final int affected;
    var actionTerminated = false;
    var logChanged = false;
    await attachedDatabase.capturing(() async {
      affected = await customUpdate(
        'UPDATE todos SET done_at = ?, updated_at = ?, last_clarified_at = ? '
        'WHERE id = ?',
        variables: [
          Variable(tsIso),
          Variable(tsIso),
          Variable(tsIso),
          Variable(todoId),
        ],
        updates: {todos},
        updateKind: UpdateKind.update,
      );
      if (affected > 0) {
        _captureTodo(todoId, {
          // `done_at` is a TEXT column: its stored string travels opaque.
          'done_at': tsIso,
          'updated_at': encodeInstant(ts),
          'last_clarified_at': encodeInstant(ts),
        });
      }
      final effect = await attachedDatabase.actionDao
          .applyCompleteCurrentAction(todoId, ts: ts);
      actionTerminated = effect.changed;
      logChanged = effect.logChanged;
    });
    if (actionTerminated) attachedDatabase.notifyActionsViewWrite();
    // Completing the Outcome closes the current Action's open TimeLog (#476);
    // the `time_logs` view needs the same explicit post-commit notify.
    if (logChanged) attachedDatabase.notifyTimeLogsViewWrite();
    return affected;
  }

  /// The Outcomes that count towards the estimate ledger (issue #51).
  ///
  /// A counted Outcome is Done, not trashed, carries an estimate above zero and
  /// has time logged against it. The estimate and the logged minutes are the
  /// two derivations the Evening Shutdown Settled step shows — the current
  /// Action's estimate else the Outcome's own, and the summed stints — so the
  /// ledger and the day's end can never disagree about what a day cost.
  ///
  /// The whole history is read, not a window: the caller decides which periods
  /// to look at, and the ledger needs to know whether it has ever held a
  /// counted Outcome.
  ///
  /// The logged minutes are read in one grouped pass over `time_logs` and
  /// joined to the Outcomes, not summed once per Outcome: `time_logs` carries
  /// no index on `task_id`, so a correlated sum would scan the log rows again
  /// for every Outcome in the ledger. The arithmetic is the one
  /// [TimeLogDao.totalMinutesSubquery] uses, so the two agree.
  Stream<List<CountedOutcome>> watchCountedOutcomes() {
    return _countedOutcomesQuery().watch().map(_mapCountedOutcomes);
  }

  /// The counted Outcomes, read once.
  ///
  /// The same read as [watchCountedOutcomes], taken once instead of watched:
  /// a surface that shows a settled figure — the Estimate note — must not
  /// hold a live watch.
  Future<List<CountedOutcome>> countedOutcomes() async {
    final rows = await _countedOutcomesQuery().get();
    return _mapCountedOutcomes(rows);
  }

  /// The one query behind both counted-Outcome reads, so the live read and the
  /// one-shot read can never drift apart.
  Selectable<QueryRow> _countedOutcomesQuery() {
    return customSelect(
      'SELECT * FROM ('
      'SELECT t.id AS outcome_id, t.title AS title, t.done_at AS done_at, '
      '${effectiveTimeEstimateSql('t')} AS estimate_minutes, '
      'COALESCE(tl.total_minutes, 0) AS logged_minutes '
      'FROM todos t '
      'LEFT JOIN ${TimeLogDao.totalMinutesByTaskGroupedSubquery()} tl '
      'ON tl.task_id = t.id '
      "WHERE t.done_at IS NOT NULL AND t.intent != 'trash'"
      ') WHERE estimate_minutes > 0 AND logged_minutes > 0 '
      'ORDER BY done_at DESC',
      readsFrom: {todos, actions, attachedDatabase.timeLogs},
    );
  }

  /// The rows of the counted-Outcome query as counted Outcomes.
  List<CountedOutcome> _mapCountedOutcomes(List<QueryRow> rows) {
    final outcomes = <CountedOutcome>[];
    for (final row in rows) {
      // `done_at` is ISO-8601 UTC text. A row whose text cannot be read is
      // not a counted Outcome: it cannot be placed in a period, so it is
      // left out rather than counted at the wrong end of one.
      final doneAtUtc = DateTime.tryParse(row.read<String>('done_at'));
      if (doneAtUtc == null) continue;
      outcomes.add(CountedOutcome(
        outcomeId: row.read<String>('outcome_id'),
        title: row.read<String>('title'),
        estimateMinutes: row.read<int>('estimate_minutes'),
        loggedMinutes: row.read<int>('logged_minutes'),
        doneAtUtc: doneAtUtc.toUtc(),
      ));
    }
    return outcomes;
  }

  /// Stream of completed todos, ordered by [done_at] descending.
  ///
  /// Done means "completed and not deleted." Trashed rows are excluded so
  /// the Done list isn't polluted by tasks the user has explicitly removed,
  /// even if a `done_at` timestamp survived the trash transition (#278).
  /// Outcomes that should have a due-date notification: due-dated,
  /// not done and not trashed. Someday/Maybe Outcomes stay in — only
  /// completion, deletion, trashing and removing the due date cancel it.
  Stream<List<Todo>> watchDueDateNotificationCandidates() {
    return (select(todos)
          ..where((t) =>
              t.dueDate.isNotNull() &
              t.doneAt.isNull() &
              t.intent.equals('trash').not()))
        .watch();
  }

  /// Stream of completed Outcomes — the Done record surface.
  ///
  /// [filter] is the filter sidebar's selection, applied by
  /// [outcomeFilterSql] as on the other filtered lists.
  Stream<List<Todo>> watchDone({OutcomeFilter filter = OutcomeFilter.none}) {
    final filterSql = outcomeFilterSql(filter);
    return customSelect(
      'SELECT ${todoProjectionSql('todos')} FROM todos '
      "WHERE done_at IS NOT NULL AND intent != 'trash' "
      '${filterSql.andCondition}'
      'ORDER BY done_at DESC',
      variables: filterSql.variables,
      readsFrom: {
        todos,
        actions,
        if (filter.labelTagIds.isNotEmpty) todoTags,
      },
    ).watch().map((rows) => rows.map((r) => todos.map(r.data)).toList());
  }

  // ---------------------------------------------------------------------------
  // Trash
  // ---------------------------------------------------------------------------

  /// Stream of trashed todos — the Trash List surface.
  ///
  /// Membership per CONTEXT.md § GTD Core: `Intent = trash`, regardless of
  /// Completion. A completed-then-trashed Outcome surfaces here and only
  /// here — [watchDone] excludes trashed rows, keeping Done and Trash
  /// disjoint (#278).
  ///
  /// Ordering approximates "newest-trashed first" without a dedicated
  /// `trashed_at` column: every write path into trash stamps
  /// `last_clarified_at` ([setIntent], [applyRouting]), and any later
  /// clarifying act on a trashed row either restores it out of Trash or is
  /// a rare direct edit, so the stamp is a faithful proxy for the trashing
  /// act. `updated_at` / `created_at` are fallbacks for legacy rows that
  /// predate the stamp. All three columns store ISO-8601 text, so
  /// lexicographic DESC is chronological.
  ///
  /// [filter] is the filter sidebar's selection, applied by
  /// [outcomeFilterSql] as on the other filtered lists.
  Stream<List<Todo>> watchTrash({OutcomeFilter filter = OutcomeFilter.none}) {
    final filterSql = outcomeFilterSql(filter);
    return customSelect(
      'SELECT ${todoProjectionSql('todos')} FROM todos '
      "WHERE intent = 'trash' "
      '${filterSql.andCondition}'
      'ORDER BY COALESCE(last_clarified_at, updated_at, created_at) DESC',
      variables: filterSql.variables,
      readsFrom: {
        todos,
        actions,
        if (filter.labelTagIds.isNotEmpty) todoTags,
      },
    ).watch().map((rows) => rows.map((r) => todos.map(r.data)).toList());
  }

  // ---------------------------------------------------------------------------
  // Bulk id lookup
  // ---------------------------------------------------------------------------

  /// Stream of [Todo] rows whose [id] is in [ids], ordered by creation date.
  ///
  /// Returns an empty stream when [ids] is empty.
  ///
  /// When [filter] is active only rows it lets through are returned.
  /// `todo_tags` joins `readsFrom` under a Label filter, so a Label change
  /// re-emits the rows.
  Stream<List<Todo>> watchTodosById(List<String> ids,
      {OutcomeFilter filter = OutcomeFilter.none}) {
    if (ids.isEmpty) return Stream.value([]);
    final placeholders = ids.map((_) => '?').join(', ');
    final filterSql = outcomeFilterSql(filter);
    return customSelect(
      'SELECT ${todoProjectionSql('todos')} FROM todos '
      'WHERE id IN ($placeholders) '
      '${filterSql.andCondition}'
      'ORDER BY created_at',
      variables: [...ids.map(Variable.new), ...filterSql.variables],
      readsFrom: {
        todos,
        actions,
        if (filter.labelTagIds.isNotEmpty) todoTags,
      },
    ).watch().map((rows) => rows.map((r) => todos.map(r.data)).toList());
  }

  /// Updates the due date for a scheduled task (reschedule without state change).
  ///
  /// Stamps [last_clarified_at]: a due-date edit is a clarifying micro-act
  /// per CONTEXT.md ("Clarification stamps last_clarified_at per micro-act").
  ///
  /// [now] overrides the timestamp used for [updatedAt]; defaults to
  /// [DateTime.now()]. Pass an explicit value in tests for determinism.
  Future<void> rescheduleTask(String id, DateTime newDueDate,
      {DateTime? now}) async {
    // Normalised once: the op carries `encodeInstant(ts)`, which is UTC, so a
    // caller passing a local `now` would otherwise leave `updated_at` and its
    // op disagreeing.
    final ts = (now ?? DateTime.now()).toUtc();
    await attachedDatabase.capturing(() async {
      await _recordRescheduleIfMovedLater(id, newDueDate, ts);
      await (update(todos)..where((t) => t.id.equals(id))).write(TodosCompanion(
        // Store UTC so Drift's storeDateTimeAsText path emits a standard
        // ISO-8601 string (no leading-space offset). An offset-bearing spelling
        // like "...000 +05:30" is not what the op log's instant encoding
        // accepts, so a local-time row would author an op nothing can read
        // back (`sync/collection_codecs.dart`).
        dueDate: Value(newDueDate.toUtc()),
        lastClarifiedAt: Value(ts),
        updatedAt: Value(ts),
      ));
      _captureTodo(id, {
        'due_date': encodeInstant(newDueDate),
        'last_clarified_at': encodeInstant(ts),
        'updated_at': encodeInstant(ts),
      });
      attachedDatabase.notifyTodosViewWrite();
    });
  }

  /// A Bypassed signal: records that the due date of [todoId] was pushed
  /// **later** while the Outcome sits on the Plan of the open FocusSession.
  ///
  /// Counts only an *existing* due date moved later — a first due date, a clear
  /// or an earlier date is not a pass-over — and only with a session open and
  /// the Outcome on its Plan. Lives here, not in a screen, so every edit surface
  /// (Outcome detail, peek sheet, clarify card) counts the same way. Must run
  /// inside the caller's capturing scope and **before** the due-date write,
  /// because it reads the date being replaced.
  Future<void> _recordRescheduleIfMovedLater(
    String todoId,
    DateTime newDueDate,
    DateTime recordedAt,
  ) async {
    final previous = await (select(todos)..where((t) => t.id.equals(todoId)))
        .getSingleOrNull();
    final previousDueDate = previous?.dueDate;
    if (previousDueDate == null || !newDueDate.isAfter(previousDueDate)) return;
    final db = attachedDatabase;
    final planRows = await db.customSelect(
      // The globally active session is chosen first (same tie-break as every
      // other reader), then Plan membership is tested against that one only.
      'SELECT fs.id AS session_id, fs.user_id AS user_id '
      'FROM (SELECT id, user_id FROM focus_sessions WHERE ended_at IS NULL '
      '      ${FocusSessionDao.openSessionWinnerFirstSql} LIMIT 1) fs '
      'WHERE EXISTS (SELECT 1 FROM focus_session_tasks fst '
      '              WHERE fst.focus_session_id = fs.id AND fst.task_id = ?)',
      variables: [Variable<String>(todoId)],
      readsFrom: {db.focusSessions, db.focusSessionTasks},
    ).get();
    if (planRows.isEmpty) return;
    final sessionId = planRows.first.read<String>('session_id');
    final userId = planRows.first.read<String>('user_id');
    final rescheduleId = focusSessionRescheduleIdFor(sessionId, todoId);
    final at = recordedAt.toUtc();
    await db.into(db.focusSessionReschedules).insert(
          FocusSessionReschedulesCompanion(
            id: Value(rescheduleId),
            focusSessionId: Value(sessionId),
            taskId: Value(todoId),
            recordedAt: Value(at),
            userId: Value(userId),
          ),
          mode: InsertMode.insertOrReplace,
        );
    db.opCapture.write(
      collection: focusSessionReschedulesCollection,
      entityId: rescheduleId,
      fields: {
        'focus_session_id': sessionId,
        'task_id': todoId,
        'recorded_at': encodeInstant(at),
        'user_id': userId,
      },
    );
  }

  /// Whether the `todos` row [todoId] is present. Called inside a write's
  /// transaction so the answer cannot go stale before that write lands.
  Future<bool> _todoRowExists(String todoId) async =>
      await (select(todos)..where((t) => t.id.equals(todoId))).getSingleOrNull() !=
      null;

  /// Whether any of [todoIds] still has a `todos` row. The batch route uses it
  /// to tell a batch with nothing left to route from a route that must be
  /// refused for what it carries.
  ///
  /// The ids go in chunks, and the first chunk with a row answers: SQLite
  /// binds one variable per id, so a long selection bound in one statement
  /// would exceed the bound-variable ceiling and fail before the batch
  /// routes.
  Future<bool> _anyTodoRowExists(Set<String> todoIds) async {
    for (final chunk in idChunks(todoIds)) {
      final present = await (select(todos)..where((t) => t.id.isIn(chunk)))
          .map((t) => t.id)
          .get();
      if (present.isNotEmpty) return true;
    }
    return false;
  }

  /// The follow-up date each of [outcomeIds] carries, with the Action it was
  /// read from — what a sheet over several Outcomes shows when it opens, and
  /// what a removal from that sheet travels with.
  ///
  /// There is one key for each Outcome that still has a `todos` row. The value
  /// is null when it has no current Action or that Action has no from-date. A
  /// deleted Outcome gets no key.
  Future<Map<String, ShownFollowUp?>> followUpsShownFor(
      Set<String> outcomeIds) async {
    final shown = <String, ShownFollowUp?>{};
    for (final chunk in idChunks(outcomeIds)) {
      final present = await (select(todos)..where((t) => t.id.isIn(chunk)))
          .map((t) => t.id)
          .get();
      for (final id in present) {
        final action = await attachedDatabase.actionDao.getCurrentAction(id);
        final date = TimeContext.tryParse(action?.timeContext)?.fromDate;
        shown[id] = action == null || date == null
            ? null
            : ShownFollowUp(actionId: action.id, date: date);
      }
    }
    return shown;
  }

  // ---------------------------------------------------------------------------
  // Intent mutations (orthogonal to GTD state)
  // ---------------------------------------------------------------------------

  /// Sets the [intent] column for a todo without touching its GTD state.
  /// Also stamps [last_clarified_at] since a state transition is a clarifying act.
  ///
  /// [intent] must be one of: next | maybe | trash.
  /// [now] overrides the timestamp used for [updatedAt]; defaults to [DateTime.now()].
  Future<void> setIntent(String todoId, Intent intent, {DateTime? now}) async {
    final tsInstant = (now ?? DateTime.now()).toUtc();
    final ts = tsInstant.toIso8601String();
    await attachedDatabase.capturing(() async {
      await customUpdate(
        'UPDATE todos SET intent = ?, updated_at = ?, last_clarified_at = ? WHERE id = ?',
        variables: [
          Variable(intent.value),
          Variable(ts),
          Variable(ts),
          Variable(todoId),
        ],
        updates: {todos},
        updateKind: UpdateKind.update,
      );
      // Trash is a plain field write on a live entity — the Outcome stays
      // alive, in Trash. The only hard delete is [deleteOutcome].
      _captureTodo(todoId, {
        'intent': intent.value,
        'updated_at': encodeInstant(tsInstant),
        'last_clarified_at': encodeInstant(tsInstant),
      });
    });
  }

  /// Defers a todo to the "maybe" list by setting intent = 'maybe'.
  ///
  /// Does not alter the GTD state — intent is orthogonal to state.
  Future<void> deferTaskToMaybe(String todoId, {DateTime? now}) =>
      setIntent(todoId, Intent.maybe, now: now);

  /// Stamps [last_clarified_at] to now for [todoId].
  ///
  /// Escape hatch for clarifying micro-acts whose primary write happens on
  /// another table (e.g. person-tag — a PersonBlocker — assignment writes a
  /// row to `todo_tags`, but the Outcome itself needs its clarification
  /// timestamp updated). DAO methods that mutate `todos` directly stamp
  /// internally and do not need this helper.
  ///
  /// Returns `true` iff the Outcome was present and got stamped. The presence
  /// check runs inside the write's own transaction, so a row hard-deleted
  /// (e.g. by sync) before the write reports `false` and writes nothing.
  ///
  /// [now] overrides the timestamp for deterministic testing.
  Future<bool> stampLastClarifiedAt(String todoId, {DateTime? now}) async {
    final ts = (now ?? DateTime.now()).toUtc();
    final landed = await attachedDatabase.capturing(() async {
      if (!await _todoRowExists(todoId)) return false;
      await (update(todos)..where((t) => t.id.equals(todoId))).write(
          TodosCompanion(
        lastClarifiedAt: Value(ts),
        updatedAt: Value(ts),
      ));
      _captureTodo(todoId, {
        'last_clarified_at': encodeInstant(ts),
        'updated_at': encodeInstant(ts),
      });
      return true;
    });
    if (landed) attachedDatabase.notifyTodosViewWrite();
    return landed;
  }

  /// Writes the Outcome's `current` Action from a single phrase and stamps
  /// [last_clarified_at] atomically (ADR-0001 story 2).
  ///
  /// Used by inbox-clarify (to record the task title as the default action) and
  /// by the review step's "Update next action" action.
  ///
  /// This is the **one-field** surface — one phrase in, the `current` Action
  /// out — and it writes only `actions` plus the Outcome's clarification
  /// stamp; no Outcome column holds a next-action phrase.
  /// A non-blank text sets/edits the `current` Action; a blank text clears it
  /// (the blank→Actionless normalisation, expressed on the Action side as a
  /// supersession with no replacement).
  Future<void> setCurrentActionText(
      String todoId, String text, {DateTime? now}) async {
    final ts = (now ?? DateTime.now()).toUtc();
    final normalized = text.trim();
    final logChanged = await attachedDatabase.capturing(
        () => _applySetCurrentActionText(todoId, normalized, ts));
    // The GTD lists read across `todos` and `actions`, so a watcher naming one
    // must hear about a write to the other; notify both explicitly rather than
    // relying on Drift's per-table invalidation (#342).
    attachedDatabase.notifyTodosViewWrite();
    attachedDatabase.notifyActionsViewWrite();
    // A blank text supersedes the current Action, closing its open TimeLog
    // (#476); `time_logs` is a view too, so it needs the same explicit notify.
    if (logChanged) attachedDatabase.notifyTimeLogsViewWrite();
  }

  /// Runs [write] only if local storage holds Outcome [todoId] when the
  /// transaction commits. The existence check and [write] share one
  /// [GtdDatabase.capturing] transaction, so a delete cannot slip between them.
  /// Returns whether the write landed; a skipped write authors no op and sends
  /// no view notify. Surfaces use this instead of latching "subject missing"
  /// themselves (#447).
  Future<bool> writeIfOutcomePresent(
    String todoId,
    Future<void> Function() write,
  ) {
    return attachedDatabase.capturing(() async {
      if (!await _todoRowExists(todoId)) return false;
      await write();
      return true;
    });
  }

  /// Transaction body of [setCurrentActionText]: the Action write and the
  /// `last_clarified_at` / `updated_at` stamp, encoded once. Runs inside the
  /// caller's transaction; the caller notifies after commit. [normalized] is
  /// already trimmed — blank makes the Outcome Actionless (the blank→NULL
  /// normalisation, expressed as a supersession with no replacement).
  ///
  /// The stamp is written here rather than left to [ActionDao] because these
  /// surfaces stamp even when the Action write is a no-op (re-submitting the
  /// identical phrase is still a clarifying micro-act).
  ///
  /// Returns whether a `time_logs` row changed (the blank→supersede path closes
  /// the current Action's open log, issue #476) so the caller can fire the
  /// TimeLog view notification after commit.
  Future<bool> _applySetCurrentActionText(
      String todoId, String normalized, DateTime ts) async {
    await (update(todos)..where((t) => t.id.equals(todoId)))
        .write(TodosCompanion(
      lastClarifiedAt: Value(ts),
      updatedAt: Value(ts),
    ));
    _captureTodo(todoId, {
      'last_clarified_at': encodeInstant(ts),
      'updated_at': encodeInstant(ts),
    });
    if (normalized.isEmpty) {
      final effect = await attachedDatabase.actionDao
          .applySupersedeCurrentAction(todoId, ts: ts);
      return effect.logChanged;
    }
    await attachedDatabase.actionDao
        .applySetCurrentAction(todoId, normalized, ts: ts);
    return false;
  }

  // ---------------------------------------------------------------------------
  // Re-clarification surface (issue #237)
  // ---------------------------------------------------------------------------

  /// The latest **Action termination** for the Outcome: the `done_at` of its
  /// most recently completed Action (`updated_at` / `created_at` only as
  /// fallbacks for a foreign row that arrived without one).
  ///
  /// `superseded` rows are deliberately excluded (ADR-0001 story 4). Every
  /// app-side supersession stamps `last_clarified_at` with the same timestamp
  /// it writes to the retired row, so `last_clarified_at < updated_at` is never
  /// true for an honest one; the only `superseded` rows that could outrun the
  /// stamp are the non-stamping *repairs* (multi-current convergence, the
  /// startup sweep), and reading those as engagement would flip an Outcome
  /// Stale on repair alone.
  static const _latestActionTerminationClause = '''
(SELECT MAX(COALESCE(actions.done_at, actions.updated_at, actions.created_at))
 FROM actions
 WHERE actions.outcome_id = todos.id AND actions.role = 'done')''';

  static final _needsReviewWhere = '''
done_at IS NULL
AND intent = 'next'
AND (
  ($_latestActionTerminationClause IS NOT NULL
      AND (last_clarified_at IS NULL
           OR last_clarified_at < $_latestActionTerminationClause))
  OR (
    (last_clarified_at IS NULL OR last_clarified_at < ?)
    AND NOT $_hasCurrentActionClause
    AND NOT EXISTS (
      SELECT 1 FROM todo_tags tt
      JOIN tags tg ON tg.id = tt.tag_id
      WHERE tt.todo_id = todos.id AND tg.type = 'person'
    )
  )
)
AND ${nextPersonArmSql('todos')}''';

  /// One-shot snapshot of **Next minus Waiting For**: the active next-action
  /// Outcomes that carry **no** person-typed tag.
  ///
  /// The Weekly Review wizard's Next step takes this. The wizard loads every
  /// step's snapshot when the ceremony starts, and its Waiting For step
  /// already reviews every wait — so the Next step must leave the waits out,
  /// or a due **Follow-up** would be reviewed twice. Under Next's rule that
  /// set is exactly "Intent next, not done, no PersonBlocker", so the query
  /// is right as it is.
  Future<List<Todo>> getNextExcludingPersonTagged() {
    return customSelect(
      'SELECT ${todoProjectionSql('todos')} FROM todos '
      'WHERE todos.done_at IS NULL '
      'AND todos.intent = ? '
      'AND NOT EXISTS ('
      '  SELECT 1 FROM todo_tags tt '
      '  JOIN tags tg ON tg.id = tt.tag_id '
      '  WHERE tt.todo_id = todos.id AND tg.type = ?'
      ') '
      'ORDER BY todos.created_at',
      variables: [Variable('next'), Variable('person')],
      readsFrom: {todos, todoTags, tags, actions},
    ).get().then((rows) => rows.map((r) => todos.map(r.data)).toList());
  }

  /// Outcomes whose title contains [query], case-insensitively — the match
  /// behind the n-m clarify surface's unified capture-to-Outcome field.
  ///
  /// Restricted to live Outcomes: trashed ones (`intent = 'trash'`) and
  /// achieved ones (`done_at IS NOT NULL`) are excluded, because merging a
  /// fresh Capture into work the user has discarded or already finished is
  /// never the verdict they meant. Ordered by title so the same query always
  /// offers the same rows in the same order; [limit] keeps the suggestion list
  /// short enough to scan.
  ///
  /// The case is folded the way the app folds it everywhere else, by
  /// [outcomeTitleMatches] — the same rule Daily Planning and Add to Today's
  /// Plan match by, so a title one of them finds is a title this finds.
  /// SQLite folds the case of ASCII letters only, so the candidates are
  /// fetched with [_titleLikePattern] and the match is decided here.
  ///
  /// [excludedIds] are Outcomes the caller will not accept — the ones the
  /// Capture already claims. They are excluded **in the query**, before
  /// [limit] applies: excluding them afterwards would let a handful of
  /// already-claimed rows fill the whole page and hide every eligible match
  /// behind them. [limit] is applied here too, after the candidates are
  /// decided — the pattern also fetches titles that are not matches, and a
  /// cap in the query would spend the page on those.
  Future<List<Todo>> searchOutcomesByTitle(
    String query, {
    int limit = 8,
    Set<String> excludedIds = const {},
  }) {
    final term = query.trim();
    if (term.isEmpty) return Future.value(const []);
    final excluded = excludedIds.toList(growable: false);
    final exclusionClause = excluded.isEmpty
        ? ''
        : 'AND todos.id NOT IN (${List.filled(excluded.length, '?').join(', ')}) ';
    return customSelect(
      'SELECT ${todoProjectionSql('todos')} FROM todos '
      "WHERE todos.title LIKE ? ESCAPE '\\' "
      'AND todos.done_at IS NULL '
      "AND (todos.intent IS NULL OR todos.intent != 'trash') "
      '$exclusionClause'
      'ORDER BY todos.title',
      variables: [
        Variable(_titleLikePattern(term)),
        for (final id in excluded) Variable<String>(id),
      ],
      readsFrom: {todos, actions},
    ).get().then(
          (rows) => rows
              .map((r) => todos.map(r.data))
              .where((t) => outcomeTitleMatches(t.title, term))
              .take(limit)
              .toList(),
        );
  }

  /// The open Outcome whose title is exactly [title] — ignoring case and outer
  /// spaces — or null when there is none.
  ///
  /// The check behind "the user typed a title that names no Outcome": a title
  /// that already belongs to a live Outcome is that Outcome's title, not a new
  /// one's. Case and outer spaces are ignored because they are how the same
  /// title gets typed twice.
  ///
  /// Only live Outcomes count: trashed ones (`intent = 'trash'`) and achieved
  /// ones (`done_at IS NOT NULL`) are not open, so a title the user threw away
  /// or already finished does not stand in the way of a new Outcome.
  ///
  /// The exclusions a caller passes to [searchOutcomesByTitle] do not apply
  /// here: this answers "does this title name an Outcome at all", and an
  /// Outcome the caller will not offer still carries its title.
  ///
  /// The case is folded the way the app folds it everywhere else, so a title
  /// typed in another case is the same title — "Café" and "CAFÉ" are one
  /// title. SQLite folds the case of ASCII letters only, so the candidates
  /// are fetched with a pattern that stands a wildcard in for every
  /// non-ASCII character, and the exact comparison is made here.
  ///
  /// The candidates are fetched with a pattern that is a superset of the
  /// titles that match: the exact comparison below decides which candidate is
  /// the title, so a title the pattern leaves out is a title this lookup
  /// cannot find.
  Future<Todo?> openOutcomeTitled(String title) {
    final term = title.trim();
    if (term.isEmpty) return Future.value(null);
    return customSelect(
      'SELECT ${todoProjectionSql('todos')} FROM todos '
      "WHERE trim(todos.title) LIKE ? ESCAPE '\\' "
      'AND todos.done_at IS NULL '
      "AND (todos.intent IS NULL OR todos.intent != 'trash')",
      variables: [Variable(_titleLikePattern(term))],
      readsFrom: {todos, actions},
    ).get().then((rows) {
      final folded = term.toLowerCase();
      for (final row in rows) {
        final todo = todos.map(row.data);
        if (todo.title.trim().toLowerCase() == folded) return todo;
      }
      return null;
    });
  }

  /// The LIKE pattern that finds the titles [term] can be the same title as.
  ///
  /// Both title lookups fetch their candidates with it: [openOutcomeTitled],
  /// which then asks for the exact title, and [searchOutcomesByTitle], which
  /// then asks for the titles that contain the term.
  ///
  /// SQLite's LIKE folds the case of ASCII letters and matches `%` and `_`
  /// as wildcards, so the pattern keeps the ASCII letters as they are, stands
  /// a wildcard in for every other character — the ones SQLite cannot fold
  /// the case of — and escapes the wildcards the term itself carries.
  ///
  /// Two characters outside ASCII fold onto ASCII letters in Dart: the
  /// dotted capital I (U+0130) and the Kelvin sign (U+212A). SQLite folds
  /// neither, so the letters they fold onto are wildcards as well — a title
  /// that carries one of them is a candidate, and the exact comparison
  /// decides.
  ///
  /// The pattern reaches past both ends of the term (`%` at each end),
  /// because the title it looks for may carry whitespace that SQLite's
  /// `trim()` does not strip: Dart's `trim()` strips every whitespace
  /// character and SQLite's strips spaces only, so a title padded with a tab
  /// or a no-break space is the same title as its bare form. A pattern that
  /// stops at the ends of the term would leave that title out.
  ///
  /// The pattern is a superset of the titles that match: it also finds the
  /// titles whose non-ASCII characters differ from the term's, and the
  /// titles that carry it inside a longer one. The exact comparison is made
  /// by the caller.
  String _titleLikePattern(String term) {
    final pattern = StringBuffer('%');
    for (final rune in term.runes) {
      final character = String.fromCharCode(rune);
      if (character == '%' || character == '_' || character == r'\') {
        pattern
          ..write(r'\')
          ..write(character);
      } else if (rune > 127 ||
          _asciiLettersFoldedFromOutsideAscii.contains(character.toLowerCase())) {
        pattern.write('_');
      } else {
        pattern.write(character);
      }
    }
    pattern.write('%');
    return pattern.toString();
  }

  /// The ASCII letters that a character outside ASCII folds onto in Dart.
  ///
  /// A title that carries the dotted capital I (U+0130) or the Kelvin sign
  /// (U+212A) is the same title as the one typed in plain ASCII — and
  /// SQLite's LIKE would not fold the case of either of them.
  static const Set<String> _asciiLettersFoldedFromOutsideAscii = {'i', 'k'};

  /// One-shot snapshot of tasks needing re-clarification: Stale or Actionless
  /// per spec.
  ///
  /// Stale: an Action was completed after the Outcome was last clarified,
  /// read from the Action rows themselves ([_latestActionTerminationClause],
  /// ADR-0001 story 4). Nothing else makes an Outcome Stale: a day that closed
  /// with the Outcome still on the Plan says nothing about it.
  /// Actionless: no current Action row AND not delegated. Delegated tasks
  /// (carrying any person-typed tag) are excluded from the actionless branch —
  /// their cadence belongs to the weekly Waiting For review, not the daily
  /// re-clarification surface. The Actionless branch is time-boxed: an
  /// Outcome clarified at or after [actionlessReviewCutoff] stays out of it
  /// (one never clarified is always in). The DAO holds no clock, so the caller
  /// derives the cutoff from the planning period (`actionlessReviewCutoffProvider`).
  ///
  /// A delegated Outcome comes back to the daily queue only when its
  /// **Follow-up** is due: the query applies Next's PersonBlocker arm
  /// ([nextPersonArmSql]) with [followUpDay], so a wait whose Follow-up is
  /// still in the future is not re-clarified every day. Without [followUpDay]
  /// the arm still applies, against the local day.
  Future<List<Todo>> getNeedsReview({
    required DateTime actionlessReviewCutoff,
    DateTime? followUpDay,
  }) {
    final day = followUpDay ?? localToday();
    return customSelect(
      'SELECT ${todoProjectionSql('todos')} FROM todos '
      'WHERE $_needsReviewWhere ORDER BY created_at',
      variables: [
        Variable<String>(encodeInstant(actionlessReviewCutoff)!),
        Variable<String>(TimeContext.dateKey(day)),
      ],
      readsFrom: {todos, todoTags, tags, actions},
    ).get().then((rows) => rows.map((r) => todos.map(r.data)).toList());
  }

  /// The subset of [ids] that are Stale by Action termination — the same SQL
  /// as the Stale branch of [getNeedsReview], so the Task Review card's Stale
  /// hint and the queue's membership cannot drift apart.
  Future<Set<String>> getActionTerminationStaleIds(Set<String> ids) async {
    if (ids.isEmpty) return {};
    final placeholders = List.filled(ids.length, '?').join(', ');
    final rows = await customSelect(
      'SELECT todos.id AS id FROM todos '
      'WHERE todos.id IN ($placeholders) '
      'AND $_latestActionTerminationClause IS NOT NULL '
      'AND (last_clarified_at IS NULL '
      '     OR last_clarified_at < $_latestActionTerminationClause)',
      variables: [for (final id in ids) Variable<String>(id)],
      readsFrom: {todos, actions},
    ).get();
    return rows.map((r) => r.read<String>('id')).toSet();
  }

  /// Returns the IDs of person-typed tags assigned to [todoId].
  Future<Set<String>> getPersonTagIdsForTodo(String todoId) async {
    final rows = await customSelect(
      'SELECT tt.tag_id FROM todo_tags tt '
      'JOIN tags tg ON tg.id = tt.tag_id AND tg.type = ? '
      'WHERE tt.todo_id = ?',
      variables: [Variable('person'), Variable(todoId)],
      readsFrom: {todoTags, tags},
    ).get();
    return rows.map((r) => r.read<String>('tag_id')).toSet();
  }

  /// One-shot batched lookup of person tags for every todo in [todoIds].
  /// Returns a map keyed by todo id; todos with no person tag are absent.
  /// Used by the Weekly Review wizard to render delegate names alongside
  /// each waiting-for item without spawning one DAO call per item.
  Future<Map<String, List<Tag>>> getPersonTagsForTodos(
      Set<String> todoIds) async {
    if (todoIds.isEmpty) return const {};
    final placeholders = List.filled(todoIds.length, '?').join(', ');
    final rows = await customSelect(
      'SELECT tt.todo_id, tg.id AS tag_id, tg.name AS tag_name, '
      '       tg.color AS tag_color, tg.type AS tag_type, '
      '       tg.user_id AS tag_user_id '
      'FROM todo_tags tt '
      'JOIN tags tg ON tg.id = tt.tag_id AND tg.type = ? '
      'WHERE tt.todo_id IN ($placeholders) '
      'ORDER BY tg.name',
      variables: [Variable('person'), ...todoIds.map(Variable.new)],
      readsFrom: {todoTags, tags},
    ).get();
    final result = <String, List<Tag>>{};
    for (final row in rows) {
      final tag = Tag(
        id: row.read<String>('tag_id'),
        name: row.read<String>('tag_name'),
        color: row.readNullable<String>('tag_color'),
        type: row.read<String>('tag_type'),
        userId: row.read<String>('tag_user_id'),
      );
      (result[row.read<String>('todo_id')] ??= <Tag>[]).add(tag);
    }
    return result;
  }

  /// Sets the person-typed tag associations for [todoId] to exactly
  /// [targetPersonTagIds]: removes person tags currently assigned but not in
  /// the target set, and adds tags in the target set that are not currently
  /// assigned. Non-person tag associations on the todo are left untouched.
  ///
  /// A Person who was removed comes back when a link to them is *made*: the
  /// user picking them for this Outcome says they are wanted again, the same
  /// as naming them (#1184). A link that was already there and is merely kept
  /// leaves them removed — a wait that came back on its own (a reopened
  /// Outcome, a peer that assigned them offline) is not the user picking them.
  Future<void> setPersonTagsForTodo(
    String todoId,
    Set<String> targetPersonTagIds,
    String userId,
  ) async {
    await attachedDatabase.capturing(() async {
      final allPersonTagIds = await (select(tags)
            ..where((t) => t.type.equals('person')))
          .map((t) => t.id)
          .get();
      final allPersonTagIdSet = allPersonTagIds.toSet();
      if (allPersonTagIdSet.isEmpty) return;

      final currentRows = await (select(todoTags)
            ..where(
              (tt) => tt.todoId.equals(todoId) & tt.tagId.isIn(allPersonTagIds),
            ))
          .get();
      final currentTagIds = currentRows.map((r) => r.tagId).toSet();

      final toRemove = currentTagIds.difference(targetPersonTagIds);
      final toAdd = targetPersonTagIds
          .intersection(allPersonTagIdSet)
          .difference(currentTagIds);

      if (toRemove.isNotEmpty) {
        await (delete(todoTags)
              ..where(
                (tt) => tt.todoId.equals(todoId) & tt.tagId.isIn(toRemove),
              ))
            .go();
        for (final tagId in toRemove) {
          // Unassignment is a tombstone op, never row absence.
          attachedDatabase.opCapture.tombstone(
            collection: todoTagsCollection,
            entityId: todoTagIdFor(todoId, tagId),
          );
        }
      }
      for (final tagId in toAdd) {
        await into(todoTags).insert(
          TodoTagsCompanion(
            id: Value(todoTagIdFor(todoId, tagId)),
            todoId: Value(todoId),
            tagId: Value(tagId),
            userId: Value(userId),
          ),
          mode: InsertMode.insertOrReplace,
        );
        attachedDatabase.opCapture.write(
          collection: todoTagsCollection,
          entityId: todoTagIdFor(todoId, tagId),
          fields: {'todo_id': todoId, 'tag_id': tagId, 'user_id': userId},
        );
        // A link the user just made is a decision that this Person is wanted
        // again: a removed Person comes back with their record, the way
        // naming them does (#1184). Only a new link restores them — a link
        // that was already there and is merely kept leaves them removed.
        await attachedDatabase.tagDao.restoreRemovedPerson(tagId);
      }
    });
  }

  /// [setPersonTagsForTodo] plus a `last_clarified_at` stamp, in one
  /// transaction. Choosing a task's delegates is a single clarifying act, so
  /// the two writes must land together: a stamp that fails after the tag
  /// replacement would leave the new delegate set wearing the old clarified
  /// moment, and the task would sort as if it had never been revisited.
  ///
  /// A write against an Outcome counts only if it landed: the Outcome's
  /// presence is checked inside the transaction, and when it is gone nothing
  /// is written, no op is authored, no watcher is notified, and this returns
  /// `false`.
  Future<bool> setPersonTagsAndStamp(
    String todoId,
    Set<String> targetPersonTagIds,
    String userId, {
    DateTime? now,
  }) async {
    final ts = (now ?? DateTime.now()).toUtc();
    return attachedDatabase.capturing(() async {
      final outcomeRow = await (select(todos)
            ..where((t) => t.id.equals(todoId)))
          .getSingleOrNull();
      if (outcomeRow == null) return false;
      await setPersonTagsForTodo(todoId, targetPersonTagIds, userId);
      // Stamped inline rather than through [stampLastClarifiedAt]: that
      // method notifies view watchers itself, and firing that mid-transaction
      // would have them re-read pre-commit state. Notify once below, after
      // commit.
      await (update(todos)..where((t) => t.id.equals(todoId))).write(
        TodosCompanion(
          lastClarifiedAt: Value(ts),
          updatedAt: Value(ts),
        ),
      );
      _captureTodo(todoId, {
        'last_clarified_at': encodeInstant(ts),
        'updated_at': encodeInstant(ts),
      });
      // Person-tag edits move `todo_tags`, which the Outcome surfaces read
      // alongside `todos` — so both groups are notified.
      attachedDatabase.notifyTodosViewWrite(includeTodoTags: true);
      return true;
    });
  }

  /// Single source of truth for routing-transition writes across inbox-clarify
  /// and re-clarification review.
  ///
  /// Each [RoutingKind] in [to] expresses a desired final state for the row's
  /// intent / done_at columns; the table below is the forward
  /// matrix that [applyRouting] enforces. `last_clarified_at` is stamped on
  /// every call.
  ///
  /// | `to`         | intent  | done_at | current Action           |
  /// |--------------|---------|---------|--------------------------|
  /// | `nextAction` | 'next'  | clear   | set if `actionText`, else set if Actionless and `actionTextIfActionless` |
  /// | `waitingFor` | 'next'  | clear   | same as `nextAction`     |
  /// | `maybe`      | 'maybe' | clear   | leave                    |
  /// | `done`       | leave   | now     | completed                |
  /// | `trash`      | 'trash' | leave   | leave                    |
  ///
  /// Cleanup rule: any non-Done, non-Trash route clears `done_at` if set, so
  /// promoting a previously-completed task back to active state can't leave
  /// a stale `done_at` behind. Done refreshes the timestamp; Trash leaves it
  /// alone so a completion record is preserved through soft-delete.
  ///
  /// Done also terminates the Outcome's current Action as `done` (ADR-0001
  /// story 4) — the same cascade [markDone] runs. Trash deliberately leaves
  /// Action rows alone; they persist exactly as the Outcome row does.
  ///
  /// Person-tag associations are orthogonal to the intent axis:
  /// [applyRouting] only touches them when the caller explicitly passes
  /// [personTagIds] (in which case [userId] is required), so a delegated
  /// task can change intent (`next → someday`, `next → trash`, …) without
  /// silently losing its person-tag attachments. Person tags are managed
  /// out-of-band by [setPersonTagsForTodo] / the PersonTagPicker.
  ///
  /// All writes run inside a single transaction so a failure leaves the row
  /// in its prior state.
  ///
  /// [promotePlannedActionId] folds the Next Action dialog's queue promote into
  /// the same transaction as the route (#788): the planned Action becomes
  /// `current` (via [ActionDao.applyPromotePlannedAction], which refuses to
  /// replace an existing current), or — when [replacingCurrentActionId] names
  /// the current Action the user confirmed replacing — supersedes it first
  /// (which throws if sync changed the current meanwhile). Only valid for
  /// `nextAction`; exclusive with the two action-text parameters. The route
  /// lands only if the chosen Action ends up the Outcome's current one; if the
  /// planned row vanished, nothing is written and this returns `false`.
  ///
  /// [time] puts a time on the Action the route lands on (#1234): a named time
  /// window or a one-time Time context, applied in the same transaction as the
  /// route, so the Outcome is never routed without the time it was deferred
  /// for. It needs an Action to ride on — a non-blank [actionText] or a
  /// [promotePlannedActionId] — and a `nextAction` destination; anything else
  /// throws [ArgumentError].
  ///
  /// [sublist] files the Outcome under a Sublist in the same transaction
  /// as the route (issue #1305): a null [SublistChoice] leaves the Outcome's
  /// membership alone, a [SublistChoice.defaultList] clears the link and
  /// leaves the Outcome in the default Someday/Maybe list, and an id names
  /// the Sublist it waits in. The link is exclusive, so the Sublist the
  /// Outcome held is dropped and tombstoned here too. It is written after
  /// the route lands, so a route that does not land writes no link.
  ///
  /// A Sublist that has gone — deleted on another Device, or folded away by
  /// (name, type) — cannot hold the Outcome: the route falls back to the
  /// default Someday/Maybe list and the stale membership is cleared, so the
  /// Outcome does not stay in the Sublist it was filed under before.
  ///
  /// Returns `true` iff the routing landed. The Outcome's presence is checked
  /// inside that transaction; an absent row (hard-deleted since the caller
  /// looked) writes nothing — no Action, no person tags, no notifies — and
  /// returns `false`.
  ///
  /// A route that cannot write what the user chose is refused instead of
  /// landed: [personTagIds] naming a Person who no longer exists throws
  /// [StalePersonSelectionException], and a [followUp] date with no Action to
  /// carry it throws [FollowUpDateNotApplicableException]. A date that would
  /// replace a named time window [FollowUpChange.replacesTimeWindowIds] does
  /// not mention throws [UnmentionedTimeWindowException]. All of these throw
  /// inside the transaction, so the Outcome is left as it was.
  ///
  /// A route whose Outcome is gone is refused for nothing it carries: there is
  /// no write left to refuse, so it writes nothing and returns `false`.
  ///
  /// [shownFollowUp] binds a [followUp] removal to what the sheet showed: the
  /// Action whose date the row offered, and that date. The sheet reads the
  /// Outcome's current Action when it opens, and a peer can change it before
  /// the route commits; a removal is refused, writing nothing, when another
  /// Action has become current ([StaleFollowUpActionException]) or when that
  /// Action no longer carries the date the row offered
  /// ([StaleFollowUpDateException]). Clearing a date therefore never takes off
  /// a date the user never saw. It is ignored for a date being set.
  ///
  /// [refuseIfDone] suspends the "Cleanup rule" above: a route to `nextAction`,
  /// `waitingFor` or `maybe` on a stored Outcome that is done throws
  /// [OutcomeAlreadyDoneException] and writes nothing. A caller sets it for a
  /// move chosen from a picker that never showed the completion, and leaves it
  /// unset for a Restore.
  Future<bool> applyRouting(
    String todoId, {
    required RoutingKind to,
    String? actionText,
    String? actionTextIfActionless,
    String? promotePlannedActionId,
    String? replacingCurrentActionId,
    String? stopAtLimitActionId,
    ActionTimeDraft? time,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    ShownFollowUp? shownFollowUp,
    SublistChoice? sublist,
    bool reopenActionClosedByDone = false,
    String? userId,
    DateTime? now,
    bool refuseIfDone = false,
  }) async {
    if (reopenActionClosedByDone &&
        to != RoutingKind.nextAction &&
        to != RoutingKind.maybe) {
      throw ArgumentError.value(to, 'to',
          'reopenActionClosedByDone is only valid for nextAction / maybe');
    }
    if (followUp != null && to != RoutingKind.waitingFor) {
      throw ArgumentError.value(
          to, 'to', 'followUp is only valid for waitingFor');
    }
    if (promotePlannedActionId != null) {
      if (to != RoutingKind.nextAction) {
        throw ArgumentError.value(to, 'to',
            'promotePlannedActionId is only valid for nextAction');
      }
      if (actionText != null || actionTextIfActionless != null) {
        throw ArgumentError('promotePlannedActionId is mutually exclusive '
            'with actionText and actionTextIfActionless');
      }
    } else if (replacingCurrentActionId != null) {
      throw ArgumentError(
          'replacingCurrentActionId requires promotePlannedActionId');
    }
    if (stopAtLimitActionId != null) {
      if (replacingCurrentActionId != null) {
        throw ArgumentError('stopAtLimitActionId is mutually exclusive with '
            'replacingCurrentActionId');
      }
      if (to == RoutingKind.trash) {
        throw ArgumentError.value(to, 'to',
            'stopAtLimitActionId is not valid for trash');
      }
    }
    if (actionTextIfActionless != null) {
      if (to != RoutingKind.nextAction && to != RoutingKind.waitingFor) {
        throw ArgumentError.value(to, 'to',
            'actionTextIfActionless is only valid for nextAction / waitingFor');
      }
      if (actionText != null) {
        throw ArgumentError(
            'actionText and actionTextIfActionless are mutually exclusive');
      }
      if (actionTextIfActionless.trim().isEmpty) {
        throw ArgumentError.value(actionTextIfActionless,
            'actionTextIfActionless', 'requires non-blank text');
      }
    }
    if (time != null) {
      if (to != RoutingKind.nextAction) {
        throw ArgumentError.value(to, 'to', 'time is only valid for nextAction');
      }
      // A time rides on an Action, so there has to be one: either a phrase the
      // user typed, or a queued Action to promote. The title-as-action fallback
      // is not one — it is a mirror, not a chosen next move.
      if (promotePlannedActionId == null &&
          (actionText == null || actionText.trim().isEmpty)) {
        throw ArgumentError('time requires a next Action to carry it');
      }
    }
    if (sublist != null && userId == null) {
      // The link is authored like every other tag link, so it needs the user
      // id that authors it.
      throw ArgumentError('a Sublist write needs the user id');
    }
    final ts = (now ?? DateTime.now()).toUtc();
    final effects = _RoutingEffects(
      // Only the Next / Waiting For arms carry a next-action phrase, and only
      // when the caller passes one; those are the arms that write the Action
      // row. An absent [actionText] leaves the Action untouched.
      touchesAction: (to == RoutingKind.nextAction ||
              to == RoutingKind.waitingFor) &&
          actionText != null,
    );
    final landed = await attachedDatabase.capturing(() async {
      // An Outcome that is gone writes nothing and reports false, whatever
      // else the route carried: there is no write left to refuse. So its
      // presence is settled before anything the route carries is judged.
      if (!await _todoRowExists(todoId)) return false;
      // Read inside the route's transaction, so a completion cannot land
      // between this answer and the write.
      if (refuseIfDone &&
          _reopensDoneOutcome(to) &&
          await _isStoredDone(todoId)) {
        throw OutcomeAlreadyDoneException(todoId);
      }
      // A Person picked in a modal may have been sync-deleted since. Routing
      // would then drop the old PersonBlockers and add none, so refuse the
      // route before any write.
      await _refuseStalePersonSelection(to, personTagIds);
      final landed = await _routeWithinTransaction(
        todoId,
        to: to,
        ts: ts,
        effects: effects,
        actionText: actionText,
        actionTextIfActionless: actionTextIfActionless,
        promotePlannedActionId: promotePlannedActionId,
        replacingCurrentActionId: replacingCurrentActionId,
        stopAtLimitActionId: stopAtLimitActionId,
        time: time,
        personTagIds: personTagIds,
        followUp: followUp,
        shownFollowUp: shownFollowUp,
        reopenActionClosedByDone: reopenActionClosedByDone,
        userId: userId,
      );
      if (!landed) return false;
      // The Sublist rides on the route's own transaction, so the Outcome is
      // never routed without the Sublist it was filed under. The default
      // list is a choice like any other: picking it drops the Sublist link
      // the Outcome held. An absent choice leaves the membership alone, so
      // an Outcome returns to the Sublist it was in.
      if (sublist != null) {
        // A Sublist that has gone cannot hold the Outcome: the route falls
        // back to the default list and the stale membership is cleared, so
        // the Outcome lands in the default Someday/Maybe list rather than
        // staying in the Sublist it was filed under before.
        final chosen = sublist.sublistTagId;
        final live = await attachedDatabase.tagDao.isLiveSublistTag(chosen);
        await attachedDatabase.tagDao.setSublistOfOutcome(
          todoId,
          userId!,
          live ? chosen : null,
        );
      }
      return true;
    });
    if (!landed) return false;
    _notifyRoutingLanded(effects, personTagsTouched: personTagIds != null);
    return true;
  }

  /// Routes every Outcome in [outcomeIds] to [to] in ONE transaction (bulk
  /// status change from a list's multi-select).
  ///
  /// Each Outcome goes through the same body as [applyRouting] — so the same
  /// matrix, the same `last_clarified_at` stamp and the same Done cascade — and
  /// an id with no `todos` row is skipped inside the transaction, writing
  /// nothing (#444). Any throw rolls the whole batch back and authors no ops.
  /// View notifications fire once, after the commit; looping the public
  /// [applyRouting] instead would notify before the batch commits.
  ///
  /// [sublist] files every routed Outcome under the chosen Sublist, in the
  /// same transaction and with [applyRouting]'s rules: a Sublist that has gone
  /// lands them in the default list, and an absent choice leaves each
  /// membership alone. A choice needs [userId].
  ///
  /// Returns the ids the routing landed on.
  ///
  /// A bulk move never reopens a done Outcome, because no list that allows
  /// selection shows one: for `nextAction`, `waitingFor` and `maybe`, an
  /// Outcome that is done in storage was completed unseen and is skipped.
  ///
  /// [followUp] puts a date to come back on the current Action of every
  /// Outcome that lands, minting the Action from the title when there is
  /// none — the same fallback the routing bar gets. Like [applyRouting], it
  /// is only valid with [RoutingKind.waitingFor].
  ///
  /// A removal needs [shownFollowUps], what [followUpsShownFor] returned when
  /// the sheet opened; without it the call throws [ArgumentError]. Each shown
  /// date is checked as [applyRouting] checks one. An Outcome shown with no
  /// date (or with no entry) is routed without touching its Action, and throws
  /// [StaleFollowUpDateException] if it carries a date by now. A removal
  /// therefore never takes off a date the sheet did not read.
  ///
  /// Like [applyRouting], a route that cannot write what the user chose is
  /// refused rather than landed: [personTagIds] naming a Person who no longer
  /// exists throws [StalePersonSelectionException], and a [followUp] date with
  /// no Action to carry it throws [FollowUpDateNotApplicableException], and one
  /// that would replace a time window the user was not told about throws
  /// [UnmentionedTimeWindowException]. Any of these throws rolls the whole batch
  /// back, so nothing is written.
  ///
  /// A batch whose Outcomes are all gone is refused for nothing it carries:
  /// there is no route left to refuse, so it writes nothing and returns the
  /// empty set.
  Future<Set<String>> applyRoutingToOutcomes(
    Set<String> outcomeIds, {
    required RoutingKind to,
    Set<String>? personTagIds,
    SublistChoice? sublist,
    FollowUpChange? followUp,
    Map<String, ShownFollowUp?>? shownFollowUps,
    String? userId,
    DateTime? now,
  }) async {
    if (sublist != null && userId == null) {
      throw ArgumentError('a Sublist write needs the user id');
    }
    if (followUp != null && to != RoutingKind.waitingFor) {
      throw ArgumentError.value(
          to, 'to', 'followUp is only valid for waitingFor');
    }
    final removesFollowUp = followUp != null && followUp.isRemoval;
    if (removesFollowUp && shownFollowUps == null) {
      throw ArgumentError.notNull('shownFollowUps');
    }
    if (outcomeIds.isEmpty) return <String>{};
    final ts = (now ?? DateTime.now()).toUtc();
    final effects = _RoutingEffects();
    final landedIds = <String>{};
    await attachedDatabase.capturing(() async {
      // A batch whose Outcomes are all gone writes nothing and lands on
      // nothing, whatever it carries — there is no route left to refuse. A
      // batch with an Outcome still to route is refused as a whole below.
      if (!await _anyTodoRowExists(outcomeIds)) return;
      // A Person picked in a modal may have been sync-deleted since. Routing
      // would then drop the old PersonBlockers and add none, so refuse the
      // whole batch before any write.
      await _refuseStalePersonSelection(to, personTagIds);
      for (final id in outcomeIds) {
        if (_reopensDoneOutcome(to) && await _isStoredDone(id)) continue;
        var change = followUp;
        ShownFollowUp? shown;
        if (removesFollowUp) {
          shown = shownFollowUps![id];
          if (shown == null) {
            // A deleted Outcome is skipped before its date is looked at: its
            // Action rows may remain.
            if (!await _todoRowExists(id)) continue;
            await _refuseUnshownFollowUpDate(id);
            change = null;
          }
        }
        final landed = await _routeWithinTransaction(
          id,
          to: to,
          ts: ts,
          effects: effects,
          personTagIds: personTagIds,
          followUp: change,
          shownFollowUp: shown,
          userId: userId,
        );
        if (landed) landedIds.add(id);
      }
      if (sublist != null) {
        final chosen = sublist.sublistTagId;
        final live = await attachedDatabase.tagDao.isLiveSublistTag(chosen);
        for (final id in landedIds) {
          await attachedDatabase.tagDao.setSublistOfOutcome(
            id,
            userId!,
            live ? chosen : null,
          );
        }
      }
    });
    if (landedIds.isEmpty) return landedIds;
    _notifyRoutingLanded(effects, personTagsTouched: personTagIds != null);
    return landedIds;
  }

  /// Refuses a Waiting For route whose [personTagIds] names a Person who no
  /// longer exists. Must run inside the route's `capturing` scope, before any
  /// write, and only for a route that still has an Outcome to land on.
  ///
  /// A Person picked in a modal may have been sync-deleted since. Routing
  /// would then drop the old PersonBlockers and add none, so the Outcome would
  /// land without the Person the user chose — on Next rather than Waiting For.
  /// The throw rolls the whole write back and leaves the Outcome as it was.
  Future<void> _refuseStalePersonSelection(
    RoutingKind to,
    Set<String>? personTagIds,
  ) async {
    if (to != RoutingKind.waitingFor ||
        personTagIds == null ||
        personTagIds.isEmpty) {
      return;
    }
    final present = await (select(tags)
          ..where((t) => t.type.equals('person') & t.id.isIn(personTagIds)))
        .map((t) => t.id)
        .get();
    if (present.toSet().length != personTagIds.length) {
      throw const StalePersonSelectionException();
    }
  }

  /// Whether a route to [to] clears the completion of a done Outcome.
  static bool _reopensDoneOutcome(RoutingKind to) =>
      to == RoutingKind.nextAction ||
      to == RoutingKind.waitingFor ||
      to == RoutingKind.maybe;

  /// Whether the Outcome is done in local storage.
  Future<bool> _isStoredDone(String todoId) async =>
      await (select(todos)..where((t) => t.id.equals(todoId)))
          .map((t) => t.doneAt)
          .getSingleOrNull() !=
      null;

  /// Refuses a batch removal for an Outcome the sheet showed no date for, when
  /// its current Action carries one by now. Must run inside the route's
  /// `capturing` scope.
  Future<void> _refuseUnshownFollowUpDate(String outcomeId) async {
    final current =
        await attachedDatabase.actionDao.getCurrentAction(outcomeId);
    if (current == null) return;
    if (TimeContext.tryParse(current.timeContext)?.fromDate == null) return;
    throw StaleFollowUpDateException(outcomeId, current.id, null);
  }

  /// The transaction body of [applyRouting], shared with
  /// [applyRoutingToOutcomes]. Must run inside a `capturing` scope. Returns
  /// `false` having written nothing when the Outcome is absent.
  Future<bool> _routeWithinTransaction(
    String todoId, {
    required RoutingKind to,
    required DateTime ts,
    required _RoutingEffects effects,
    String? actionText,
    String? actionTextIfActionless,
    String? promotePlannedActionId,
    String? replacingCurrentActionId,
    String? stopAtLimitActionId,
    ActionTimeDraft? time,
    Set<String>? personTagIds,
    FollowUpChange? followUp,
    ShownFollowUp? shownFollowUp,
    bool reopenActionClosedByDone = false,
    String? userId,
  }) async {
    final tsIso = ts.toIso8601String();
    if (!await _todoRowExists(todoId)) return false;
    if (followUp != null && followUp.isRemoval && shownFollowUp != null) {
      // The sheet showed this Action's date. When another Action has become
      // current since — a peer's write, a promote, a supersede — the removal
      // would take the date off a row the user never saw, and when the date on
      // this Action has moved on, it would take off a newer date the user
      // never saw either. Both are refused here, before anything is written.
      // A date being set is not bound this way: it lands on whatever Action is
      // current, which is what the user asked for.
      final current =
          await attachedDatabase.actionDao.getCurrentAction(todoId);
      if (current == null || current.id != shownFollowUp.actionId) {
        throw StaleFollowUpActionException(todoId, shownFollowUp.actionId);
      }
      final carried = TimeContext.tryParse(current.timeContext)?.fromDate;
      if (carried == null ||
          TimeContext.dateKey(carried) !=
              TimeContext.dateKey(shownFollowUp.date)) {
        throw StaleFollowUpDateException(
            todoId, shownFollowUp.actionId, shownFollowUp.date);
      }
    }
    if (promotePlannedActionId != null && stopAtLimitActionId != null) {
      // The promote must be viable before anything is written. With a stop at
      // the limit in front of it, "the route did not land" has to mean
      // "nothing was written": the Action stays current, so the user can try
      // again (issue #49). Read inside this transaction, so the answer and the
      // write that follows it are one decision.
      final promotable = await attachedDatabase.actionDao
          .isPromotablePlannedAction(promotePlannedActionId);
      if (!promotable) return false;
    }
    if (stopAtLimitActionId != null) {
      // The Action is closed at its limit *before* the verdict's own writes, so
      // every verdict below sees an Actionless Outcome — exactly as the Done
      // sheet's verdicts do after `completeCurrentAction`. One transaction:
      // a verdict that fails to land leaves the Action current, so the user
      // can try again (issue #49).
      final effect = await attachedDatabase.actionDao
          .applyStopCurrentActionAtLimit(
        todoId,
        expectedActionId: stopAtLimitActionId,
        ts: ts,
      );
      effects.stoppedAtLimit = effects.stoppedAtLimit || effect.changed;
      effects.logChanged = effects.logChanged || effect.logChanged;
    }
    if (promotePlannedActionId != null) {
      // The queue promote shares this transaction, so a failed route write
      // rolls the promote (and any supersede) back (#788). Runs before the
      // routing UPDATE; its own guards throw on a stale confirm.
      final actionDao = attachedDatabase.actionDao;
      final effect = replacingCurrentActionId == null
          ? await actionDao.applyPromotePlannedAction(promotePlannedActionId,
              ts: ts)
          : await actionDao.applySupersedeAndPromote(promotePlannedActionId,
              expectedCurrentActionId: replacingCurrentActionId, ts: ts);
      // Land only once the chosen Action is this Outcome's current one.
      final current = await actionDao.getCurrentAction(todoId);
      if (current?.id != promotePlannedActionId) {
        // `false` must mean nothing was written.
        if (effect.changed) {
          throw StateError('applyRouting: promoted Action '
              '$promotePlannedActionId does not belong to Outcome $todoId');
        }
        return false;
      }
      effects.promotedPlannedAction =
          effects.promotedPlannedAction || effect.changed;
      effects.logChanged = effects.logChanged || effect.logChanged;
    }
    // A move must not undo a completion this device has not received yet. The
    // wire is per field and last-write-wins on the HLC, so asserting `done_at:
    // null` for an Outcome that is not done would let a later move here erase
    // a completion another Device authored while this one was offline. Only a
    // route that really reopens a done Outcome says so on the wire; every
    // other move says nothing about `done_at`. Read inside this transaction,
    // so the answer and the write that follows it are one decision.
    final storedDoneAt =
        await (select(todos)..where((t) => t.id.equals(todoId)))
            .map((t) => t.doneAt)
            .getSingleOrNull();
    final reopensDoneOutcome = storedDoneAt != null;
    final captured = switch (to) {
      RoutingKind.nextAction || RoutingKind.waitingFor => <String, Object?>{
            'intent': 'next',
            if (reopensDoneOutcome) 'done_at': null,
          'last_clarified_at': encodeInstant(ts),
          'updated_at': encodeInstant(ts),
        },
      RoutingKind.maybe => <String, Object?>{
            'intent': 'maybe',
            if (reopensDoneOutcome) 'done_at': null,
          'last_clarified_at': encodeInstant(ts),
          'updated_at': encodeInstant(ts),
        },
      RoutingKind.done => <String, Object?>{
            'done_at': tsIso,
          'last_clarified_at': encodeInstant(ts),
          'updated_at': encodeInstant(ts),
        },
      RoutingKind.trash => <String, Object?>{
            'intent': 'trash',
          'last_clarified_at': encodeInstant(ts),
          'updated_at': encodeInstant(ts),
        },
    };
    final companion = switch (to) {
      RoutingKind.nextAction || RoutingKind.waitingFor => TodosCompanion(
          intent: const Value('next'),
          doneAt: const Value(null),
          lastClarifiedAt: Value(ts),
          updatedAt: Value(ts),
        ),
      RoutingKind.maybe => TodosCompanion(
          intent: const Value('maybe'),
          doneAt: const Value(null),
          lastClarifiedAt: Value(ts),
          updatedAt: Value(ts),
        ),
      RoutingKind.done => TodosCompanion(
          doneAt: Value(tsIso),
          lastClarifiedAt: Value(ts),
          updatedAt: Value(ts),
        ),
      RoutingKind.trash => TodosCompanion(
          intent: const Value('trash'),
          lastClarifiedAt: Value(ts),
          updatedAt: Value(ts),
        ),
    };
    await (update(todos)..where((t) => t.id.equals(todoId))).write(companion);
    _captureTodo(todoId, captured);

    if (reopenActionClosedByDone && storedDoneAt != null) {
      final reopened = await attachedDatabase.actionDao
          .applyReopenActionClosedByDone(todoId,
              outcomeDoneAt: DateTime.parse(storedDoneAt), ts: ts);
      effects.actionReopened = effects.actionReopened || reopened;
    }

    if (effects.touchesAction && actionText != null) {
      final normalised = _normaliseText(actionText);
      if (normalised == null) {
        // Blank supersedes the current Action, closing its open log (#476).
        final effect = await attachedDatabase.actionDao
            .applySupersedeCurrentAction(todoId, ts: ts);
        effects.logChanged = effects.logChanged || effect.logChanged;
      } else {
        await attachedDatabase.actionDao
            .applySetCurrentAction(todoId, normalised, ts: ts);
      }
    }

    if (actionTextIfActionless != null) {
      // Guarded fallback (the title-as-action mirror): in this same
      // transaction, so a failed Action write rolls the route back (#709).
      // An existing `current` Action — deliberate or just synced — wins.
      final current =
          await attachedDatabase.actionDao.getCurrentAction(todoId);
      if (current == null) {
        await attachedDatabase.actionDao.applySetCurrentAction(
            todoId, actionTextIfActionless.trim(),
            ts: ts);
        effects.wroteFallbackAction = true;
      }
    }

    if (followUp != null) {
      await _applyFollowUp(todoId, followUp, ts: ts, effects: effects);
    }

    if (time != null) {
      // Last, so the time lands on the Action the route actually installed:
      // the promote, the typed phrase and the fallback all run above.
      await _applyActionTime(todoId, time, ts: ts, effects: effects);
    }

    if (to == RoutingKind.done) {
      // Achieving the Outcome closes the current Action (ADR-0001 story 4) —
      // the same cascade markDone runs, sharing one apply-variant.
      final effect = await attachedDatabase.actionDao
          .applyCompleteCurrentAction(todoId, ts: ts);
      effects.actionTerminated = effects.actionTerminated || effect.changed;
      effects.logChanged = effects.logChanged || effect.logChanged;
    }

    if (personTagIds != null) {
      if (userId == null) {
        throw ArgumentError(
          'userId is required when personTagIds is provided',
        );
      }
      await setPersonTagsForTodo(todoId, personTagIds, userId);
    }
    return true;
  }

  /// Writes the follow-up date onto the current Action's TimeContext, inside
  /// the routing transaction.
  ///
  /// Setting a date on an Actionless Outcome first mints the current Action
  /// from the Outcome's title (the Waiting For title-as-action fallback), since
  /// the date needs an Action to live on. Only `from` is replaced; a weekly
  /// window already on the Action is kept. Removing the date clears the value
  /// when nothing else is left, and never mints an Action.
  ///
  /// A date with no Action to carry it — an Actionless Outcome whose title is
  /// blank, so there is nothing to mint from — throws
  /// [FollowUpDateNotApplicableException], rolling the whole route back rather
  /// than landing a route that dropped the date the user chose. Removing a
  /// date on an Actionless Outcome stays a no-op: there is no date to remove.
  ///
  /// An Action has at most one time, so a date replaces the named time window
  /// it carries. That is refused with [UnmentionedTimeWindowException] unless
  /// [FollowUpChange.replacesTimeWindowIds] names that window for [todoId].
  /// Removing a date never drops a window.
  Future<void> _applyFollowUp(
    String todoId,
    FollowUpChange followUp, {
    required DateTime ts,
    required _RoutingEffects effects,
  }) async {
    final actionDao = attachedDatabase.actionDao;
    var current = await actionDao.getCurrentAction(todoId);
    if (current == null) {
      if (followUp.isRemoval) return;
      final title = await (select(todos)..where((t) => t.id.equals(todoId)))
          .map((t) => t.title)
          .getSingleOrNull();
      final text = title == null ? null : _normaliseText(title);
      if (text == null) {
        throw FollowUpDateNotApplicableException(todoId);
      }
      await actionDao.applySetCurrentAction(todoId, text, ts: ts);
      effects.wroteFallbackAction = true;
      current = await actionDao.getCurrentAction(todoId);
      if (current == null) {
        throw FollowUpDateNotApplicableException(todoId);
      }
    }
    final window =
        (await actionDao.currentTimeWindowsOf({todoId}))[todoId];
    if (!followUp.isRemoval &&
        window != null &&
        followUp.replacesTimeWindowIds[todoId] != window.id) {
      throw UnmentionedTimeWindowException(todoId);
    }
    final existing = TimeContext.tryParse(current.timeContext);
    final TimeContext? next;
    if (followUp.isRemoval && window != null) {
      // The window governs, and writing any TimeContext would clear it.
      next = null;
    } else if (followUp.isRemoval) {
      next = TimeContext.create(
        days: existing?.days,
        startMinute: existing?.startMinute,
        endMinute: existing?.endMinute,
      );
    } else {
      next = TimeContext.create(
        fromDate: followUp.date,
        days: existing?.days,
        startMinute: existing?.startMinute,
        endMinute: existing?.endMinute,
      );
    }
    if (await actionDao.applySetTimeContext(current.id, next, ts: ts)) {
      effects.timeContextChanged = true;
    }
  }

  /// Puts the chosen [time] on the Outcome's current Action, inside the
  /// routing transaction (#1234).
  ///
  /// A named window that no longer exists is refused rather than stored as a
  /// reference to nothing. The window row itself is what is checked: an Action
  /// can already point at a window that a peer has since deleted, and then the
  /// ids on the Action still match while the window is gone. The throw rolls
  /// the whole write back, so the Outcome is never routed to a time it does not
  /// have.
  Future<void> _applyActionTime(
    String todoId,
    ActionTimeDraft time, {
    required DateTime ts,
    required _RoutingEffects effects,
  }) async {
    final actionDao = attachedDatabase.actionDao;
    final current = await actionDao.getCurrentAction(todoId);
    if (current == null) {
      throw StateError(
          'applyRouting: no current Action to carry the time on Outcome $todoId');
    }
    switch (time) {
      case OneTimeDraft(:final value):
        // A one-time Time context and a named window are exclusive, so
        // setting one clears the other in the same write.
        if (await actionDao.applySetTimeContext(current.id, value, ts: ts)) {
          effects.timeContextChanged = true;
        }
      case TimeWindowDraft(:final windowId):
        if (!await attachedDatabase.timeWindowDao.timeWindowExists(windowId)) {
          throw StateError(
              'applyRouting: time window $windowId does not exist');
        }
        final wrote =
            await actionDao.applySetTimeWindow(current.id, windowId, ts: ts);
        final after = await actionDao.getCurrentAction(todoId);
        if (after?.timeWindowId != windowId) {
          throw StateError(
              'applyRouting: time window $windowId did not land on the Action');
        }
        if (wrote) effects.timeContextChanged = true;
    }
  }

  /// Fires the view notifications a landed routing owes, once per commit.
  void _notifyRoutingLanded(_RoutingEffects effects,
      {required bool personTagsTouched}) {
    // Notify explicitly so the Inbox / Next lists refresh even when the
    // write touched a table they do not name — and so they do not depend solely
    // on the async update bridge, which was observed silent on the first cold
    // start of a new planning day (#342). Person-tag edits also touch
    // `todo_tags`, so refresh those watchers too.
    attachedDatabase.notifyTodosViewWrite(includeTodoTags: personTagsTouched);
    if (effects.touchesAction ||
        effects.actionTerminated ||
        effects.wroteFallbackAction ||
        effects.timeContextChanged ||
        effects.promotedPlannedAction ||
        effects.stoppedAtLimit ||
        effects.actionReopened) {
      attachedDatabase.notifyActionsViewWrite();
    }
    // A supersede or completion in the cascade closes the current Action's open
    // TimeLog (#476); `time_logs` is a view too, so notify its watchers.
    if (effects.logChanged) attachedDatabase.notifyTimeLogsViewWrite();
  }

  static String? _normaliseText(String text) {
    final trimmed = text.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Update mutable todo fields (title, notes, energy level, time estimate, due date).
  ///
  /// Every field this method can change is a clarifying micro-act per
  /// CONTEXT.md (title / notes / due-date edits, and Action metadata energy /
  /// time-estimate — Actions are first-class per ADR-0001 and their mutations
  /// stamp). Any non-no-op call therefore stamps [lastClarifiedAt].
  ///
  /// **Energy / time-estimate are Action-grain metadata (ADR-0001 story 7).**
  /// This is the only live writer of them on an existing Outcome, so it writes
  /// both grains: the `todos.energy_level` / `time_estimate` columns stay
  /// mirrored (D1, and the draft store while the Outcome is Actionless per
  /// D3), and when a `current` Action exists the same values are written onto
  /// it through [ActionDao.applyEditAction] **in one transaction** with the
  /// same timestamp. The mirror is what keeps the per-field D2 COALESCE
  /// fallback ([effectiveEnergyLevelSql]) from resurfacing a retired Action's
  /// estimate, so both sides always reflect the edit.
  ///
  /// This metadata mirror is unrelated to the dropped `next_action_text`
  /// cursor and deliberately outlives it.
  ///
  /// To clear a nullable column, pass the matching `clear*` flag (e.g.
  /// `clearTimeEstimate: true`). Passing `null` for the typed parameter is
  /// "no change" so callers don't accidentally null-out fields they're not
  /// editing.
  ///
  /// [now] is the instant the edit is stamped with; it defaults to the wall
  /// clock and exists so a test can write a deterministic one.
  Future<void> updateFields(
    String todoId, {
    String? title,
    String? notes,
    String? energyLevel,
    int? timeEstimate,
    bool? timeboxed,
    DateTime? dueDate,
    OutcomePriority? priority,
    bool clearNotes = false,
    bool clearEnergyLevel = false,
    bool clearTimeEstimate = false,
    bool clearDueDate = false,
    bool clearPriority = false,
    DateTime? now,
  }) async {
    final ts = (now ?? DateTime.now()).toUtc();
    // A no-op call (no field provided, no clear flag set) must not stamp —
    // stamping requires an actual mutation. Any provided field or clear flag
    // means the user is actively editing the Outcome and the stamp is owed.
    final hasMutation = title != null ||
        notes != null ||
        energyLevel != null ||
        timeEstimate != null ||
        timeboxed != null ||
        dueDate != null ||
        priority != null ||
        clearNotes ||
        clearEnergyLevel ||
        clearTimeEstimate ||
        clearDueDate ||
        clearPriority;
    // Whether this call touches Action-grain metadata at all — the arm that
    // must be mirrored to the current Action. The Timeboxed switch (issue
    // #923) is Action-grain too: it has no Outcome column, but it belongs to
    // the same current Action the estimate is mirrored onto.
    final touchesMetadata = energyLevel != null ||
        timeEstimate != null ||
        timeboxed != null ||
        clearEnergyLevel ||
        clearTimeEstimate;
    final companion = TodosCompanion(
      updatedAt: Value(ts),
      lastClarifiedAt: hasMutation ? Value(ts) : const Value.absent(),
      title: title != null ? Value(title) : const Value.absent(),
      notes: clearNotes
          ? const Value(null)
          : notes != null
              ? Value(notes)
              : const Value.absent(),
      energyLevel: clearEnergyLevel
          ? const Value(null)
          : energyLevel != null
              ? Value(energyLevel)
              : const Value.absent(),
      timeEstimate: clearTimeEstimate
          ? const Value(null)
          : timeEstimate != null
              ? Value(timeEstimate)
              : const Value.absent(),
      // Normalise to UTC; see rescheduleTask for rationale.
      dueDate: clearDueDate
          ? const Value(null)
          : dueDate != null
              ? Value(dueDate.toUtc())
              : const Value.absent(),
      // Priority is Outcome-grain: it says how much the Outcome matters, not
      // how much effort the next step takes, so it is never mirrored onto an
      // Action. Clearing writes an explicit null so the other Device learns
      // about it; omitting the field leaves the stored level alone.
      priority: clearPriority
          ? const Value(null)
          : priority != null
              ? Value(priority.storedRank)
              : const Value.absent(),
    );
    final captured = <String, Object?>{
      'updated_at': encodeInstant(ts),
      if (hasMutation) 'last_clarified_at': encodeInstant(ts),
      'title': ?title,
      if (clearNotes) 'notes': null else 'notes': ?notes,
      if (clearEnergyLevel) 'energy_level': null else 'energy_level': ?energyLevel,
      if (clearTimeEstimate)
        'time_estimate': null
      else
        'time_estimate': ?timeEstimate,
      if (clearDueDate) 'due_date': null else 'due_date': ?encodeInstant(dueDate),
      if (clearPriority)
        'priority': null
      else
        'priority': ?priority?.storedRank,
    };
    var actionTouched = false;
    await attachedDatabase.capturing(() async {
      if (dueDate != null) {
        await _recordRescheduleIfMovedLater(todoId, dueDate, ts);
      }
      await (update(todos)..where((t) => t.id.equals(todoId))).write(companion);
      _captureTodo(todoId, captured);
      if (touchesMetadata) {
        // Mirror onto the current Action, if one exists. Actionless
        // Outcomes keep the values as draft on the columns above (D3); the
        // draft seeds the birth Action when the next `current` Action is
        // created (ActionDao.applySetCurrentAction). Reading the current Action
        // on the transaction executor cannot race a synced write in mid-edit.
        final current =
            await attachedDatabase.actionDao.getCurrentAction(todoId);
        if (current != null) {
          final effect = await attachedDatabase.actionDao.applyEditAction(
            current.id,
            energyLevel: energyLevel,
            timeEstimate: timeEstimate,
            timeboxed: timeboxed,
            clearEnergyLevel: clearEnergyLevel,
            clearTimeEstimate: clearTimeEstimate,
            ts: ts,
          );
          actionTouched = effect.changed;
        }
      }
    });
    attachedDatabase.notifyTodosViewWrite();
    if (actionTouched) attachedDatabase.notifyActionsViewWrite();
  }

  // ---------------------------------------------------------------------------
  // Outcome creation / deletion (Capture clarify — issue #184 Phase 2)
  // ---------------------------------------------------------------------------

  /// Inserts a new **clarified Outcome** row from a clarify-card draft.
  ///
  /// This is the create half of clarifying a Capture (ADR-0006): promoting a
  /// Capture produces a *new* Outcome rather than flipping the raw fragment in
  /// place. The row lands clarified with `last_clarified_at`
  /// stamped — Outcome creation is a clarifying micro-act per CONTEXT.md — and a
  /// default `intent = 'next'`; the caller then refines intent / Completion via
  /// [applyRouting]. Person and non-person tag associations are attached
  /// out-of-band by the caller (the clarify service).
  ///
  /// [now] is injectable for deterministic testing.
  Future<void> insertOutcome({
    required String id,
    required String title,
    required String userId,
    String? notes,
    String? energyLevel,
    int? timeEstimate,
    DateTime? dueDate,
    String? captureSource,
    OutcomePriority? priority,
    DateTime? now,
  }) async {
    // Normalise to UTC once and reuse for every timestamp column: a non-UTC
    // injected [now] must not land createdAt/updatedAt in local time while
    // lastClarifiedAt is UTC. UTC also keeps Drift's storeDateTimeAsText path
    // emitting the standard ISO-8601 spelling the op log's instant encoding
    // accepts (see rescheduleTask for the offset-string rationale).
    final ts = (now ?? DateTime.now()).toUtc();
    await attachedDatabase.capturing(() async {
      await into(todos).insert(TodosCompanion(
        id: Value(id),
        title: Value(title),
        notes: Value(notes),
        energyLevel: Value(energyLevel),
        timeEstimate: Value(timeEstimate),
        dueDate: dueDate != null ? Value(dueDate.toUtc()) : const Value.absent(),
        captureSource: Value(captureSource),
        priority: Value(priority?.storedRank),
        userId: Value(userId),
        createdAt: Value(ts),
        updatedAt: Value(ts),
        lastClarifiedAt: Value(ts),
      ));
      // Creation asserts the whole row so a peer that has never seen this
      // Outcome can build it. Read the row back rather than re-deriving the
      // assertion from the arguments: `intent` is a client default this
      // companion never carries, and re-listing the columns here would be a
      // second place every new synced column has to be added — one that could
      // drift from what the row actually holds.
      final created =
          await (select(todos)..where((t) => t.id.equals(id))).getSingle();
      _captureTodo(id, _wholeTodoRowFields(created));
      attachedDatabase.notifyTodosViewWrite();
    });
  }

  /// Hard-deletes an Outcome by [id]. Used by the Capture clarify flow to
  /// overwrite a session-created Outcome when the user re-routes a Capture
  /// (Ceremony Back → re-tap) or discards it — the Capture itself persists as
  /// provenance, only the just-carved Outcome is removed. Returns 1 if a row
  /// existed and was deleted, 0 if [id] was already gone.
  ///
  /// The affected-row count is derived from a pre-delete existence check rather
  /// than the delete's return value. Over the Drift-owned store `changes()`
  /// would in fact answer, but the check is also what tells the cascade what to
  /// enumerate on the op log, so deriving the count from it keeps one read
  /// instead of two answers that could disagree. Both run in one transaction so
  /// the count can't race the delete.
  ///
  /// **The check gates the cascade, not just the count** (issue #600). An
  /// absent Outcome makes this a no-op on the log too: a tombstone this store
  /// authored for a `todos` row it never held is a delete a peer that *does*
  /// hold the Outcome would faithfully apply. Both callers can reach it — a
  /// snapshot surface holding an id a pull has since removed, and
  /// `ClarificationService`'s orphan retraction, since the projector never
  /// enforces referential existence and so leaves junction rows pointing at a
  /// deleted Outcome. The cascade enumerates by `todo_id`, so it would tombstone
  /// exactly those survivors — junctions and `capture_outcomes` links this
  /// delete never established.
  /// The cascade set this delete enumerates on the op log, which is **wider
  /// than the local delete above**. The shipped path removes only the `actions`
  /// rows and the todo, leaving `todo_tags`, `capture_outcomes` and
  /// `time_logs.action_id` to the *server's* `ON DELETE CASCADE` / `SET NULL`
  /// on replication. The op log has no server cascade, so capture enumerates at
  /// authoring time exactly what the server used to do — and the projector then
  /// applies that widened set to the authoring device's own rows.
  ///
  /// TimeLogs are never destroyed: their `action_id` is nulled (SET NULL), and
  /// they keep Outcome-grain `task_id` attribution, rendering as *elsewhere*
  /// once the Outcome is gone.
  Future<void> _captureDeleteOutcomeCascade(String id) async {
    final capture = attachedDatabase.opCapture;
    final actionRows =
        await (select(actions)..where((a) => a.outcomeId.equals(id))).get();
    for (final row in actionRows) {
      capture.tombstone(collection: actionsCollection, entityId: row.id);
    }
    final junctionRows =
        await (select(todoTags)..where((tt) => tt.todoId.equals(id))).get();
    for (final row in junctionRows) {
      capture.tombstone(
        collection: todoTagsCollection,
        entityId: todoTagIdFor(row.todoId, row.tagId),
      );
    }
    final linkRows = await attachedDatabase.captureDao.captureIdsForOutcome(id);
    for (final captureId in linkRows) {
      capture.tombstone(
        collection: captureOutcomesCollection,
        entityId: captureOutcomeIdFor(captureId, id),
      );
    }
    // A Starts after link goes with either of its ends (issue #1334): a link
    // names two Outcomes, and one of them being deleted leaves a link nothing
    // can read. A link between two surviving Outcomes is left alone — this
    // delete did not establish it.
    final startsAfterRows =
        await (select(attachedDatabase.outcomeStartsAfter)..where(
              (l) => l.outcomeId.equals(id) | l.startsAfterOutcomeId.equals(id),
            ))
            .get();
    for (final row in startsAfterRows) {
      capture.tombstone(
        collection: outcomeStartsAfterCollection,
        entityId: startsAfterIdFor(row.outcomeId, row.startsAfterOutcomeId),
      );
    }
    final logRows = await (select(attachedDatabase.timeLogs)
          ..where((t) => t.taskId.equals(id) & t.actionId.isNotNull()))
        .get();
    for (final row in logRows) {
      capture.write(
        collection: timeLogsCollection,
        entityId: row.id,
        fields: {'action_id': null},
      );
    }
    // Sprints are never destroyed either: those recorded on the Outcome's
    // Actions detach (`action_id` nulled), as the TimeLogs above do.
    final actionIds = {for (final row in actionRows) row.id};
    if (actionIds.isNotEmpty) {
      final sprintRows = await (select(attachedDatabase.sprints)
            ..where((s) => s.actionId.isIn(actionIds)))
          .get();
      for (final row in sprintRows) {
        capture.write(
          collection: sprintsCollection,
          entityId: row.id,
          fields: {'action_id': null},
        );
      }
    }
    // The Bypassed rows about this Outcome go with it: every read of them
    // joins `todos`, so a survivor could never surface, but it would linger.
    final db = attachedDatabase;
    final bypassRows = await (db.select(db.focusSessionPlanningBypasses)
          ..where((b) => b.taskId.equals(id)))
        .get();
    for (final row in bypassRows) {
      capture.tombstone(
        collection: focusSessionPlanningBypassesCollection,
        entityId: focusSessionPlanningBypassIdFor(row.focusSessionId, id),
      );
    }
    final rescheduleRows = await (db.select(db.focusSessionReschedules)
          ..where((r) => r.taskId.equals(id)))
        .get();
    for (final row in rescheduleRows) {
      capture.tombstone(
        collection: focusSessionReschedulesCollection,
        entityId: focusSessionRescheduleIdFor(row.focusSessionId, id),
      );
    }
    final decisionRows = await (db.select(db.outcomeBypassDecisions)
          ..where((d) => d.taskId.equals(id)))
        .get();
    for (final row in decisionRows) {
      capture.tombstone(
        collection: outcomeBypassDecisionsCollection,
        entityId: row.id,
      );
    }
    capture.tombstone(collection: todosCollection, entityId: id);
  }

  /// Deletes the Outcome [id] and everything that belongs to it alone.
  ///
  /// Returns 1, or 0 when [id] was already gone.
  ///
  /// The Outcome's one-time pins go with it: every pin its Actions pointed at
  /// is deleted and tombstoned in this same transaction, unless another Action
  /// or a Habit still points at it. A named Place is never touched — it
  /// belongs to the user's list.
  Future<int> deleteOutcome(String id) async {
    return attachedDatabase.capturing(() async {
      final existed = await (select(todos)..where((t) => t.id.equals(id)))
              .getSingleOrNull() !=
          null;
      if (!existed) return 0;
      // Read the pins before the Actions go: once the rows are deleted there
      // is nothing left to say which Places this Outcome owned.
      final placeIdsOnActions = (await (select(actions)
                ..where((a) => a.outcomeId.equals(id) & a.placeId.isNotNull()))
              .map((a) => a.placeId!)
              .get())
          .toSet();
      await _captureDeleteOutcomeCascade(id);
      // Cascade the Outcome's Action rows explicitly (ADR-0001 story 2): the op
      // log has no cascade of its own, so carve-undo must enumerate them to
      // leave no orphans on a peer that reduces this delete — mirroring the
      // `capture_outcomes` cascade convention. Deleted before the Outcome so
      // the delete never trips FK enforcement on the real-table test path. The
      // queued `DELETE /actions/{id}` uploads may 404 if the server's
      // `ON DELETE CASCADE` already removed the row; the connector's fatal-4xx
      // path skips those harmlessly (docs/SYNC.md).
      await (delete(actions)..where((a) => a.outcomeId.equals(id))).go();
      // Only now that this Outcome's Actions are gone can the reference check
      // tell a pin nothing points at any more from one something still does.
      // The drop stays ahead of the `todos` delete, so a failure there rolls
      // the pin delete back with the rest.
      var pinsDropped = false;
      for (final placeId in placeIdsOnActions) {
        if (await attachedDatabase.placeDao
            .dropPinIfUnreferenced(placeId)) {
          pinsDropped = true;
        }
      }
      final db = attachedDatabase;
      await (db.delete(db.focusSessionPlanningBypasses)
            ..where((b) => b.taskId.equals(id)))
          .go();
      await (db.delete(db.focusSessionReschedules)
            ..where((r) => r.taskId.equals(id)))
          .go();
      await (db.delete(db.outcomeBypassDecisions)
            ..where((d) => d.taskId.equals(id)))
          .go();
      // Both ends, for the reason the cascade enumerates them: the link table
      // carries no foreign key, so nothing else removes a link whose Outcome
      // is gone.
      await (db.delete(db.outcomeStartsAfter)
            ..where((l) =>
                l.outcomeId.equals(id) | l.startsAfterOutcomeId.equals(id)))
          .go();
      await (delete(todos)..where((t) => t.id.equals(id))).go();
      attachedDatabase.notifyTodosViewWrite();
      attachedDatabase.notifyActionsViewWrite();
      attachedDatabase.notifyOutcomeStartsAfterViewWrite();
      if (pinsDropped) attachedDatabase.notifyPlacesViewWrite();
      return 1;
    });
  }
}

/// Mutable effect flags one routing leaves for the caller's notifications.
class _RoutingEffects {
  _RoutingEffects({this.touchesAction = false});

  final bool touchesAction;
  bool wroteFallbackAction = false;
  bool actionTerminated = false;
  bool logChanged = false;
  bool promotedPlannedAction = false;
  bool timeContextChanged = false;

  /// The Action that Done closed is current again.
  bool actionReopened = false;

  /// An Action was closed at its Timeboxed limit (issue #49). The `actions`
  /// row changed, so the actions view must be notified.
  bool stoppedAtLimit = false;
}

/// One open Outcome a bulk add can offer, with the context a selection page
/// needs beside it: the Folder the Outcome currently sits in, and whether it
/// already carries the target Folder or Label.
class BulkAddCandidate {
  const BulkAddCandidate({
    required this.outcome,
    this.folderTagId,
    this.folderName,
    this.inTarget = false,
  });

  /// The Outcome itself.
  final Todo outcome;

  /// The id of the Folder the Outcome currently belongs to, if any.
  final String? folderTagId;

  /// The name of that Folder, for the row's second line.
  final String? folderName;

  /// Whether the Outcome already carries the target Folder or Label.
  final bool inTarget;
}

/// Thrown by [TodoDao.applyRouting] and [TodoDao.applyRoutingToOutcomes] when
/// a requested Person no longer exists. The whole write is rolled back;
/// nothing was written.
class StalePersonSelectionException implements Exception {
  const StalePersonSelectionException();
  @override
  String toString() => 'A selected Person no longer exists';
}

/// Thrown by [TodoDao.applyRouting] and [TodoDao.applyRoutingToOutcomes] when
/// a requested follow-up date has no Action to carry it: the Outcome has no
/// current Action and no title to mint one from. The whole write is rolled
/// back; nothing was written.
class FollowUpDateNotApplicableException implements Exception {
  const FollowUpDateNotApplicableException(this.outcomeId);

  /// The Outcome whose follow-up date could not be written.
  final String outcomeId;

  @override
  String toString() =>
      'No Action to carry the follow-up date on Outcome $outcomeId';
}

/// Thrown by [TodoDao.applyRouting] and [TodoDao.applyRoutingToOutcomes] when
/// a follow-up date would replace a named time window the user was not told
/// about. The whole write is rolled back; nothing was written.
class UnmentionedTimeWindowException implements Exception {
  const UnmentionedTimeWindowException(this.outcomeId);

  /// The Outcome whose current Action carries the window.
  final String outcomeId;

  @override
  String toString() =>
      'A follow-up date would replace an unmentioned time window on Outcome '
      '$outcomeId';
}

/// Thrown by [TodoDao.applyRouting] and [TodoDao.applyRoutingToOutcomes] when
/// a follow-up removal is bound to an Action that is no longer the Outcome's
/// current one: the sheet showed that Action's date, and another Action has
/// become current since. The whole write is rolled back; nothing was written,
/// and the Action now current keeps the
/// date it carries.
class StaleFollowUpActionException implements Exception {
  const StaleFollowUpActionException(this.outcomeId, this.actionId);

  /// The Outcome whose follow-up date was to be removed.
  final String outcomeId;

  /// The Action whose date the sheet showed.
  final String actionId;

  @override
  String toString() => 'The Action $actionId whose follow-up date was offered '
      'is no longer current on Outcome $outcomeId';
}

/// Thrown by [TodoDao.applyRouting] and [TodoDao.applyRoutingToOutcomes] when
/// a follow-up removal does not match what the Outcome's current Action carries:
/// the sheet showed a date the Action has moved on from, or (in a batch) showed
/// no date where there is one now. The whole write is rolled back; nothing was
/// written, and the Action keeps the date it carries now.
class StaleFollowUpDateException implements Exception {
  const StaleFollowUpDateException(this.outcomeId, this.actionId, this.shownDate);

  /// The Outcome whose follow-up date was to be removed.
  final String outcomeId;

  /// The Action whose date was checked: the one the sheet read, or the current
  /// one when the sheet showed no date.
  final String actionId;

  /// The date the sheet showed, or null when it showed none.
  final DateTime? shownDate;

  @override
  String toString() => 'The Action $actionId no longer carries the follow-up '
      'date offered on Outcome $outcomeId';
}

/// Thrown by [TodoDao.applyRouting] when the caller passed `refuseIfDone` and
/// the route would reopen an Outcome that is done in local storage: the user
/// chose the move without having seen the completion. Nothing was written.
class OutcomeAlreadyDoneException implements Exception {
  const OutcomeAlreadyDoneException(this.outcomeId);

  /// The Outcome that is already done.
  final String outcomeId;

  @override
  String toString() => 'Outcome $outcomeId is already done, so it was not moved';
}
