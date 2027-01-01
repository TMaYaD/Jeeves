/// Domain-level convergence *decisions*, taken after a projection batch commits.
///
/// [DomainProjector] materialises reduced state and authors nothing, which is what
/// makes it order-independent for free. But some convergence rules are decisions
/// rather than materialisations — which of two same-`(name, type)` Tag entities
/// survives, and where a junction pointing at a tombstoned one should go — and a
/// decision only one device took is not convergence. So these passes author real
/// ops, which means they cannot run inside the projector's un-captured
/// transaction. They run after it.
///
/// **Four passes, four independent detection queries** (ADR-0043):
///
/// 1. **Retype** — give the retired `'label'` Tag type the one value Labels
///    have now ([TagDao.retypeRetiredLabelTags]).
/// 2. **Fold** — collapse each duplicate `(name, type)` group onto `MIN(id)`
///    ([TagDao.foldDuplicateTags]).
/// 3. **Rehome** — repoint junction rows whose `tag_id` has no row in `tags` at
///    all.
/// 4. **One exclusive link** — when an Outcome holds links to more than one
///    Folder or Sublist ([resolveMultipleExclusiveLinks]), keep the most
///    recently asserted and unassign the rest.
///
/// **The retype runs before the fold, and the order is load-bearing.** A Tag
/// the sync cutover minted as `'label'` and a Label the user made as
/// `'context'` are two different `(name, type)` pairs, so the fold cannot see
/// them as one group. The retype turns the first into the second, and only then
/// has the fold a duplicate group to collapse — and the fold is what merges the
/// two Labels onto one row without losing a link. The other order would leave
/// the pair standing until a later reconcile.
///
/// The rehome pass is not a tidy-up of the fold; it recovers a state the fold
/// cannot see. With `X < Y < Z`: device A folds `Z→Y` and asserts its junction on Y, then
/// goes offline before pushing. B and C, never having seen that, fold `Y→X`. When
/// A's ops finally arrive, the junction on Y is live under a *greater* HLC than the
/// tombstone of Y — and the group is now `COUNT = 1`, so no duplicate-based
/// trigger will ever look at it again. That is a silently-lost Tag assignment, not
/// a loud failure. The rehome pass's condition — "a junction references a tag that
/// is not there" — is **durable**: it survives the `COUNT = 1` state and re-fires
/// on every subsequent reconcile until tag state has converged, at which point it
/// finds nothing.
///
/// The rehome pass finds the survivor in the merge record on the dead Tag's
/// tombstone, and falls back to the dead Tag's last `(name, type)` when there is
/// none. A junction for which neither names a live Tag is **left alone**: that is the ordinary dangling
/// reference the projector deliberately tolerates, and inventing a delete for it
/// would destroy data to tidy a read model.
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import '../database/daos/tag_dao.dart' show LinkClock, todoTagIdFor;
import '../database/gtd_database.dart';
import 'collection_codecs.dart';
import 'domain_projector.dart';
import 'host/change.dart';
import 'host/merge_state.dart';
import 'hlc.dart';

class DomainReconciler {
  DomainReconciler({required this.registry, required this.domain});

  /// Reduced state, read for two things: the last-asserted `(name, type)` of a
  /// Tag entity whose row is gone (recoverable nowhere else; without it
  /// duplicates stay on screen for ever), and the clock of each `todo_tags` link
  /// (to pick the most recently assigned Folder link as the survivor). It is a
  /// deliberately widened seam (a domain repair reading the sync substrate),
  /// reviewed as such rather than absorbed as a detail.
  final CollectionRegistry registry;

  final GtdDatabase domain;

