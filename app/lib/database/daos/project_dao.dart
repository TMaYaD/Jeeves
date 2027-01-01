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
import '../../models/outcome_order.dart';
import '../../models/project_placement.dart';
import '../../sync/collection_codecs.dart';
import '../../sync/domain_op_capture.dart';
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

/// An open Outcome held up by open ones it starts after.
typedef LaterOutcome = ({
  Todo outcome,
  List<String> startsAfterTitles,
  List<String> personNames,
});

/// A link every device ignores because it closes a loop with older ones.
typedef IgnoredLink = ({
  StartsAfterLink link,
  String outcomeTitle,
  String startsAfterTitle,
});

/// The Outcomes of one Project, in the groups its page shows.
typedef ProjectOutcomes = ({
  List<Todo> canStart,
  List<WaitingOutcome> waiting,
  List<Todo> done,
  List<Todo> trashed,
  List<LaterOutcome> later,
  List<IgnoredLink> ignored,
});

/// A Project's Outcomes with the order their Starts after links give them.
class ProjectOrder {
  ProjectOrder({
    required this.members,
    required this.personNames,
    required Iterable<StartsAfterLink> links,
  }) : order = OutcomeOrder(
          memberIds: [for (final outcome in members) outcome.id],
          links: links,
        );

  /// Every Outcome of the Project, done and trashed ones included, by creation.
  final List<Todo> members;

  /// The Persons each waiting Outcome waits for, by name.
  final Map<String, List<String>> personNames;

  final OutcomeOrder order;

  late final Map<String, Todo> _byId = {
    for (final outcome in members) outcome.id: outcome,
  };

  /// Open: neither done nor trashed.
  static bool isOpen(Todo outcome) =>
      outcome.intent != Intent.trash.value && outcome.doneAt == null;

  /// The Outcome [outcomeId] of this Project, or null.
  Todo? member(String outcomeId) => _byId[outcomeId];

  /// The open Outcomes, each after those it starts after.
  late final List<Todo> open = [
    for (final id in order.inOrder([
      for (final outcome in members)
        if (isOpen(outcome)) outcome.id,
    ]))
      _byId[id]!,
  ];

  /// The open Outcomes [outcomeId] directly starts after, in link order.
  List<Todo> openEarlier(String outcomeId) => [
        for (final id in order.startsAfter(outcomeId))
          if (isOpen(_byId[id]!)) _byId[id]!,
      ];

  /// The open Outcomes that directly start after [outcomeId], in link order.
  List<Todo> openLater(String outcomeId) => [
        for (final id in order.startedAfter(outcomeId))
          if (isOpen(_byId[id]!)) _byId[id]!,
      ];

  /// The open Outcomes [outcomeId] may be said to start after.
  List<Todo> offeredFor(String outcomeId) => [
        for (final id in order.offeredFor(outcomeId, [
          for (final outcome in open) outcome.id,
        ]))
          _byId[id]!,
      ];

  /// Whether a stored link, ignored ones included, joins [outcomeId] to another
  /// Outcome of the Project.
  bool hasTie(String outcomeId) => [...order.kept, ...order.ignored].any((l) =>
      l.outcomeId == outcomeId || l.startsAfterOutcomeId == outcomeId);

