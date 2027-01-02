/// Which entities share a vault page, and how merged state becomes a page model.
///
/// Pure: merged [Change]s in, a [PageModel] out. No host, no folder, no clocks
/// compared — the plugin is a carrier, so this file only arranges values the
/// host already settled.
///
/// Three kinds of page: an Outcome page (the Outcome, its Actions, its tag links
/// and the Tags they name, its bypass decisions, its stand-alone TimeLogs), a
/// session sheet (the FocusSession and everything that hangs off it) and an Inbox
/// page (the Capture, its tag hints and links to Outcomes).
library;

import '../collection_codecs.dart';
import '../host/change.dart';
import '../../database/tables.dart' show labelTagType, retiredLabelTagType;
import 'page_codec.dart';

enum VaultPageKind {
  outcome('Outcomes'),
  session('Sessions'),
  capture('Inbox'),

  /// Pages the app keeps for itself, so a new install can bring its data back.
  /// Read only. Scanned last: Actions arrive before the Sprints that name them.
  appOwned('Jeeves');

  const VaultPageKind(this.folder);

  /// The top-level vault folder pages of this kind live in.
  final String folder;
}

/// Identity of a page: what it is about, never where it sits in the folder.
class VaultPageKey {
  const VaultPageKey(this.kind, this.entityId);

  final VaultPageKind kind;
  final String entityId;

  @override
  bool operator ==(Object other) =>
      other is VaultPageKey && other.kind == kind && other.entityId == entityId;

  @override
  int get hashCode => Object.hash(kind, entityId);

  @override
  String toString() => '${kind.folder}/$entityId';
}

/// The page an entity of [change] belongs on, or null when it has no page of its
/// own. Tags, preferences and Sprints sit on pages the app keeps for itself.
VaultPageKey? pageOwning(Change change) {
  String? field(String name) {
    final value = change.fields[name]?.value;
    return value is String && value.isNotEmpty ? value : null;
  }

  switch (change.collection) {
    case todosCollection:
    case vaultOutcomePageNamesCollection:
      return VaultPageKey(VaultPageKind.outcome, change.entityId);
    case actionsCollection:
      final outcome = field('outcome_id');
      return outcome == null ? null : VaultPageKey(VaultPageKind.outcome, outcome);
    case todoTagsCollection:
      final outcome = field('todo_id');
      return outcome == null ? null : VaultPageKey(VaultPageKind.outcome, outcome);
    case outcomeStartsAfterCollection:
      // The link is written on the later Outcome's page.
      final outcome = field('outcome_id');
      return outcome == null ? null : VaultPageKey(VaultPageKind.outcome, outcome);
    case outcomeBypassDecisionsCollection:
      final outcome = field('task_id');
      return outcome == null ? null : VaultPageKey(VaultPageKind.outcome, outcome);
    case timeLogsCollection:
      final session = field('focus_session_id');
      if (session != null) return VaultPageKey(VaultPageKind.session, session);
      final outcome = field('task_id');
      return outcome == null ? null : VaultPageKey(VaultPageKind.outcome, outcome);
    case focusSessionsCollection:
      return VaultPageKey(VaultPageKind.session, change.entityId);
    case focusSessionTasksCollection:
    case focusSessionDispositionsCollection:
    case focusSessionPlanningBypassesCollection:
    case focusSessionReschedulesCollection:
      final session = field('focus_session_id');
      return session == null ? null : VaultPageKey(VaultPageKind.session, session);
    case capturesCollection:
      return VaultPageKey(VaultPageKind.capture, change.entityId);
    case captureTagsCollection:
    case captureOutcomesCollection:
      final capture = field('capture_id');
      return capture == null ? null : VaultPageKey(VaultPageKind.capture, capture);
    case tagsCollection:
      return const VaultPageKey(VaultPageKind.appOwned, 'tags');
    case userPreferencesCollection:
      return const VaultPageKey(VaultPageKind.appOwned, 'preferences');
    case projectsCollection:
      return const VaultPageKey(VaultPageKind.appOwned, 'projects');
    case sprintsCollection:
      final started = parseTimestampUtcMs(change.fields['started_at']?.value);
      final date = started == null ? 'undated' : started.substring(0, 10);
      return VaultPageKey(VaultPageKind.appOwned, 'sprints-$date');
  }
  return null;
}