  /// Run the convergence passes, if anything in [collections] could have created
  /// work for them.
  ///
  /// [collections] is the set [DomainProjector.project] returns — the collection
  /// groups whose rows actually changed.
  ///
  /// ## Never call this from [DomainProjector.project]
  ///
  /// The ops these passes author emit through `GtdDatabase.capturing` →
  /// `commitScope` → the capture seam → `SyncClient.capture` → `project`
  /// (`domain_op_capture.dart`), so a reconcile inside `project` re-enters itself.
  /// It is driven from the two *batch tails* instead. All four `project` call
  /// sites, and the verdict for each:
  ///
  /// | Call site | Reconcile? | Why |
  /// |---|---|---|
  /// | `sync_client.dart` — author path (`capture`) | **No** | The authoring device's own write went through [TagDao.findOrCreateTag], which cannot mint a local duplicate, so there is nothing to fold. And this is the recursion site. |
  /// | `sync_client.dart` — compaction (`captureCompaction`) | **No** | A compaction snapshot's self-apply is a provable no-op and refuses if it ever is not, so it changes no domain row and can create no duplicate. |
  /// | `sync_client.dart` — pull tail | **Yes** | The route by which a peer's Tag entity first reaches the domain store. |
  /// | `domain_rebuild.dart` — replay tail | **Yes** | The other such route, and the one that repairs a device rebuilt from its own log. |
  ///
  /// Both "yes" sites are outside any transaction, so the passes' own
  /// `GtdDatabase.capturing` scopes open cleanly and the projector's "authors
  /// nothing" invariant is untouched: the projector materialises, this decides.
  ///
  /// [force] runs the passes whatever [collections] says. The gate answers "could
  /// *this batch* have created work?", which is the wrong question after an
  /// attempt that threw: the work is already outstanding, and the batch that
  /// created it has long since gone by. Its one caller is the pull tail's retry
  /// (`SyncClient._reconcileProjected`).
  Future<void> reconcile(Set<String> collections, {bool force = false}) async {
    if (!force &&
        !collections.contains(tagsCollection) &&
        !collections.contains(todoTagsCollection) &&
        !collections.contains(captureTagsCollection)) {
      return;
    }
    await domain.tagDao.retypeRetiredLabelTags();
    await domain.tagDao.foldDuplicateTags();
    await rehomeDanglingTagLinks();
    await resolveMultipleExclusiveLinks();
  }

  /// Leave each Outcome with one Folder and one Sublist.
  ///
  /// The two exclusive link types, resolved by the same rule: an Outcome holds
  /// at most one of each, and the two passes are independent — a Folder and a
  /// Sublist are different types, so neither displaces the other.
  Future<void> resolveMultipleExclusiveLinks() async {
    await resolveMultipleExclusiveLinksOfType(folderTagType);
    await resolveMultipleExclusiveLinksOfType('sublist');
  }

  /// Leave each Outcome with one Folder: the link with the greatest clock wins
  /// (ties go to the smaller tag id), and every other link is unassigned through
  /// [TagDao.unassignTag] so the tombstone travels to peers.
  Future<void> resolveMultipleFolders() =>
      resolveMultipleExclusiveLinksOfType(folderTagType);