  /// The groups the Project's page shows. An open Outcome held up by another is
  /// Later; of the rest, one with any Person waits and every other can start
  /// now. A trashed Outcome that was also done counts as trashed.
  ProjectOutcomes get groups {
    final canStart = <Todo>[];
    final waiting = <WaitingOutcome>[];
    final done = <Todo>[];
    final trashed = <Todo>[];
    for (final outcome in members) {
      final names = personNames[outcome.id];
      if (outcome.intent == Intent.trash.value) {
        trashed.add(outcome);
      } else if (outcome.doneAt != null) {
        done.add(outcome);
      } else if (openEarlier(outcome.id).isNotEmpty) {
        continue;
      } else if (names != null) {
        waiting.add((outcome: outcome, personNames: names));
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
      later: [
        for (final outcome in open)
          if (openEarlier(outcome.id).isNotEmpty)
            (
              outcome: outcome,
              startsAfterTitles: [
                for (final earlier in openEarlier(outcome.id)) earlier.title,
              ],
              personNames: personNames[outcome.id] ?? const [],
            ),
      ],
      ignored: [
        for (final link in order.ignored)
          (
            link: link,
            outcomeTitle: _byId[link.outcomeId]!.title,
            startsAfterTitle: _byId[link.startsAfterOutcomeId]!.title,
          ),
      ],
    );
  }
}

@DriftAccessor(
    tables: [Projects, Todos, TodoTags, Tags, Actions, OutcomeStartsAfter])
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

  /// The Outcomes of [projectId] in the groups its page shows.
  Stream<ProjectOutcomes> watchProjectOutcomes(String projectId) =>
      watchProjectOrder(projectId).map((order) => order.groups);

  /// The Outcomes of [projectId] and the order its links give them. A link is
  /// read with its later Outcome.
  Stream<ProjectOrder> watchProjectOrder(String projectId) {
    return customSelect(
      'SELECT ${TodoDao.todoProjectionSql('todos')}, tg.name AS person_name, '
      'l.starts_after_outcome_id AS link_earlier, '
      'l.linked_at AS link_linked_at '
      'FROM todos '
      'LEFT JOIN (todo_tags tt JOIN tags tg '
      "ON tg.id = tt.tag_id AND tg.type = 'person') "
      'ON tt.todo_id = todos.id '
      'LEFT JOIN outcome_starts_after l ON l.outcome_id = todos.id '
      'WHERE todos.project_id = ? '
      'ORDER BY todos.created_at, todos.id',
      variables: [Variable<String>(projectId)],
      readsFrom: {todos, todoTags, tags, actions, outcomeStartsAfter},
    ).watch().map(_readOrder);
  }