/// Where a page the app keeps for itself sits in the vault. A pure function of
/// the page id, so every device writes the same path.
String appOwnedPagePath(String pageId) {
  const sprintsPrefix = 'sprints-';
  if (pageId.startsWith(sprintsPrefix)) {
    return '${VaultPageKind.appOwned.folder}/Sprints/'
        '${pageId.substring(sprintsPrefix.length)}.md';
  }
  return '${VaultPageKind.appOwned.folder}/'
      '${pageId[0].toUpperCase()}${pageId.substring(1)}.md';
}

/// The Tag ids a junction [change] links to, or null for any other entity.
String? linkedTagId(Change change) {
  if (change.collection != todoTagsCollection &&
      change.collection != captureTagsCollection) {
    return null;
  }
  final value = change.fields['tag_id']?.value;
  return value is String ? value : null;
}

/// The entities a [change] links to, as `collection/entityId` refs: the Tag a
/// junction names, and the page-name record of an Outcome a session plans. Each
/// is carried by the page holding the change, though it has no page position
/// there.
List<String> linkedEntityRefs(Change change) {
  final tagId = linkedTagId(change);
  if (tagId != null) return ['$tagsCollection/$tagId'];
  if (change.collection == todosCollection) {
    final projectId = change.fields['project_id']?.value;
    if (projectId is String && projectId.isNotEmpty) {
      return ['$projectsCollection/$projectId'];
    }
  }
  if (change.collection == focusSessionTasksCollection) {
    final taskId = change.fields['task_id']?.value;
    if (taskId is String) return ['$vaultOutcomePageNamesCollection/$taskId'];
  }
  return const [];
}

/// The longest filename stem a page-name record may hold.
const int maxOutcomePageStemLength = 200;

/// Whether [stem] can be a page's filename (without folder and `.md`) and sit
/// inside a `[[...]]` link. A stem comes from a page's block, so it is checked
/// before it becomes a path.
bool isUsableOutcomePageStem(Object? stem) =>
    stem is String &&
    stem.isNotEmpty &&
    stem.length <= maxOutcomePageStemLength &&
    !stem.startsWith('.') &&
    !RegExp(r'[/\\\[\]|#^\x00-\x1f\x7f]').hasMatch(stem);

/// Whether Windows can hold a file called [stem] plus an extension. A device
/// name is taken whatever follows its first dot.
bool isWindowsFileStem(String stem) {
  if (RegExp(r'[<>:"/\\|?*\x00-\x1f\x7f]').hasMatch(stem)) return false;
  final name = stem.split('.').first.trim().toLowerCase();
  return !RegExp(r'^(con|prn|aux|nul|com[0-9¹²³]|lpt[0-9¹²³])$').hasMatch(name);
}

/// The filename stem a page's own [block] records for [outcomeId], or null when
/// it records none the block's clock stamped.
String? recordedOutcomePageStem(List<BlockEntry>? block, String outcomeId) {
  BlockEntry? found;
  for (final entry in block ?? const <BlockEntry>[]) {
    if (entry.collection != vaultOutcomePageNamesCollection ||
        entry.entityId != outcomeId) {
      continue;
    }
    if (entry.isTombstone) return null;
    if (entry.field == 'file_stem') found = entry;
  }
  if (found == null || !found.hasCarriedValue) return null;
  final value = found.carriedValue;
  if (value is! String || digestOf(value) != found.digest) return null;
  return value;
}

/// Fields whose value the page shows, so a hand edit can be told from a copy by
/// its digest. Every other field of every entity travels in the block.
///
/// An Outcome's own fields, and a Capture's clarification. Action lines are
/// matched to Actions by the clocks and values in the block, a Capture's title
/// and notes are written once and never read back, and session sheets are read
/// only, so all of theirs travel in the block with their values.
/// A Label's stored value, and the retired one older peers may still send.
const Set<String> _labelTypes = {labelTagType, retiredLabelTagType};

const Map<String, Set<String>> _shownFields = {
  todosCollection: {'title', 'intent', 'due_date', 'notes'},
  capturesCollection: {'clarified_at'},
};