  /// Leave each Outcome with one link of the exclusive [type]: the link with
  /// the greatest clock wins (ties go to the smaller tag id), and every other
  /// link is unassigned through [TagDao.unassignTag] so the tombstone travels
  /// to peers.
  ///
  /// Each link is its own sync entity, so two devices assigning different Folders
  /// author entities last-write-wins never compares; the writer's single-Folder
  /// rule can only remove links its own device can see. The winner is not
  /// re-asserted: that would stamp it "now" and beat a genuinely later assignment
  /// from a device still offline. An Outcome with a link that has no clock at all
  /// — neither on record nor in the outbox — is left alone and retried when the
  /// host drains a local write that changes a link, or finishes seeding merge
  /// state.
  ///
  /// **A removal is re-asserted at the clock of the link it removes.** A
  /// removal stamped with the repairing device's own clock would say "nothing
  /// happened after this" as well as "this link is gone", and would bury an
  /// assignment another device made later but had not delivered yet. Re-asserted
  /// at the removed link's own clock, it says only "this link is gone": an
  /// assignment made after that link beats it, so the Devices converge on the
  /// link assigned last.
  ///
  /// **A link's clock is its newest assignment, wherever that assignment
  /// is.** A local assignment is staged in the outbox and reaches merge state
  /// only when the host drains it, so the reduced state cannot see it. The
  /// repair reads the outbox as well: ranking a link by an older clock than the
  /// assignment still in the outbox would remove it at that older clock, and
  /// the assignment would then overtake the removal and bring the link back —
  /// two links on one Outcome, with an empty outbox and nothing left to
  /// repair it.
  ///
  /// **The ranking is re-read before each removal.** The clocks are read
  /// outside the transaction that removes the links, so a local assignment can
  /// land in between; a link whose clock has moved since the ranking is not
  /// the link the ranking spoke about, and removing it would throw away a
  /// newer assignment. The Outcome's links are read again in the same
  /// transaction: a local assignment changes them, and a ranking made of links
  /// the Outcome no longer holds must not remove anything.
  Future<void> resolveMultipleExclusiveLinksOfType(String type) async {
    final contested =
        await domain.tagDao.outcomesWithMultipleLinksOfType(type);
    if (contested.isEmpty) return;

    final linksView = registry.register(todoTagsCollection);
    final outbox = await _outboxLinkClocks();
    for (final entry in contested.entries) {
      final todoId = entry.key;
      final clocks = <String, LinkClock>{};
      for (final tagId in entry.value) {
        final clock = await _linkClock(linksView, todoId, tagId, outbox);
        if (clock != null) clocks[tagId] = clock;
      }
      if (clocks.length != entry.value.length) continue;

      int compare(String x, String y) {
        final byClock = clocks[x]!.chosen.compareTo(clocks[y]!.chosen);
        // Greater clock wins; on an exact tie the smaller tag id does.
        return byClock != 0 ? byClock : y.compareTo(x);
      }

      final ranked = [...entry.value]..sort(compare);
      final winner = ranked.last;
      await domain.capturing(() async {
        // The links are read again here, in the transaction that removes them:
        // a local assignment that landed since the ranking has changed them,
        // and this ranking is no longer about the Outcome's links.
        final held = (await domain.tagDao.tagIdsOfTypeForOutcome(todoId, type))
            .toSet();
        final rankedLinks = entry.value.toSet();
        if (held.length != rankedLinks.length ||
            !held.containsAll(rankedLinks)) {
          return;
        }
        // The outbox is read again here, in the transaction that removes the
        // links: a local assignment can land between the ranking and the
        // removal, and it is the newest clock of the link it names.
        final currentOutbox = await _outboxLinkClocks();
        for (final tagId in entry.value) {
          if (tagId == winner) continue;
          // The clock is read again here, in the transaction that removes the
          // link: a link whose clock has moved since the ranking is not the
          // link the ranking spoke about, and removing it would throw away a
          // newer assignment.
          final observed = clocks[tagId]!;
          final current =
              await _linkClock(linksView, todoId, tagId, currentOutbox);
          if (current == null || current != observed) continue;
          // The removal names the clock of the link it removes, so a later
          // assignment of that link — made elsewhere, while this repair was in
          // flight — beats the removal rather than being buried by it.
          await domain.tagDao
              .unassignTag(todoId, tagId, reassertAt: current.stored);
        }
        domain.notifyTodosViewWrite(includeTodoTags: true);
      });
    }
  }

  /// The clocks of a link's newest assignment.
  ///
  /// The greatest clock on record for it, and the clock of an assignment of it
  /// that is still in the outbox — a local write the drain has not merged yet,
  /// which the reduced state cannot see. The link's own clock is the newer of
  /// the two: it is the assignment the removal has to speak about.
  Future<LinkClock?> _linkClock(
    CollectionView linksView,
    String todoId,
    String tagId,
    Map<String, LinkClock> outbox,
  ) async {
    final entityId = todoTagIdFor(todoId, tagId);
    final recorded = await linksView.readLatestClock(entityId);
    final pending = outbox[entityId];
    if (recorded == null) return pending;
    final clock = Hlc(recorded.wallMs, recorded.counter, recorded.memberIdHex);
    if (pending != null && pending.stored > clock) return pending;
    final choice = await linksView.readFieldAtClock(
      entityId,
      tagLinkChoiceField,
      wallMs: clock.wallMs,
      counter: clock.counter,
      memberIdHex: clock.memberIdHex,
    );
    return _clocksOfLink(clock, choice);
  }

