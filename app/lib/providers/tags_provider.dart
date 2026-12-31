import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/tag_dao.dart' show TagWithCount, sublistTagType;
import '../database/gtd_database.dart';
import '../models/sublist_choice.dart' show kSublistOrderPrefKey;
import 'synced_preferences_provider.dart';
import 'tag_filter_provider.dart';
import 'auth_provider.dart';
import 'database_provider.dart';

export '../database/daos/tag_dao.dart' show TagWithCount;
export '../models/sublist_choice.dart' show kSublistOrderPrefKey;

/// Stream of all project tags.
final projectTagsProvider = StreamProvider<List<Tag>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.tagDao.watchByType(folderTagType);
});

/// Stream of all context tags.
final contextTagsProvider = StreamProvider<List<Tag>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.tagDao.watchByType('context');
});

/// Stream of the tags of one [type] (`area`, `context`, `project`, …).
///
/// The single-choice tag picker reads the rows of the type it was given.
final tagsByTypeProvider =
    StreamProvider.family<List<Tag>, String>((ref, type) {
  final db = ref.watch(databaseProvider);
  return db.tagDao.watchByType(type);
});

/// Stream of all person tags.
final personTagsProvider = StreamProvider<List<Tag>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.tagDao.watchPersonTags();
});

/// Stream of context tags paired with their active-task counts.
final contextTagsWithCountProvider = StreamProvider<List<TagWithCount>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.tagDao.watchTagsWithActiveCount('context');
});

/// Tags of one [type] (`context`, `project` or `person`) with their
/// active-Outcome counts — the rows of the management list screen.
final tagsWithCountByTypeProvider =
    StreamProvider.family<List<TagWithCount>, String>((ref, type) {
  final db = ref.watch(databaseProvider);
  return db.tagDao.watchTagsWithActiveCount(type);
});

/// The Sublists, in the order the user put them in.
///
/// The order is one synced preference, [kSublistOrderPrefKey]: a JSON list of
/// Tag ids. Ids with no live Sublist are ignored — the Sublist was deleted, or
/// folded away — and a Sublist the order does not mention follows in name
/// order, so a new Sublist appears at the end without a write.
final orderedSublistsProvider = Provider<List<Tag>>((ref) {
  final sublists =
      ref.watch(tagsByTypeProvider(sublistTagType)).value ?? const <Tag>[];
  final storedOrder = ref
      .watch(syncedPreferencesProvider)
      .value
      ?.get<List<Object?>>(kSublistOrderPrefKey);
  return orderSublists(sublists, storedOrder);
});

/// The Sublists, in the order the user put them in, read once.
///
/// [orderedSublistsProvider] is what the screens watch: it holds a query open
/// and rebuilds when a Sublist changes. The chooser cannot use it — it opens
/// on a tap, on a bar that holds no query open, and a stream read at the tap
/// would arrive too late to open the chooser at all. So this reads the
/// Sublists and the stored order in one go, and leaves nothing running.
Future<List<Tag>> readOrderedSublists(WidgetRef ref) => readOrderedSublistsFrom(
      ref.read(databaseProvider),
      ref.read(currentUserIdProvider),
    );

/// [readOrderedSublists] for a caller that resolved the database and the user
/// id at its tap, because it may unmount before the read ends.
Future<List<Tag>> readOrderedSublistsFrom(
  GtdDatabase database,
  String userId,
) async {
  final sublists = await database.tagDao.tagsByType(sublistTagType);
  final stored = await database.userPreferencesDao.get(
    userId,
    kSublistOrderPrefKey,
  );
  return orderSublists(sublists, _decodeSublistOrder(stored));
}

/// The stored Sublist order, read from the raw preference value.
///
/// The preference holds a JSON list of Tag ids. A value that is not a list is
/// no order at all, and the Sublists fall back to name order.
List<Object?>? _decodeSublistOrder(String? raw) {
  if (raw == null) return null;
  try {
    final decoded = jsonDecode(raw);
    return decoded is List ? decoded.cast<Object?>() : null;
  } on FormatException {
    return null;
  }
}

/// The Sublists in the order the user put them in.
///
/// [storedOrder] is the [kSublistOrderPrefKey] preference: a JSON list of Tag
/// ids. The ids that name a live Sublist come first, in the stored order; the
/// Sublists the order does not mention follow, by name.
List<Tag> orderSublists(List<Tag> sublists, List<Object?>? storedOrder) {
  final byId = {for (final sublist in sublists) sublist.id: sublist};
  final ordered = <Tag>[];
  final placed = <String>{};
  for (final id in storedOrder ?? const <Object?>[]) {
    if (id is! String) continue;
    final sublist = byId[id];
    if (sublist == null || !placed.add(id)) continue;
    ordered.add(sublist);
  }
  final rest = sublists.where((sublist) => !placed.contains(sublist.id)).toList()
    ..sort((a, b) {
      final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return byName != 0 ? byName : a.id.compareTo(b.id);
    });
  return [...ordered, ...rest];
}

/// Exposes tag mutation operations.
final tagNotifierProvider = Provider<TagNotifier>((ref) => TagNotifier(ref));

class TagNotifier {
  TagNotifier(this._ref);