/// Arrange the merged entities of one page.
///
/// [entities] holds every entity that belongs on the page, deleted ones too (a
/// deletion is a tombstone, not absence), and the Tags the page's links name.
/// [titles] holds the title of each Outcome the page's Outcome starts after:
/// those Outcomes are on their own pages, not in this one's [entities].
PageModel layOutPage(VaultPageKey key, List<Change> entities,
    {Map<String, String> titles = const {}}) {
  final sorted = [...entities]..sort((a, b) {
      final byCollection = a.collection.compareTo(b.collection);
      return byCollection != 0 ? byCollection : a.entityId.compareTo(b.entityId);
    });
  final root = sorted.where((change) =>
      change.entityId == key.entityId &&
      (change.collection == todosCollection ||
          change.collection == focusSessionsCollection ||
          change.collection == capturesCollection));

  final frontmatter = <String, Object>{'id': key.entityId};
  var notes = '';
  final checklist = <ChecklistLine>[];

  Object? rootValue(String field) =>
      root.isEmpty ? null : root.first.fields[field]?.value;

  final tagsById = {
    for (final change in sorted)
      if (change.collection == tagsCollection && change.tombstone == null)
        change.entityId: change,
  };
  List<String> linkedNames(Set<String> types) {
    // A name is a name: two Tags with it (a duplicate a peer created, folded
    // afterwards) are one name on the page.
    final names = <String>{};
    for (final change in sorted) {
      final tagId = linkedTagId(change);
      if (tagId == null || change.tombstone != null) continue;
      final tag = tagsById[tagId];
      if (tag != null && types.contains(tag.fields['type']?.value)) {
        final name = tag.fields['name']?.value;
        if (name is String) names.add(name);
      }
    }
    return names.toList()..sort();
  }

  switch (key.kind) {
    case VaultPageKind.outcome:
      final title = rootValue('title');
      if (title is String) frontmatter['title'] = title;
      final intent = rootValue('intent');
      if (intent is String && intent.isNotEmpty) frontmatter['intent'] = intent;
      final due = rootValue('due_date');
      if (due is String) frontmatter['due'] = due;
      final areas = linkedNames({'area'});
      if (areas.isNotEmpty) frontmatter['area'] = areas.first;
      final labels = linkedNames(_labelTypes);
      if (labels.isNotEmpty) frontmatter['labels'] = labels;
      // Shown, never read back: a hand edit of the line is put back.
      final projectId = rootValue('project_id');
      for (final change in _liveProjects(sorted)) {
        if (change.entityId != projectId) continue;
        frontmatter['project'] = _oneLine(change.fields['name']!.value! as String);
      }
      final startsAfter = startsAfterIds(key.entityId, sorted);
      if (startsAfter.isNotEmpty) frontmatter[startsAfterKey] = startsAfter;
      final rootChange = root.isEmpty ? null : root.first;
      if (rootChange?.tombstone != null) {
        frontmatter['deleted'] = encodeInstant(DateTime.fromMillisecondsSinceEpoch(
            rootChange!.tombstone!.wallMs,
            isUtc: true))!;
      }
      final notesValue = rootValue('notes');
      notes = notesValue is String && notesValue.isNotEmpty ? '$notesValue\n' : '';
      checklist.addAll(_outcomeChecklist(sorted));
    case VaultPageKind.session:
      final started = rootValue('started_at');
      if (started is String) frontmatter['started'] = started;
      final ended = rootValue('ended_at');
      if (ended is String) frontmatter['ended'] = ended;
      // The Plan, as links to Outcome pages. Read only.
      final plan = sorted
          .where((change) =>
              change.collection == focusSessionTasksCollection &&
              change.tombstone == null)
          .toList()
        ..sort((a, b) {
          final byPosition = ((a.fields['position']?.value as int?) ?? 0)
              .compareTo((b.fields['position']?.value as int?) ?? 0);
          return byPosition != 0 ? byPosition : a.entityId.compareTo(b.entityId);
        });
      final stemByOutcome = {
        for (final change in sorted)
          if (change.collection == vaultOutcomePageNamesCollection &&
              change.tombstone == null &&
              isUsableOutcomePageStem(change.fields['file_stem']?.value))
            change.entityId: change.fields['file_stem']!.value! as String,
      };
      for (final row in plan) {
        final taskId = row.fields['task_id']?.value;
        if (taskId is! String) continue;
        // Without a usable record the Outcome is named, not linked: a link to
        // a page that may not exist would dangle.
        final stem = stemByOutcome[taskId];
        checklist.add(ChecklistLine(
            done: false, text: stem == null ? taskId : '[[Outcomes/$stem]]'));
      }
    case VaultPageKind.capture:
      final title = rootValue('title');
      if (title is String) frontmatter['title'] = title;
      final clarified = rootValue('clarified_at');
      if (clarified is String) frontmatter['clarified_at'] = clarified;
      final areas = linkedNames({'area'});
      if (areas.isNotEmpty) frontmatter['area'] = areas.first;
      final labels = linkedNames(_labelTypes);
      if (labels.isNotEmpty) frontmatter['labels'] = labels;
      final body = rootValue('notes');
      notes = body is String && body.isNotEmpty ? '$body\n' : '';
    case VaultPageKind.appOwned:
      // Nothing here is shown: every value travels in the block.
      notes = 'Jeeves keeps this page so a new install can bring your data '
          'back. Edits here are not read.\n';
      final projects = [
        for (final change in _liveProjects(sorted))
          (
            name: _oneLine(change.fields['name']!.value! as String),
            id: change.entityId,
          ),
      ]..sort((a, b) {
          final byName = a.name.compareTo(b.name);
          return byName != 0 ? byName : a.id.compareTo(b.id);
        });
      if (projects.isNotEmpty) {
        notes += '\n${projects.map((p) => '- ${p.name}\n').join()}';
      }
  }

  return PageModel(
    frontmatter: frontmatter,
    notes: notes,
    checklist: checklist,
    block: _blockOf(key, sorted),
    startsAfterTitles: {
      for (final entry in titles.entries) entry.key: _oneLine(entry.value),
    },
  );
}