  ProjectOrder _readOrder(List<QueryRow> rows) {
    final outcomes = <String, Todo>{};
    final personNames = <String, Set<String>>{};
    final links = <StartsAfterLink>{};
    for (final row in rows) {
      final outcome = todos.map(row.data);
      outcomes[outcome.id] = outcome;
      final person = row.readNullable<String>('person_name');
      if (person != null) {
        personNames.putIfAbsent(outcome.id, () => {}).add(person);
      }
      final earlier = row.readNullable<String>('link_earlier');
      if (earlier != null) {
        links.add(StartsAfterLink(
          outcomeId: outcome.id,
          startsAfterOutcomeId: earlier,
          linkedAt: row.read<String>('link_linked_at'),
        ));
      }
    }
    return ProjectOrder(
      members: outcomes.values.toList(),
      personNames: {
        for (final MapEntry(:key, :value) in personNames.entries)
          key: value.toList()..sort(),
      },
      links: links,
    );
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

      final lastUsedAt = encodeInstant(ts)!;
      await (update(projects)..where((p) => p.id.equals(projectId)))
          .write(ProjectsCompanion(lastUsedAt: Value(lastUsedAt)));
      attachedDatabase.opCapture.write(
        collection: projectsCollection,
        entityId: projectId,
        fields: {'last_used_at': lastUsedAt},
      );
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

      final id = uuid.v4();
      final instant = encodeInstant(ts)!;
      await into(projects).insert(ProjectsCompanion(
        id: Value(id),
        userId: Value(userId),
        name: Value(trimmed),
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
          'name': trimmed,
          'project_place': _placeNext,
          'last_used_at': instant,
          'created_at': instant,
        },
      );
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
      final cut =
          await _writeOutcome(outcomeId, projectId: const Value(null));
      return Placed(ProjectPlacement(
        outcomeId: outcomeId,
        projectId: null,
        previousProjectId: previous,
        cutLinks: cut,
        cutTies: await _tied(outcomeId, cut, previous),
      ));
    });
  }

  /// Puts back what [change] wrote. Each part is put back only if the Outcome
  /// still holds the write being undone, so a later change is left alone, even
  /// one that returns to the same value. A Project the change made is removed
  /// if no Outcome is in it.
  Future<void> undoPlacement(ProjectPlacement change) async {
    // Read before the scope: the host writes the domain store to answer.
    final written = change.writtenAt;
    final held = written == null
        ? null
        : await attachedDatabase.opCapture
            .heldClocks(todosCollection, change.outcomeId);
    bool isStillThatWrite(String field) =>
        held == null || held[field] == written;

    await attachedDatabase.capturing(() async {
      final outcome = await _outcome(change.outcomeId);
      if (outcome != null) {
        final restoreProject = outcome.projectId == change.projectId &&
            isStillThatWrite('project_id');
        final restoreMaybe = change.movedFromMaybe &&
            outcome.intent == Intent.next.value &&
            isStillThatWrite('intent');
        if (restoreProject || restoreMaybe) {
          await _writeOutcome(
            change.outcomeId,
            projectId: restoreProject
                ? Value(change.previousProjectId)
                : const Value.absent(),
            intent: restoreMaybe
                ? Value(Intent.maybe.value)
                : const Value.absent(),
          );
          if (restoreProject) {
            await attachedDatabase.startsAfterDao.restoreLinks(change.cutLinks);
          }
        }
      }
      final made = change.madeProjectId;
      if (made == null || await _project(made) == null) return;
      final member = await (select(todos)
            ..where((t) => t.projectId.equals(made))
            ..limit(1))
          .getSingleOrNull();
      if (member != null) return;
      await (delete(projects)..where((p) => p.id.equals(made))).go();
      attachedDatabase.opCapture.tombstone(
        collection: projectsCollection,
        entityId: made,
      );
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

  void _notify() {
    attachedDatabase.notifyTodosViewWrite();
    // Notifies `projects` too.
    attachedDatabase.notifyOutcomeStartsAfterViewWrite();
  }

  /// Writes [projectId] on the Outcome, and Next if it was on Someday/Maybe.
  Future<ProjectPlacement> _place(
    Todo outcome,
    String projectId, {
    String? madeProjectId,
  }) async {
    final fromMaybe = outcome.intent == Intent.maybe.value;
    final cut = await _writeOutcome(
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
      cutLinks: cut,
      cutTies: await _tied(outcome.id, cut, outcome.projectId),
    );
  }

  /// Whether one of [links] joins [outcomeId] to an Outcome of [projectId].
  Future<bool> _tied(
      String outcomeId, List<StartsAfterLink> links, String? projectId) async {
    if (projectId == null) return false;
    for (final link in links) {
      final other = link.outcomeId == outcomeId
          ? link.startsAfterOutcomeId
          : link.outcomeId;
      if ((await _outcome(other))?.projectId == projectId) return true;
    }
    return false;
  }

  /// Writes the Outcome's Project, its intent, or both. A change of Project by
  /// any route cuts every Starts after link that touches the Outcome (issue
  /// #1334), one that arrived while it was in no Project included. Returns what
  /// was cut.
  Future<List<StartsAfterLink>> _writeOutcome(
    String outcomeId, {
    Value<String?> projectId = const Value.absent(),
    Value<String> intent = const Value.absent(),
  }) async {
    var cut = const <StartsAfterLink>[];
    if (projectId.present &&
        (await _outcome(outcomeId))?.projectId != projectId.value) {
      cut = await attachedDatabase.startsAfterDao.cutLinks(outcomeId);
    }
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
    return cut;
  }

  Future<Todo?> _outcome(String id) =>
      attachedDatabase.todoDao.getTodo(id);

  Future<Project?> _project(String id) =>
      (select(projects)..where((p) => p.id.equals(id))).getSingleOrNull();

  static bool _isAcceptableName(String trimmed) =>
      trimmed.isNotEmpty && trimmed.length <= Projects.maxNameLength;
}
