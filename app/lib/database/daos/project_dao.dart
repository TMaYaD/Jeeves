/// DAO for Projects and the Project of an Outcome (issue #1761).
///
/// An Outcome is in at most one Project: one column, `todos.project_id`, so two
/// devices that choose different Projects agree on the later choice. Every
/// write runs inside [GtdDatabase.capturing] and describes its effect to the op
/// log. Choosing a Project is Organising, so none of these stamps
/// `last_clarified_at`.
///
/// There is no foreign key from `todos.project_id` to `projects.id`: rows
/// arrive from sync in any order. A value that names no Project reads as none.
library;

import 'package:drift/drift.dart';

import '../../models/intent.dart';
import '../../models/project_placement.dart';
import '../../sync/collection_codecs.dart';
import '../../sync/domain_op_capture.dart';
import '../../sync/hlc.dart';
import '../../utils/uuid.dart';
import '../gtd_database.dart';
import 'todo_dao.dart';

part 'project_dao.g.dart';

/// A Project with the numbers of its Outcomes: open (not done, not trashed)
/// and done (done, not trashed). A trashed Outcome counts in neither.
typedef ProjectWithCounts = ({
  Project project,
  int openCount,
  int doneCount,
});

/// An open Outcome of a Project that waits for one or more Persons.
typedef WaitingOutcome = ({Todo outcome, List<String> personNames});

/// The Outcomes of one Project, in the groups its page shows.
typedef ProjectOutcomes = ({
  List<Todo> canStart,
  List<WaitingOutcome> waiting,
  List<Todo> done,
  List<Todo> trashed,
});

/// An open Outcome that a Project can take in, with the name of the Project it
/// is in now and of the Persons it waits for.
typedef OutcomeToAdd = ({
  Todo outcome,
  String? projectName,
  List<String> personNames,
});

@DriftAccessor(tables: [Projects, Todos, TodoTags, Tags, Actions])
class ProjectDao extends DatabaseAccessor<GtdDatabase> with _$ProjectDaoMixin {
  ProjectDao(super.db);

  static const String _placeNext = 'next';

  /// Every Project, by name without regard to case, then id.
  ///
  /// One grouped pass over the Outcomes gives both counts for every Project,
  /// so the list costs one pass and not one per Project.
  Stream<List<ProjectWithCounts>> watchProjects() {
    return customSelect(
      'SELECT projects.*, '
      'COALESCE(counts.open_count, 0) AS open_count, '
      'COALESCE(counts.done_count, 0) AS done_count '
      'FROM projects '
      'LEFT JOIN ('
      'SELECT project_id, '
      'SUM(CASE WHEN done_at IS NULL THEN 1 ELSE 0 END) AS open_count, '
      'SUM(CASE WHEN done_at IS NOT NULL THEN 1 ELSE 0 END) AS done_count '
      'FROM todos '
      "WHERE project_id IS NOT NULL AND intent != 'trash' "
      'GROUP BY project_id'
      ') AS counts ON counts.project_id = projects.id',
      readsFrom: {projects, todos},
    ).watch().map((rows) {
      final list = <ProjectWithCounts>[
        for (final row in rows)
          (
            project: projects.map(row.data),
            openCount: row.read<int>('open_count'),
            doneCount: row.read<int>('done_count'),
          ),
      ];
      return list
        ..sort((a, b) {
          final byName = a.project.name
              .toLowerCase()
              .compareTo(b.project.name.toLowerCase());
          return byName != 0 ? byName : a.project.id.compareTo(b.project.id);
        });
    });
  }

  /// The Project [projectId], or null when there is none.
  Stream<Project?> watchProject(String projectId) =>
      (select(projects)..where((p) => p.id.equals(projectId)))
          .watchSingleOrNull();

  /// The Outcomes of [projectId] in their groups. An open Outcome with any
  /// Person waits; every other open one can start now. A trashed Outcome that
  /// was also done counts as trashed.
  Stream<ProjectOutcomes> watchProjectOutcomes(String projectId) {
    return customSelect(
      'SELECT ${TodoDao.todoProjectionSql('todos')}, tg.name AS person_name '
      'FROM todos '
      'LEFT JOIN (todo_tags tt JOIN tags tg '
      "ON tg.id = tt.tag_id AND tg.type = 'person') "
      'ON tt.todo_id = todos.id '
      'WHERE todos.project_id = ? '
      'ORDER BY todos.created_at, todos.id',
      variables: [Variable<String>(projectId)],
      readsFrom: {todos, todoTags, tags, actions},
    ).watch().map(_groupOutcomes);
  }