  final Ref _ref;

  Future<Tag> createTag(String name, String type) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.length > 100) {
      throw ArgumentError.value(
        name,
        'name',
        'Name must be between 1 and 100 characters.',
      );
    }

    final db = _ref.read(databaseProvider);
    final userId = _ref.read(currentUserIdProvider);
    final id = await db.tagDao.findOrCreateTag(trimmed, type, userId);
    // Read back so callers receive the canonical row (color, user_id) when
    // findOrCreateTag reused a pre-existing tag instead of minting a new one.
    return (db.select(db.tags)..where((t) => t.id.equals(id))).getSingle();
  }

  /// Rename an existing tag.
  Future<void> rename(String tagId, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty || trimmed.length > 100) {
      throw ArgumentError.value(
        newName,
        'newName',
        'Name must be between 1 and 100 characters.',
      );
    }
    final db = _ref.read(databaseProvider);
    await db.tagDao.rename(tagId, trimmed);
  }

  /// Rename without ever merging: returns the same-kind entry already holding
  /// [newName] (nothing written) so the caller can confirm a [merge], or null
  /// when the rename was written. The check and write are one transaction.
  Future<Tag?> renameUnlessTaken(String tagId, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty || trimmed.length > 100) {
      throw ArgumentError.value(
        newName,
        'newName',
        'Name must be between 1 and 100 characters.',
      );
    }
    final db = _ref.read(databaseProvider);
    return db.tagDao.renameUnlessTaken(tagId, trimmed);
  }

  /// Update the colour of a tag. Pass null to clear it.
  Future<void> updateColor(String tagId, String? color) {
    final db = _ref.read(databaseProvider);
    return db.tagDao.updateColor(tagId, color);
  }

  /// Merge [sourceTagId] into [targetTagId], reassigning all associations.
  ///
  /// If the merged-away tag was in the active tag filter it is swapped for the
  /// target, so list providers keep returning the user's intended results.
  Future<void> merge(String sourceTagId, String targetTagId) async {
    final db = _ref.read(databaseProvider);
    await db.tagDao.merge(sourceTagId, targetTagId);
    final filter = _ref.read(tagFilterProvider);
    if (filter.contains(sourceTagId)) {
      final notifier = _ref.read(tagFilterProvider.notifier);
      notifier.toggle(sourceTagId);
      if (!filter.contains(targetTagId)) notifier.toggle(targetTagId);
    }
  }

  /// Remove the Person [tagId].
  ///
  /// The Person stops being offered in the pickers and in Settings → Manage,
  /// and the open waits on them end. Their record stays: the done and trashed
  /// Outcomes that waited on them still name them, and adding the same name
  /// again brings them back (#1184).
  Future<void> remove(String tagId) async {
    final db = _ref.read(databaseProvider);
    await db.tagDao.removePerson(tagId);
    // The Person is no longer offered, so it leaves the active tag filter too.
    if (_ref.read(tagFilterProvider).contains(tagId)) {
      _ref.read(tagFilterProvider.notifier).toggle(tagId);
    }
  }

  /// Delete [tagId] from every Outcome and Capture that carried it; the
  /// Outcomes and Captures stay. Drops it from the active tag filter.
  Future<void> delete(String tagId) async {
    final db = _ref.read(databaseProvider);
    await db.tagDao.deleteTag(tagId);
    if (_ref.read(tagFilterProvider).contains(tagId)) {
      _ref.read(tagFilterProvider.notifier).toggle(tagId);
    }
  }

  /// Writes the order the user put the Sublists in.
  ///
  /// One synced preference, [kSublistOrderPrefKey]: a JSON list of Tag ids.
  /// The nav draws the Sublists in it, and so does the Someday/Maybe chooser.
  Future<void> setSublistOrder(List<String> sublistIds) async {
    await _ref
        .read(syncedPreferencesProvider.notifier)
        .set(kSublistOrderPrefKey, sublistIds);
  }
}

/// Folds the retired `'label'` Tag type into the one value Labels have, once per
/// launch. Eagerly watched from `main.dart`.
///
/// Reconciliation retypes the rows a peer sends, but a row this device holds
/// from an earlier sync cutover or an import never passes through a reconcile
/// tail, so it is retyped here and then folded into any same-name Label. Both
/// steps are idempotent and cheap — with nothing retired they write nothing and
/// author no op — so no completion marker is kept. Ordered after
/// [domainStoreRebuildProvider] so the post-upgrade re-projection cannot bring a
/// retired row back. A failure rethrows into the provider's error state.
final FutureProvider<int> labelTagTypeFoldProvider =
    FutureProvider<int>((ref) async {
  ref.keepAlive();
  await ref.read(domainStoreRebuildProvider.future);
  final db = ref.read(databaseProvider);
  try {
    final retyped = await db.tagDao.retypeRetiredLabelTags();
    // Always fold, not only after a retype: the retype commits first, so a fold
    // that threw would otherwise never be retried (the next launch sees no
    // retired row). It writes nothing when no duplicate group exists.
    await db.tagDao.foldDuplicateTags();
    return retyped;
  } on Object catch (error) {
    debugPrint('label tag type fold: failed — $error');
    rethrow;
  }
});