/// What [outcomeId] starts after, by the live links in [changes], in the order
/// they were made.
List<String> startsAfterIds(String outcomeId, List<Change> changes) {
  final links = <({String linkedAt, String id, String earlier})>[
    for (final change in changes)
      if (change.collection == outcomeStartsAfterCollection &&
          change.tombstone == null &&
          change.fields['outcome_id']?.value == outcomeId)
        if (change.fields['starts_after_outcome_id']?.value
            case final String earlier)
          (
            linkedAt:
                change.fields['linked_at']?.value?.toString() ?? '',
            id: change.entityId,
            earlier: earlier,
          ),
  ]..sort((a, b) {
      final byTime = a.linkedAt.compareTo(b.linkedAt);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
  return [for (final link in links) link.earlier];
}

/// The Projects among [changes] that are not deleted and have a name.
Iterable<Change> _liveProjects(List<Change> changes) => changes.where((change) =>
    change.collection == projectsCollection &&
    change.tombstone == null &&
    change.fields['name']?.value is String);

/// A name with its line breaks removed, so it stays on its own line.
String _oneLine(String name) =>
    name.replaceAll(RegExp(r'[\r\n\u2028\u2029]+'), ' ');

/// Live Actions as checklist lines: the current one, then planned by position,
/// then done. Superseded Actions have no line and travel in the block.
List<ChecklistLine> _outcomeChecklist(List<Change> sorted) {
  final actions = sorted
      .where((change) =>
          change.collection == actionsCollection && change.tombstone == null)
      .toList();
  int rank(Change action) => switch (action.fields['role']?.value) {
        'current' => 0,
        'planned' => 1,
        'done' => 2,
        _ => 3,
      };
  actions.sort((a, b) {
    final byRank = rank(a).compareTo(rank(b));
    if (byRank != 0) return byRank;
    final byPosition = ((a.fields['position']?.value as int?) ?? 0)
        .compareTo((b.fields['position']?.value as int?) ?? 0);
    return byPosition != 0 ? byPosition : a.entityId.compareTo(b.entityId);
  });
  return [
    for (final action in actions)
      if (rank(action) < 3 && action.fields['text']?.value is String)
        ChecklistLine(
          done: action.fields['role']?.value == 'done',
          text: action.fields['text']!.value! as String,
        ),
  ];
}

List<BlockEntry> _blockOf(VaultPageKey key, List<Change> entities) {
  final entries = <BlockEntry>[];
  for (final change in entities) {
    final shown = change.entityId == key.entityId ||
            change.collection == actionsCollection
        ? _shownFields[change.collection] ?? const <String>{}
        : const <String>{};
    for (final field in change.fields.entries) {
      final isShown = shown.contains(field.key);
      entries.add(BlockEntry(
        collection: change.collection,
        entityId: change.entityId,
        field: field.key,
        hlc: field.value.hlc,
        digest: digestOf(field.value.value),
        hasCarriedValue: !isShown,
        carriedValue: isShown ? null : field.value.value,
      ));
    }
    final tombstone = change.tombstone;
    if (tombstone != null) {
      entries.add(BlockEntry(
        collection: change.collection,
        entityId: change.entityId,
        field: BlockEntry.tombstoneField,
        hlc: tombstone,
        digest: digestOf(null),
      ));
    }
  }
  return entries;
}