  ProjectOutcomes _groupOutcomes(List<QueryRow> rows) {
    final outcomes = <String, Todo>{};
    final personNames = <String, Set<String>>{};
    for (final row in rows) {
      final outcome = todos.map(row.data);
      outcomes[outcome.id] = outcome;
      final person = row.readNullable<String>('person_name');
      if (person != null) {
        personNames.putIfAbsent(outcome.id, () => {}).add(person);
      }
    }

    final canStart = <Todo>[];
    final waiting = <WaitingOutcome>[];
    final done = <Todo>[];
    final trashed = <Todo>[];
    for (final outcome in outcomes.values) {
      final names = personNames[outcome.id];
      if (outcome.intent == Intent.trash.value) {
        trashed.add(outcome);
      } else if (outcome.doneAt != null) {
        done.add(outcome);
      } else if (names != null) {
        waiting.add((outcome: outcome, personNames: names.toList()..sort()));
      } else {
        canStart.add(outcome);
      }
    }
    done.sort((a, b) => b.doneAt!.compareTo(a.doneAt!));
    // The order of the Trash list (`TodoDao.watchTrash`).
    DateTime trashedAt(Todo t) =>
        t.lastClarifiedAt ?? t.updatedAt ?? t.createdAt;
    trashed.sort((a, b) => trashedAt(b).compareTo(trashedAt(a)));
    return (
      canStart: canStart,
      waiting: waiting,
      done: done,
      trashed: trashed,
    );
  }

  /// The open Outcomes of [outcomeIds] as they are now, in that order.
  Future<List<ChosenOutcome>> outcomesForPlacement(
      List<String> outcomeIds) async {
    return attachedDatabase.uncapturedTransaction(() async => [
          for (final outcome in await _openOutcomes(outcomeIds))
            (
              id: outcome.id,
              title: outcome.title,
              projectId: outcome.projectId,
            ),
        ]);
  }

  /// Every open Outcome that is not in the Project [projectId], oldest first.
  Stream<List<OutcomeToAdd>> watchOutcomesToAdd(String projectId) {
    return customSelect(
      'SELECT ${TodoDao.todoProjectionSql('todos')}, '
      'p.name AS project_name, tg.name AS person_name '
      'FROM todos '
      'LEFT JOIN projects p ON p.id = todos.project_id '
      'LEFT JOIN (todo_tags tt JOIN tags tg '
      "ON tg.id = tt.tag_id AND tg.type = 'person') "
      'ON tt.todo_id = todos.id '
      'WHERE todos.done_at IS NULL '
      "AND todos.intent IN ('next', 'maybe') "
      'AND todos.project_id IS NOT ? '
      'ORDER BY todos.created_at, todos.id',
      variables: [Variable<String>(projectId)],
      readsFrom: {todos, projects, todoTags, tags, actions},
    ).watch().map(_toAdd);
  }

  List<OutcomeToAdd> _toAdd(List<QueryRow> rows) {
    final firstRows = <String, QueryRow>{};
    final personNames = <String, Set<String>>{};
    for (final row in rows) {
      final id = row.read<String>('id');
      firstRows.putIfAbsent(id, () => row);
      final person = row.readNullable<String>('person_name');
      if (person != null) personNames.putIfAbsent(id, () => {}).add(person);
    }
    return [
      for (final MapEntry(key: id, value: row) in firstRows.entries)
        (
          outcome: todos.map(row.data),
          projectName: row.readNullable<String>('project_name'),
          personNames: (personNames[id]?.toList() ?? [])..sort(),
        ),
    ];
  }

  /// Puts the Outcome in the Project [projectId], moving it if it was in
  /// another. A Someday/Maybe Outcome goes to Next.
  Future<PlacementResult> putOutcomeInProject({
    required String outcomeId,
    required String projectId,
    DateTime? now,
  }) {
    final ts = (now ?? DateTime.now()).toUtc();
    return _writing(outcomeId, () async {
      final outcome = await _outcome(outcomeId);
      if (outcome == null) return const OutcomeGone();
      if (outcome.projectId == projectId) return const PlacementUnchanged();
      final project = await _project(projectId);
      if (project == null) return const ProjectGone();

      await _markUsed(projectId, ts);
      return Placed(await _place(outcome, projectId));
    });
  }