  static LinkClock _clocksOfLink(Hlc stored, Object? choice) => (
        stored: stored,
        chosen: switch (choice) {
          [final int counter, final String memberIdHex]
              when memberIdHexPattern.hasMatch(memberIdHex) =>
            Hlc(stored.wallMs, counter, memberIdHex),
          _ => stored,
        },
      );

  /// The clock of the newest assignment of each link that is still in the
  /// outbox, keyed by the link's sync entity id.
  ///
  /// A local assignment is staged in `pending_changes` and reaches merge state
  /// only when the host drains it. Until then the reduced state cannot see it,
  /// so the repair reads it here: a link ranked by an older clock than the
  /// assignment still in the outbox would be removed at that older clock, and
  /// the assignment would then overtake the removal and bring the link back.
  ///
  /// Only an assignment counts. A change that removes a link says the link is
  /// gone, not that it was filed then, and its clock is the clock of the
  /// removal.
  Future<Map<String, LinkClock>> _outboxLinkClocks() async {
    final rows = await domain
        .customSelect('SELECT change_json FROM pending_changes')
        .get();
    final clocks = <String, LinkClock>{};
    for (final row in rows) {
      final Change change;
      try {
        change = Change.fromJson(
          (jsonDecode(row.read<String>('change_json')) as Map)
              .cast<String, Object?>(),
        );
      } on Object {
        // An unreadable row names no clock. The drain drops it.
        continue;
      }
      if (change.collection != todoTagsCollection) continue;
      Hlc? newest;
      for (final field in change.fields.values) {
        if (newest == null || field.hlc > newest) newest = field.hlc;
      }
      if (newest == null) continue;
      final known = clocks[change.entityId];
      if (known != null && !(newest > known.stored)) continue;
      final choice = change.fields[tagLinkChoiceField];
      clocks[change.entityId] = _clocksOfLink(
        newest,
        choice?.hlc == newest ? choice?.value : null,
      );
    }
    return clocks;
  }

  /// Repoint every junction row whose `tag_id` has no row in `tags`.
  ///
  /// The durable-condition pass. For each absent `tag_id`, [_survivorOf] names
  /// the live Tag that took its links: the merge record first, the last-asserted
  /// `(name, type)` otherwise.
  ///
  /// The repair goes through the DAO so it **travels as ops**: a peer holding the
  /// same stranded junction has to converge too, not merely this device.
  Future<void> rehomeDanglingTagLinks() async {
    final dangling = await domain.customSelect(
      'SELECT DISTINCT tag_id FROM ('
      '  SELECT tag_id FROM todo_tags'
      '  UNION ALL'
      '  SELECT tag_id FROM capture_tags'
      '  UNION ALL'
      '  SELECT tag_id FROM habit_tags'
      ') WHERE tag_id NOT IN (SELECT id FROM tags)',
      readsFrom: {
        domain.todoTags,
        domain.captureTags,
        domain.habitTags,
        domain.tags,
      },
    ).get();
    if (dangling.isEmpty) return;

    final tagsView = registry.register(tagsCollection);
    for (final row in dangling) {
      final deadTagId = row.read<String>('tag_id');
      final survivorId = await _survivorOf(tagsView, deadTagId);
      if (survivorId == null) continue;

      await domain.capturing(() async {
        await domain.tagDao.repointTagReferences(
          from: deadTagId,
          to: survivorId,
          linkClocks: await _exclusiveLinkClocks(deadTagId, survivorId),
        );
      });
    }
  }