  /// Makes a Project called [name] and puts the Outcome in it.
  Future<PlacementResult> putOutcomeInNewProject({
    required String outcomeId,
    required String name,
    required String userId,
    DateTime? now,
  }) {
    final trimmed = name.trim();
    if (!_isAcceptableName(trimmed)) return Future.value(const NameRefused());
    final ts = (now ?? DateTime.now()).toUtc();
    return _writing(outcomeId, () async {
      final outcome = await _outcome(outcomeId);
      if (outcome == null) return const OutcomeGone();

      final id = await _makeProject(trimmed, userId, ts);
      return Placed(await _place(outcome, id, madeProjectId: id));
    });
  }

  /// Takes the Outcome out of its Project. The Project stays.
  Future<PlacementResult> takeOutcomeOut({required String outcomeId}) {
    return _writing(outcomeId, () async {
      final outcome = await _outcome(outcomeId);
      if (outcome == null) return const OutcomeGone();
      final previous = outcome.projectId;
      if (previous == null) return const PlacementUnchanged();
      await _writeOutcome(outcomeId, projectId: const Value(null));
      return Placed(ProjectPlacement(
        outcomeId: outcomeId,
        projectId: null,
        previousProjectId: previous,
      ));
    });
  }

  /// Puts back what [change] wrote. Each part is put back only if the Outcome
  /// still holds the write being undone, so a later change is left alone, even
  /// one that returns to the same value. A Project the change made is removed
  /// if no Outcome is in it.
  Future<void> undoPlacement(ProjectPlacement change) async {
    final held = await _heldClocks(change);
    await attachedDatabase.capturing(() async {
      await _restore(change, held);
      await _removeIfEmpty(change.madeProjectId);
    });
    _notify();
  }

  /// Puts each open Outcome of [outcomeIds] in the Project [projectId], as one
  /// change.
  Future<BatchPlacement> putOutcomesInProject(
    List<String> outcomeIds,
    String projectId, {
    DateTime? now,
  }) {
    final ts = (now ?? DateTime.now()).toUtc();
    return _writingBatch(() async {
      if (await _project(projectId) == null) {
        return const BatchPlacement(status: BatchPlacementStatus.projectGone);
      }
      final open = await _openOutcomes(outcomeIds);
      final moving = open.where((o) => o.projectId != projectId).toList();
      if (moving.isEmpty) {
        return BatchPlacement(
          status: BatchPlacementStatus.nothingToWrite,
          projectId: projectId,
          outcomeCount: open.length,
        );
      }
      await _markUsed(projectId, ts);
      return BatchPlacement(
        status: BatchPlacementStatus.written,
        changes: [
          for (final outcome in moving) await _place(outcome, projectId),
        ],
        projectId: projectId,
        outcomeCount: open.length,
      );
    });
  }

  /// Makes one Project called [name] and puts each open Outcome of
  /// [outcomeIds] in it. Makes none when no chosen Outcome is still open.
  Future<BatchPlacement> putOutcomesInNewProject(
    List<String> outcomeIds,
    String name,
    String userId, {
    DateTime? now,
  }) {
    final trimmed = name.trim();
    if (!_isAcceptableName(trimmed)) {
      return Future.value(
          const BatchPlacement(status: BatchPlacementStatus.nameRefused));
    }
    final ts = (now ?? DateTime.now()).toUtc();
    return _writingBatch(() async {
      final open = await _openOutcomes(outcomeIds);
      if (open.isEmpty) {
        return const BatchPlacement(
            status: BatchPlacementStatus.nothingToWrite);
      }
      final id = await _makeProject(trimmed, userId, ts);
      return BatchPlacement(
        status: BatchPlacementStatus.written,
        changes: [for (final outcome in open) await _place(outcome, id)],
        projectId: id,
        outcomeCount: open.length,
        madeProjectId: id,
      );
    });
  }

  /// Takes each open Outcome of [outcomeIds] out of its Project. A value that
  /// names no Project reads as none, and is left alone: its Project may not
  /// have arrived from sync yet.
  Future<BatchPlacement> takeOutcomesOut(List<String> outcomeIds) {
    return _writingBatch(() async {
      final known = {
        for (final project in await select(projects).get()) project.id,
      };
      final changes = <ProjectPlacement>[];
      for (final outcome in await _openOutcomes(outcomeIds)) {
        final previous = outcome.projectId;
        if (previous == null || !known.contains(previous)) continue;
        await _writeOutcome(outcome.id, projectId: const Value(null));
        changes.add(ProjectPlacement(
          outcomeId: outcome.id,
          projectId: null,
          previousProjectId: previous,
        ));
      }
      return BatchPlacement(
        status: changes.isEmpty
            ? BatchPlacementStatus.nothingToWrite
            : BatchPlacementStatus.written,
        changes: changes,
        outcomeCount: changes.length,
      );
    });
  }

  /// Puts back everything [change] wrote, as one change, by the rule of
  /// [undoPlacement].
  Future<void> undoBatchPlacement(BatchPlacement change) async {
    final held = [
      for (final placement in change.changes)
        (placement, await _heldClocks(placement)),
    ];
    await attachedDatabase.capturing(() async {
      for (final (placement, clocks) in held) {
        await _restore(placement, clocks);
      }
      await _removeIfEmpty(change.madeProjectId);
    });
    _notify();
  }

  /// Gives the Project a new name. Returns whether the Project now carries it:
  /// false for a blank or over-long name, or a Project that is gone.
  Future<bool> renameProject({
    required String projectId,
    required String name,
    DateTime? now,
  }) async {
    final trimmed = name.trim();
    if (!_isAcceptableName(trimmed)) return false;
    final ts = (now ?? DateTime.now()).toUtc();
    final renamed = await attachedDatabase.capturing(() async {
      final project = await _project(projectId);
      if (project == null) return false;
      if (project.name == trimmed) return true;
      await (update(projects)..where((p) => p.id.equals(projectId))).write(
        ProjectsCompanion(name: Value(trimmed), updatedAt: Value(ts)),
      );
      attachedDatabase.opCapture.write(
        collection: projectsCollection,
        entityId: projectId,
        fields: {'name': trimmed, 'updated_at': encodeInstant(ts)},
      );
      return true;
    });
    if (renamed) attachedDatabase.notifyProjectsViewWrite();
    return renamed;
  }

  /// Runs a write of the Outcome's Project, and stamps its result with the
  /// clock the write was given.
  Future<PlacementResult> _writing(
    String outcomeId,
    Future<PlacementResult> Function() body,
  ) async {
    CaptureScope? scope;
    final result = await attachedDatabase.capturing(() {
      scope = attachedDatabase.opCapture.currentScope;
      return body();
    });
    if (result is! Placed) return result;
    _notify();
    return Placed(
        result.change.stamped(scope?.stampOf(todosCollection, outcomeId)));
  }

  /// [_writing] for several Outcomes: each part of the result is stamped.
  Future<BatchPlacement> _writingBatch(
      Future<BatchPlacement> Function() body) async {
    CaptureScope? scope;
    final result = await attachedDatabase.capturing(() {
      scope = attachedDatabase.opCapture.currentScope;
      return body();
    });
    if (result.status != BatchPlacementStatus.written) return result;
    _notify();
    return result.withChanges([
      for (final change in result.changes)
        change.stamped(scope?.stampOf(todosCollection, change.outcomeId)),
    ]);
  }

  void _notify() {
    attachedDatabase.notifyTodosViewWrite();
    attachedDatabase.notifyProjectsViewWrite();
  }

  /// Writes [projectId] on the Outcome, and Next if it was on Someday/Maybe.
  Future<ProjectPlacement> _place(
    Todo outcome,
    String projectId, {
    String? madeProjectId,
  }) async {
    final fromMaybe = outcome.intent == Intent.maybe.value;
    await _writeOutcome(
      outcome.id,
      projectId: Value(projectId),
      intent: fromMaybe ? Value(Intent.next.value) : const Value.absent(),
    );
    return ProjectPlacement(
      outcomeId: outcome.id,
      projectId: projectId,
      previousProjectId: outcome.projectId,
      movedFromMaybe: fromMaybe,
      madeProjectId: madeProjectId,
    );
  }