  /// Where the survivor is a Folder or Sublist, when each Outcome's link to
  /// [deadTagId] was chosen.
  ///
  /// The greatest clock wins the exclusive pass, so a moved link stamped "now"
  /// would displace a Folder or Sublist the user chose after it, including one
  /// another Device has not delivered yet. A link with no clock is left out and
  /// moves as of now.
  Future<Map<String, LinkClock>> _exclusiveLinkClocks(
    String deadTagId,
    String survivorId,
  ) async {
    final links = await domain.customSelect(
      'SELECT dead.todo_id AS todo_id FROM todo_tags dead '
      'JOIN tags survivor ON survivor.id = ? '
      "AND survivor.type IN ('project', 'sublist') "
      'WHERE dead.tag_id = ?',
      variables: [Variable<String>(survivorId), Variable<String>(deadTagId)],
      readsFrom: {domain.todoTags, domain.tags},
    ).get();
    if (links.isEmpty) return const {};

    final linksView = registry.register(todoTagsCollection);
    final outbox = await _outboxLinkClocks();
    final clocks = <String, LinkClock>{};
    for (final row in links) {
      final todoId = row.read<String>('todo_id');
      final clock = await _linkClock(linksView, todoId, deadTagId, outbox);
      if (clock != null) clocks[todoId] = clock;
    }
    return clocks;
  }

  /// The live Tag that took the links of [deadTagId], or null when there is
  /// nowhere honest to point.
  ///
  /// A merged or folded Tag's tombstone names its survivor
  /// ([tagMergedIntoField]), and that record is followed through later merges.
  /// Where a dead Tag has no record, its last-asserted `(name, type)` comes from
  /// reduced state via [CollectionView.readEntityIncludingHidden] — the only
  /// record of the pair once the row is gone. The live tag for that pair is
  /// `MIN(id)`, which is the survivor the fold picks, so the two passes cannot
  /// fight.
  Future<String?> _survivorOf(
    CollectionView tagsView,
    String deadTagId,
  ) async {
    final visited = <String>{};
    var tagId = deadTagId;
    while (visited.add(tagId)) {
      final mergedInto = await tagsView.readFieldWrittenByDeletion(
        tagId,
        tagMergedIntoField,
      );
      if (mergedInto is! String) return _liveTagWithPairOf(tagsView, tagId);
      final survivor = await domain.customSelect(
        'SELECT id FROM tags WHERE id = ?',
        variables: [Variable<String>(mergedInto)],
        readsFrom: {domain.tags},
      ).getSingleOrNull();
      if (survivor != null) return mergedInto;
      tagId = mergedInto;
    }
    // Two devices merged the same pair in opposite directions.
    return null;
  }

  /// The live Tag holding the last-asserted `(name, type)` of [deadTagId].
  Future<String?> _liveTagWithPairOf(
    CollectionView tagsView,
    String deadTagId,
  ) async {
    final lastAsserted = await tagsView.readEntityIncludingHidden(deadTagId);
    final name = lastAsserted['name'];
    final type = lastAsserted['type'];
    // Unrecoverable: nothing on record carries the pair, which is the state a
    // rebuild from a pruned log leaves. Left as the dangling reference it is.
    if (name is! String || type is! String) return null;
    // A folded duplicate keeps the type it had when it was tombstoned, which
    // may be the retired one; its live survivor holds the Label value.
    final survivorType = type == retiredLabelTagType ? labelTagType : type;

    final live = await domain.customSelect(
      'SELECT id FROM tags WHERE name = ? AND type = ? ORDER BY id LIMIT 1',
      variables: [Variable<String>(name), Variable<String>(survivorType)],
      readsFrom: {domain.tags},
    ).getSingleOrNull();
    // No live tag holds the pair — the user deleted it outright, or it has not
    // arrived yet. Either way there is nowhere honest to point.
    return live?.read<String>('id');
  }
}