  Future<void> _writeOutcome(
    String outcomeId, {
    Value<String?> projectId = const Value.absent(),
    Value<String> intent = const Value.absent(),
  }) async {
    await (update(todos)..where((t) => t.id.equals(outcomeId))).write(
      TodosCompanion(projectId: projectId, intent: intent),
    );
    attachedDatabase.opCapture.write(
      collection: todosCollection,
      entityId: outcomeId,
      fields: {
        if (projectId.present) 'project_id': projectId.value,
        if (intent.present) 'intent': intent.value,
      },
    );
  }

  /// The Outcomes of [outcomeIds] that are still open, in that order.
  Future<List<Todo>> _openOutcomes(List<String> outcomeIds) async {
    final open =
        await attachedDatabase.todoDao.openOutcomeIds(outcomeIds.toSet());
    return [
      for (final id in outcomeIds)
        if (open.contains(id)) (await _outcome(id))!,
    ];
  }

  Future<String> _makeProject(String name, String userId, DateTime ts) async {
    final id = uuid.v4();
    final instant = encodeInstant(ts)!;
    await into(projects).insert(ProjectsCompanion(
      id: Value(id),
      userId: Value(userId),
      name: Value(name),
      projectPlace: const Value(_placeNext),
      lastUsedAt: Value(instant),
      createdAt: Value(ts),
    ));
    // Creation asserts the full field set, so a peer can build the row.
    attachedDatabase.opCapture.write(
      collection: projectsCollection,
      entityId: id,
      fields: {
        'user_id': userId,
        'name': name,
        'project_place': _placeNext,
        'last_used_at': instant,
        'created_at': instant,
      },
    );
    return id;
  }

  Future<void> _markUsed(String projectId, DateTime ts) async {
    final lastUsedAt = encodeInstant(ts)!;
    await (update(projects)..where((p) => p.id.equals(projectId)))
        .write(ProjectsCompanion(lastUsedAt: Value(lastUsedAt)));
    attachedDatabase.opCapture.write(
      collection: projectsCollection,
      entityId: projectId,
      fields: {'last_used_at': lastUsedAt},
    );
  }

  /// The clocks the Outcome's fields hold now, or null where nothing says
  /// which write [change] made. Read before the scope: the host writes the
  /// domain store to answer.
  Future<Map<String, Hlc>?> _heldClocks(ProjectPlacement change) async {
    if (change.writtenAt == null) return null;
    return attachedDatabase.opCapture
        .heldClocks(todosCollection, change.outcomeId);
  }

  /// The Outcome's part of an Undo, by the [held] clocks of [_heldClocks].
  Future<void> _restore(
    ProjectPlacement change,
    Map<String, Hlc>? held,
  ) async {
    final outcome = await _outcome(change.outcomeId);
    if (outcome == null) return;
    bool isStillThatWrite(String field) =>
        held == null || held[field] == change.writtenAt;
    final restoreProject = outcome.projectId == change.projectId &&
        isStillThatWrite('project_id');
    final restoreMaybe = change.movedFromMaybe &&
        outcome.intent == Intent.next.value &&
        isStillThatWrite('intent');
    if (!restoreProject && !restoreMaybe) return;
    await _writeOutcome(
      change.outcomeId,
      projectId: restoreProject
          ? Value(change.previousProjectId)
          : const Value.absent(),
      intent:
          restoreMaybe ? Value(Intent.maybe.value) : const Value.absent(),
    );
  }

  /// Removes the Project [projectId] if no Outcome is in it.
  Future<void> _removeIfEmpty(String? projectId) async {
    if (projectId == null || await _project(projectId) == null) return;
    final member = await (select(todos)
          ..where((t) => t.projectId.equals(projectId))
          ..limit(1))
        .getSingleOrNull();
    if (member != null) return;
    await (delete(projects)..where((p) => p.id.equals(projectId))).go();
    attachedDatabase.opCapture.tombstone(
      collection: projectsCollection,
      entityId: projectId,
    );
  }

  Future<Todo?> _outcome(String id) =>
      attachedDatabase.todoDao.getTodo(id);

  Future<Project?> _project(String id) =>
      (select(projects)..where((p) => p.id.equals(id))).getSingleOrNull();

  static bool _isAcceptableName(String trimmed) =>
      trimmed.isNotEmpty && trimmed.length <= Projects.maxNameLength;
}
