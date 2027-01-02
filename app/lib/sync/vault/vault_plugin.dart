/// The vault plugin: sync through a folder of Markdown pages.
///
/// A **carrier only**. It turns a page into [Change]s and hands them to the host,
/// and writes the host's merged state back as a page. It never compares two
/// clocks and never chooses between two values — every value read from a page
/// goes to [SyncHost.applyRemote] and the host's merge decides. Its only
/// authorship is a clock for a hand edit, and the filename of an Outcome's
/// page (first written under, or renamed to by a person), both from
/// [SyncHost.mintClock].
///
/// Page text is `page_codec.dart`; which entity sits on which page is
/// `page_layout.dart`; the folder is a [VaultFolder].
library;

import 'dart:async';
import 'dart:math' show min;

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../../database/tables.dart';
import '../../models/intent.dart';
import '../../models/outcome_order.dart';
import '../collection_codecs.dart';
import '../hlc.dart';
import '../host/change.dart';
import '../host/sync_host.dart';
import '../ids.dart';
import '../sync_database.dart';
import 'page_codec.dart';
import 'page_layout.dart';
import 'page_tags.dart';
import 'vault_folder.dart';
import 'vault_health.dart';

class VaultPlugin implements SyncPlugin {
  VaultPlugin({
    required VaultFolder folder,
    required SyncDatabase sync,
    bool windowsFileNames = false,
  })  : _folder = folder,
        _sync = sync,
        _windowsFileNames = windowsFileNames;

  static const String pluginId = 'vault';

  final VaultFolder _folder;
  final SyncDatabase _sync;

  /// Whether the folder is on Windows, where a recorded page name the file
  /// system cannot hold counts as unusable: the page's present name is recorded
  /// in its place, and the other devices follow.
  final bool _windowsFileNames;
  late SyncHost _host;
  final StreamController<VaultHealth> _health = StreamController.broadcast();
  VaultHealth? _lastHealth;

  /// Pages in the folder the app could not read or parse, and left alone.
  int _unreadablePageCount = 0;

  /// Pages the last read pass could not take into the host, and left alone.
  /// Their content is in the folder and nowhere else: the host refused it.
  int _untakenPageCount = 0;

  /// Ids typed under `starts_after` that could not be links, since the last
  /// read pass began.
  int _refusedLinkCount = 0;

  /// The pages the last read pass could not take. A page is here while a copy
  /// of it still holds an edit the app does not have, so it is not written
  /// over: the folder keeps that edit until the host takes it.
  final Set<VaultPageKey> _untaken = {};

  /// The pages the last read pass could not read at all. A copy of such a
  /// page holds content the app cannot reach, so it is not written over
  /// either.
  final Set<VaultPageKey> _unreadable = {};

  /// The paths whose page is only a backup that the last read pass could not
  /// restore or take for a page. Nothing is written to them.
  final Set<String> _unrestoredPaths = {};

  /// The pages that owe a write-back: the app holds something the folder does
  /// not say yet.
  ///
  /// Kept apart from the base copies, which say what the folder last held: an
  /// import the vault made is not owed a delivery back to the vault, so
  /// nothing else would ask for the page again. A key is cleared when the page
  /// matches the merged state, or when the write succeeds.
  final Set<VaultPageKey> _pendingWriteBacks = {};

  /// The kinds whose folder could not be listed in the last read pass. Their
  /// pages are left alone until a later pass lists the folder.
  final Set<VaultPageKind> _unlistableKinds = {};

  /// Whether the folder could be reached in the last pass.
  bool _folderReachable = true;

  /// Entities on each page: `collection/entityId`. Built from the host's
  /// snapshot at start and grown by every delivery and every page read.
  final Map<VaultPageKey, Set<String>> _members = {};
  final Map<VaultPageKey, String> _paths = {};

  /// Outcome pages whose name record was minted, or changed by a page read,
  /// since the pages holding it were last asked for.
  final Set<VaultPageKey> _namedPages = {};

  /// The Outcome pages that show each Outcome's title under `starts_after`.
  /// That Outcome is not on those pages, so its title is not in their members.
  final Map<String, Set<VaultPageKey>> _titleShownOn = {};

  /// Outcomes whose title a page read may have changed, since the pages showing
  /// it were last asked for.
  final Set<String> _readTitles = {};
  Future<void> _tail = Future<void>.value();

  @override
  String get id => pluginId;

  @override
  Stream<VaultHealth> get health => _health.stream;

  /// Whether the folder could be reached: the last pass's answer on listen,
  /// then each change.
  Stream<bool> watchFolderReachable() => Stream<bool>.multi((listener) {
        // No await between the two, so no report can fall between them.
        final last = _lastHealth;
        if (last != null) listener.add(last.folderReachable);
        final changes = _health.stream
            .map((health) => health.folderReachable)
            .listen(listener.add);
        listener.onCancel = changes.cancel;
      }).distinct();

  @override
  Future<void> start(SyncHost host) async {
    _host = host;
    await _exclusive(_fullPass);
  }

  @override
  Future<void> stop() async {
    await _tail;
  }

  /// Read the folder again: what another device's syncer brought, and what a
  /// person typed. Called when the app comes to the foreground and on a timer.
  Future<void> rescan() => _exclusive(() async {
        final keys = await _scanAll();
        await _writeAll(keys);
        _reportSynced();
      });

  /// Forget this device's base copies. Called when the vault is turned off.
  Future<void> clearBases() =>
      _sync.customStatement('DELETE FROM vault_page_bases');

  @override
  Future<int> deliver(List<SequencedChange> changes) =>
      _exclusive(() async {
        final dirty = <VaultPageKey>{};
        for (final sequenced in changes) {
          final change = sequenced.change;
          final merged =
              await _host.mergedEntity(change.collection, change.entityId);
          final key = _register(merged);
          if (key != null) dirty.add(key);
          if (change.collection == tagsCollection ||
              change.collection == projectsCollection ||
              change.collection == vaultOutcomePageNamesCollection) {
            dirty.addAll(_pagesHolding('${change.collection}/${change.entityId}'));
          }
          if (change.collection == todosCollection) {
            dirty.addAll(_titleShownOn[change.entityId] ?? const {});
          }
        }
        // A page may have been renamed since the last scan. Writing at its
        // recorded path first would undo that, so the folder is read first.
        var scanned = const <VaultPageKey>{};
        for (final key in dirty) {
          if (await _leftItsName(key)) {
            scanned = await _scanAll();
            break;
          }
        }
        Object? failure;
        final queue = _outcomePagesFirst(dirty);
        final written = <VaultPageKey>{};
        for (var i = 0; i < queue.length; i++) {
          final key = queue[i];
          if (!written.add(key)) continue;
          try {
            await _writePage(key);
          } on Object catch (error) {
            // The page was not written, so the change stays owed: the delivery
            // fails and the host takes it again.
            debugPrint('vault: $key not written: $error');
            _pendingWriteBacks.add(key);
            failure ??= error;
          }
          _queueNamedPageHolders(queue, written);
        }
        if (scanned.isNotEmpty) await _writeAll(scanned);
        _reportSynced();
        if (failure != null) throw failure;
        return changes.isEmpty ? 0 : changes.last.sequence;
      });

  /// Whether an Outcome page the vault wrote at its recorded path is no longer
  /// there: the file is gone, or it is another entity's page now.
  Future<bool> _leftItsName(VaultPageKey key) async {
    if (key.kind != VaultPageKind.outcome) return false;
    final named = await _mergedPageStem(key.entityId);
    if (named == null) return false;
    final path = '${key.kind.folder}/$named.md';
    if (await _baseOf(path) == null) return false;
    try {
      final text = await _folder.read(path);
      if (text == null) return true;
      final id = parsePage(text).frontmatter['id'];
      return id is String && id != key.entityId;
    } on Object {
      // A file that cannot be read or parsed is left to the write.
      return false;
    }
  }

  /// Every page that holds the entity `collection/entityId` as a member.
  Iterable<VaultPageKey> _pagesHolding(String ref) => [
        for (final entry in _members.entries)
          if (entry.value.contains(ref)) entry.key,
      ];

  Future<T> _exclusive<T>(Future<T> Function() action) {
    final run = _tail.then((_) => action());
    _tail = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  void _reportSynced() {
    final report = VaultHealth(
      lastSyncedAt: DateTime.now().toUtc(),
      unreadablePageCount: _unreadablePageCount,
      untakenPageCount: _untakenPageCount,
      owedWriteBackCount: _pendingWriteBacks.length,
      folderReachable: _folderReachable,
      refusedLinkCount: _refusedLinkCount,
    );
    _lastHealth = report;
    _health.add(report);
  }

  // --- full pass -------------------------------------------------------------

  /// Every start: read what is in the folder, then write every page that is
  /// missing or differs from merged state. This is the first upload too.
  Future<void> _fullPass() async {
    // The links the app already holds come first: a link typed into a page is
    // checked against them, and a page that has not changed is not read.
    await for (final change in _host.snapshot()) {
      if (change.collection == outcomeStartsAfterCollection) _register(change);
    }
    final fromFolder = await _scanAll();
    final keys = <VaultPageKey>{...fromFolder};
    await for (final change in _host.snapshot()) {
      final key = _register(change);
      if (key != null) keys.add(key);
    }
    await _writeAll(keys);
    _reportSynced();
  }

  /// Write every page that is missing or differs from the merged state, and
  /// every page that owes a write-back.
  ///
  /// A page that cannot be written is remembered, and written on a later pass:
  /// an import the vault made is not owed a delivery back to the vault, so
  /// nothing else would ask for the page again.
  Future<void> _writeAll(Set<VaultPageKey> keys) async {
    final wanted = _outcomePagesFirst({...keys, ..._pendingWriteBacks});
    final written = <VaultPageKey>{};
    for (var i = 0; i < wanted.length; i++) {
      final key = wanted[i];
      if (!written.add(key)) continue;
      try {
        await _writePage(key);
      } on Object catch (error) {
        // One page that cannot be written does not stop the others.
        debugPrint('vault: $key not written: $error');
        _pendingWriteBacks.add(key);
      }
      _queueNamedPageHolders(wanted, written);
    }
  }

  /// Outcome pages first: writing one may name its page, and the sheets that
  /// plan it are then written once, with the link.
  List<VaultPageKey> _outcomePagesFirst(Set<VaultPageKey> keys) => [
        ...keys.where((key) => key.kind == VaultPageKind.outcome),
        ...keys.where((key) => key.kind != VaultPageKind.outcome),
      ];

  /// Every page that holds a name record in [_namedPages], which is emptied.
  List<VaultPageKey> _takeNamedPageHolders() {
    final holders = [
      for (final named in _namedPages)
        ..._pagesHolding('$vaultOutcomePageNamesCollection/${named.entityId}'),
    ];
    _namedPages.clear();
    for (final outcomeId in _readTitles) {
      holders.addAll(_titleShownOn[outcomeId] ?? const {});
    }
    _readTitles.clear();
    return holders;
  }

  /// Queue them in a write pass, again if the pass wrote them already.
  void _queueNamedPageHolders(
      List<VaultPageKey> queue, Set<VaultPageKey> written) {
    final holders = _takeNamedPageHolders();
    written.removeAll(holders);
    queue.addAll(holders);
  }

  VaultPageKey? _register(Change change) {
    final key = pageOwning(change);
    if (key == null) return null;
    final members = _members.putIfAbsent(key, () => <String>{});
    members.add('${change.collection}/${change.entityId}');
    members.addAll(linkedEntityRefs(change));
    _noteShownTitle(key, change);
    return key;
  }

  void _noteShownTitle(VaultPageKey key, Change change) {
    if (change.collection != outcomeStartsAfterCollection) return;
    final earlier = change.fields['starts_after_outcome_id']?.value;
    if (earlier is String) (_titleShownOn[earlier] ??= {}).add(key);
  }

  // --- reading the folder ----------------------------------------------------

  /// Read every page, apply what is news, and return the pages touched.
  Future<Set<VaultPageKey>> _scanAll() async {
    final touched = <VaultPageKey>{};
    _unreadablePageCount = 0;
    _untakenPageCount = 0;
    _refusedLinkCount = 0;
    _untaken.clear();
    _unreadable.clear();
    _unrestoredPaths.clear();
    _unlistableKinds.clear();
    _folderReachable = true;
    for (final kind in VaultPageKind.values) {
      final byId = <String, List<({String path, String text, PageModel page})>>{};
      final List<String> paths;
      var onlyBackedUp = const <String>[];
      try {
        final folder = _folder;
        if (folder is VaultPageBackups) {
          final listing = await (folder as VaultPageBackups)
              .listPagesAndBackups(kind.folder);
          paths = [...listing.pages];
          onlyBackedUp = listing.onlyBackedUp;
        } else {
          paths = [...await folder.listMarkdownFiles(kind.folder)];
        }
      } on Object catch (error) {
        // A folder that cannot be listed is reported and left alone: the other
        // folders are still read, and nothing is written over.
        _folderReachable = false;
        _unlistableKinds.add(kind);
        debugPrint('vault: ${kind.folder} not listed: $error');
        continue;
      }
      // Files that could be anything: one of them may be the page that belongs
      // at its path.
      final unidentified = <String>{};
      Future<void> readPage(String path) async {
        String? text;
        try {
          // The cheap read is enough for a page that still says what this
          // device last saw. Anything else is read again from the folder as it
          // is now: a page that was moved and then edited is not taken.
          text = await _folder.read(path, allowRememberedId: true);
          if (text != null && text != await _baseOf(path)) {
            text = await _folder.read(path);
          }
        } on Object catch (error) {
          // A file that cannot be read is left alone: the rest of the folder
          // is still read. It is counted, so the failure is reported.
          _unreadablePageCount++;
          debugPrint('vault: $path not read: $error');
          unidentified.add(path);
          return;
        }
        if (text == null) {
          unidentified.add(path);
          return;
        }
        final PageModel page;
        try {
          page = parsePage(text);
        } on PageParseException catch (error) {
          // A page that does not parse is never written over. It is counted,
          // so a page the app cannot read is reported rather than silent.
          _unreadablePageCount++;
          debugPrint('vault: $path left alone: ${error.message}');
          unidentified.add(path);
          return;
        }
        final pageId = page.frontmatter['id'];
        if (pageId is! String) return; // not a Jeeves page
        (byId[pageId] ??= []).add((path: path, text: text, page: page));
      }

      for (final path in paths) {
        await readPage(path);
      }
      // Read from the base copies once, and only if a backup needs them.
      Set<String>? basePageIds;
      Future<bool> isTaken(String id) async =>
          byId.containsKey(id) ||
          (basePageIds ??= await _pageIdsOfBases(kind)).contains(id);
      for (final path in onlyBackedUp) {
        if (await _restoreBackup(path, isTaken)) {
          paths.add(path);
          await readPage(path);
        }
      }
      for (final entry in byId.entries) {
        final copies = entry.value..sort((a, b) => a.path.compareTo(b.path));
        final key = VaultPageKey(kind, entry.key);
        // A copy the host would not take is kept: its content is in the folder
        // and nowhere else, and the app does not have it. So is a copy the app
        // cannot read at all.
        final untaken = <String>{};
        final unreadable = <String>{};
        // The copy the app holds: the first one it took, or the one it already
        // had. A copy the app could not take is never the page it writes to.
        String? held;
        for (final copy in copies) {
          if (copy.text == await _baseOf(copy.path)) {
            held ??= copy.path;
            continue;
          }
          final outcome = await _ingest(key, copy.path, copy.text, copy.page);
          if (outcome == _Ingest.taken) {
            touched.add(key);
            held ??= copy.path;
          } else if (outcome == _Ingest.refused) {
            untaken.add(copy.path);
          } else {
            unreadable.add(copy.path);
          }
        }
        if (unreadable.isNotEmpty) {
          // A copy the app cannot read holds content the app cannot reach, so
          // it is left alone: never removed, never written over.
          _unreadablePageCount++;
          _unreadable.add(key);
        }
        if (untaken.isNotEmpty) {
          // The page still holds an edit the app does not have, so it is not
          // written over either: the folder keeps it until the host takes it.
          _untakenPageCount++;
          _untaken.add(key);
        }
        if (kind == VaultPageKind.outcome) {
          final named = await _mergedPageStem(key.entityId);
          final namedPath = named == null ? null : '${kind.folder}/$named.md';
          if (namedPath != null &&
              copies.any((copy) => copy.path == namedPath)) {
            if (!untaken.contains(namedPath) &&
                !unreadable.contains(namedPath)) {
              held = namedPath;
            }
          } else if (named != null &&
              untaken.isEmpty &&
              unreadable.isEmpty) {
            // No copy is where the page belongs: it may have been renamed.
            held = await _adoptRename(
                    key,
                    named,
                    copies,
                    listed: paths.contains(namedPath),
                    unidentified: unidentified.contains(namedPath)) ??
                held;
          }
        }
        _paths[key] = held ?? copies.first.path;
        _members.putIfAbsent(key, () => <String>{});
        // Concurrent versions of one page were all read; keep one.
        for (final extra in copies) {
          if (extra.path == held) continue;
          if (untaken.contains(extra.path)) {
            // The host did not take this copy, so it still holds an edit the
            // app does not have. It stays until the host takes it.
            continue;
          }
          if (unreadable.contains(extra.path)) {
            // The app cannot read this copy, so it cannot say that the copy it
            // holds says the same thing. It stays.
            continue;
          }
          // Not while the copy that is kept is not what was read at its path:
          // this one may then be the only copy of the page left.
          final kept = copies.firstWhere((copy) => copy.path == held);
          final String? keptNow;
          try {
            keptNow = await _folder.read(kept.path);
          } on Object catch (error) {
            debugPrint('vault: ${kept.path} not read: $error');
            continue;
          }
          if (keptNow != kept.text) {
            debugPrint('vault: ${kept.path} changed: ${extra.path} not removed');
            continue;
          }
          // The copy is removed only if it still holds what was read: a
          // syncer that replaced it while the vault was reading put a
          // revision there that nobody has read. This check is the last step
          // before the removal, because that revision would be lost. The
          // folder cannot remove conditionally, so a change to either copy
          // after its check is not seen.
          final String? current;
          try {
            current = await _folder.read(extra.path);
          } on Object catch (error) {
            debugPrint('vault: ${extra.path} not read: $error');
            continue;
          }
          if (current != extra.text) {
            debugPrint('vault: ${extra.path} changed: not removed');
            continue;
          }
          try {
            await _folder.remove(extra.path);
          } on Object catch (error) {
            debugPrint('vault: ${extra.path} not removed: $error');
            continue;
          }
          await _dropBase(extra.path);
          touched.add(key);
        }
      }
    }
    // A name record read from one page is shown by every sheet that holds it.
    touched.addAll(_takeNamedPageHolders());
    // A Project's name is shown by its Outcomes' pages, and a syncer may bring
    // the Projects page without them.
    const projectsPage = VaultPageKey(VaultPageKind.appOwned, 'projects');
    if (touched.contains(projectsPage)) {
      for (final ref in _members[projectsPage]!.toList()) {
        touched.addAll(_pagesHolding(ref));
      }
    }
    return touched;
  }

  /// Put back the page at [path], which is only a backup, when the backup is
  /// all there is of it. True when the page is back and is to be read.
  ///
  /// A backup is the page as it was before a write, and reading it again would
  /// take an old hand edit for a new one. So it is left alone when this device
  /// has already taken the page, at [path] or under another path (the app has
  /// it, and writes it), and when a page of the same id was read under another
  /// name. [isTaken] says whether either holds for the page's id.
  Future<bool> _restoreBackup(
      String path, Future<bool> Function(String id) isTaken) async {
    if (await _baseOf(path) != null) return false;
    try {
      final folder = _folder as VaultPageBackups;
      final text = await folder.readBackup(path);
      if (text == null) return false;
      final id = parsePage(text).frontmatter['id'];
      if (id is! String) {
        _unrestoredPaths.add(path);
        return false;
      }
      if (await isTaken(id)) return false;
      return await folder.restoreBackup(path);
    } on Object catch (error) {
      // The backup stays, and the rest of the folder is still read.
      debugPrint('vault: the backup of $path not restored: $error');
      _unreadablePageCount++;
      _unrestoredPaths.add(path);
      return false;
    }
  }

  /// Record the filename a person renamed an Outcome's page to, and return the
  /// path of the renamed page. Null when the page was not renamed.
  ///
  /// [named] is the recorded stem, and no copy in [copies] sits at its path. A
  /// renamed page still records [named] in its own block. A page the vault
  /// wrote under a name that lost a concurrent naming records the losing name,
  /// so it is moved back, and two devices cannot keep renaming against each
  /// other.
  Future<String?> _adoptRename(
    VaultPageKey key,
    String named,
    List<({String path, String text, PageModel page})> copies, {
    required bool listed,
    required bool unidentified,
  }) async {
    final folder = '${key.kind.folder}/';
    final moved = copies.where((copy) {
      final stem = _stemOf(copy.path);
      return copy.path == '$folder$stem.md' &&
          isUsableOutcomePageStem(stem) &&
          recordedOutcomePageStem(copy.page.block, key.entityId) == named;
    }).firstOrNull;
    if (moved == null) return null;
    final namedPath = '$folder$named.md';
    if (listed) {
      if (unidentified) return null;
    } else {
      // Storage can answer to a name it lists under another spelling (letter
      // case, accent encoding). That file is this page, not a renamed one.
      try {
        if (await _folder.read(namedPath) != null) return null;
      } on Object catch (error) {
        debugPrint('vault: $namedPath not read: $error');
        return null;
      }
    }
    // The scan's read may have found a file that has since left this path, and
    // a name it no longer has is not taken.
    try {
      if (await _folder.read(moved.path) != moved.text) return null;
    } on Object catch (error) {
      debugPrint('vault: ${moved.path} not read: $error');
      return null;
    }
    final stem = _stemOf(moved.path);
    try {
      await _mintPageName(key, stem);
    } on Object catch (error) {
      debugPrint('vault: $key page name not taken: $error');
      return null;
    }
    if (await _mergedPageStem(key.entityId) != stem) return null;
    if (!listed) await _dropBase(namedPath);
    return moved.path;
  }

  /// Take what a page says. Returns what the read ended in: the page is left
  /// alone unless the host took all of it.
  Future<_Ingest> _ingest(
      VaultPageKey key, String path, String text, PageModel page) async {
    final base = await _baseOf(path);
    PageModel? baseModel;
    if (base != null) {
      try {
        baseModel = parsePage(base);
      } on PageParseException {
        baseModel = null;
      }
    }
    final List<Change> carried;
    try {
      carried = _carriedChanges(key, page, baseModel);
    } on _UnreadablePage catch (error) {
      // A page the app cannot read is left alone: the other pages are still
      // read, and this one is read again on the next pass.
      debugPrint('vault: $path not read: ${error.reason}');
      return _Ingest.unreadable;
    }
    if (carried.isNotEmpty) {
      final List<RefusedChange> refused;
      try {
        refused = await _applyNotingNames(carried);
      } on Object catch (error) {
        // A page the app cannot take must not stop the vault: the other pages
        // are still read, and this one is left for the next pass.
        debugPrint('vault: $path not taken: $error');
        return _Ingest.refused;
      }
      if (refused.isNotEmpty) {
        // The host refused a change: the page still holds something the app
        // does not have, so it is kept, and read again on the next pass.
        debugPrint('vault: $path not taken: the host refused a change');
        return _Ingest.refused;
      }
      _rememberMembers(key, carried);
    }
    // The hand edits are read after the carried changes have reached the host:
    // the host has then observed the page's own clocks, and the clock a hand
    // edit is stamped with is later than every clock the page carries.
    final List<Change> handEdits;
    try {
      handEdits = [
        ..._handEditChanges(key, page, baseModel),
        ...await _handEditedLinks(key, page, baseModel),
      ];
    } on _UnreadablePage catch (error) {
      debugPrint('vault: $path not read: ${error.reason}');
      return _Ingest.unreadable;
    }
    if (handEdits.isNotEmpty) {
      final List<RefusedChange> refused;
      try {
        refused = await _host.applyRemote(id, handEdits);
      } on Object catch (error) {
        debugPrint('vault: $path not taken: $error');
        return _Ingest.refused;
      }
      if (refused.isNotEmpty) {
        debugPrint('vault: $path not taken: the host refused a change');
        return _Ingest.refused;
      }
      _rememberMembers(key, handEdits);
    }
    await _saveBase(path, text);
    return _Ingest.taken;
  }

  /// The entities a page's changes touch, so the page knows what is on it.
  void _rememberMembers(VaultPageKey key, List<Change> changes) {
    final members = _members.putIfAbsent(key, () => <String>{});
    for (final change in changes) {
      members.add('${change.collection}/${change.entityId}');
      members.addAll(linkedEntityRefs(change));
      _noteShownTitle(key, change);
      if (change.collection == todosCollection &&
          change.fields.containsKey('title')) {
        _readTitles.add(change.entityId);
      }
    }
  }

  /// What a page carries, with the clocks it carries.
  ///
  /// The block's own entries, and the values the page shows that still match
  /// the digest the block holds: what a device wrote at that clock. No clock
  /// is minted here — every clock is the one the page carries.
  List<Change> _carriedChanges(
      VaultPageKey key, PageModel page, PageModel? base) {
    final block = _usableBlock(page, base);
    _validateCarriedPositions(block);
    final fields = <String, Map<String, ClockedValue>>{};
    final tombstones = <String, Hlc>{};

    void carry(String collection, String entityId, String field, Object? value,
        Hlc hlc) {
      fields
          .putIfAbsent('$collection/$entityId', () => <String, ClockedValue>{})
          [field] = ClockedValue(value, hlc);
    }

    for (final entry in block) {
      if (entry.isTombstone) {
        tombstones['${entry.collection}/${entry.entityId}'] = entry.hlc;
      } else if (entry.hasCarriedValue &&
          digestOf(entry.carriedValue) == entry.digest) {
        // A carried value that no longer matches its digest was changed inside
        // the block: it is not what the clock stamped, so it is not carried.
        carry(entry.collection, entry.entityId, entry.field, entry.carriedValue,
            entry.hlc);
      }
    }

    // The values the page shows that the block's clock stamped.
    if (key.kind == VaultPageKind.outcome) {
      for (final field in _shownOutcomeFields(page).entries) {
        final entry =
            _entryFor(block, todosCollection, key.entityId, field.key);
        if (entry == null || !_matchesDigest(field.value, entry)) continue;
        // An empty field is still a field: its clock must reach the host, or a
        // device that only sees the page would lack it and write other bytes.
        carry(todosCollection, key.entityId, field.key,
            field.value ?? (entry.digest == digestOf('') ? '' : null),
            entry.hlc);
      }
    }
    if (key.kind == VaultPageKind.capture) {
      final value = _shownValue(page.frontmatter['clarified_at']);
      final entry =
          _entryFor(block, capturesCollection, key.entityId, 'clarified_at');
      if (entry != null && _matchesDigest(value, entry)) {
        carry(capturesCollection, key.entityId, 'clarified_at', value,
            entry.hlc);
      }
    }

    return _changesOf(fields, tombstones);
  }

  /// What a page says that no device wrote: a hand edit, and it gets a clock
  /// of its own.
  ///
  /// No clock is compared here. The host's merge settles every field, and the
  /// page read is the last word on what the page says: it knows whether a
  /// value is what a device wrote (its digest says so) or a hand edit, and a
  /// hand edit gets a clock of its own.
  List<Change> _handEditChanges(
      VaultPageKey key, PageModel page, PageModel? base) {
    final block = _usableBlock(page, base);
    final fields = <String, Map<String, ClockedValue>>{};
    final tombstones = <String, Hlc>{};

    void edit(String collection, String entityId, String field, Object? value,
        Hlc hlc) {
      fields
          .putIfAbsent('$collection/$entityId', () => <String, ClockedValue>{})
          [field] = ClockedValue(value, hlc);
    }

    void remove(String collection, String entityId, Hlc hlc) {
      tombstones['$collection/$entityId'] = hlc;
    }

    if (key.kind == VaultPageKind.outcome) {
      if (!_isTombstoned(block, todosCollection, key.entityId)) {
        if (page.frontmatter['deleted'] != null) {
          remove(todosCollection, key.entityId, _host.mintClock());
        } else {
          _handEditedOutcomeFields(key, page, block, edit);
          _readChecklist(key, page, block, edit, remove);
        }
      }
    }

    if (key.kind == VaultPageKind.capture) {
      if (!_isTombstoned(block, capturesCollection, key.entityId)) {
        _handEditedCaptureField(key, page, block, edit);
      }
    }

    // The Labels and the Area the page shows. A frozen page is not reconciled:
    // a hand edit to a deleted page creates no Tag and no link.
    if (!_frozen(key, page, block)) {
      for (final change in tagLinkChanges(
        key: key,
        page: page,
        block: block,
        mintClock: _host.mintClock,
        baseLabelNames: {
          // A hand-written `labels: Home` parses as a scalar, not a list.
          if (base?.frontmatter['labels'] case final List<dynamic> names)
            for (final name in names)
              if (name is String) name,
        },
      )) {
        for (final entry in change.fields.entries) {
          edit(change.collection, change.entityId, entry.key, entry.value.value,
              entry.value.hlc);
        }
        final tombstone = change.tombstone;
        if (tombstone != null) {
          remove(change.collection, change.entityId, tombstone);
        }
      }
    }

    return _changesOf(fields, tombstones);
  }

  /// What a person changed in the list under `starts_after`: an id removed is
  /// a deletion, and one added is a link when it can be one.
  ///
  /// A page with no such key says nothing about the links: an app from before
  /// them rewrites a page without it. Links the block carries skip the check
  /// made here, because a device has already made them.
  Future<List<Change>> _handEditedLinks(
      VaultPageKey key, PageModel page, PageModel? base) async {
    if (key.kind != VaultPageKind.outcome) return const [];
    final shown = page.frontmatter[startsAfterKey];
    if (shown == null) return const [];
    final block = _usableBlock(page, base);
    if (_frozen(key, page, block)) return const [];
    final listed = <String>{
      if (shown is String) shown else ...shown as List<String>,
    };

    // The live links of this Outcome that the page was written with.
    String linkId(String earlier) => startsAfterIdFor(key.entityId, earlier);
    final written = <String>{
      for (final entry in block)
        if (entry.collection == outcomeStartsAfterCollection &&
            entry.field == 'starts_after_outcome_id' &&
            entry.carriedValue is String &&
            !_isTombstoned(
                block, outcomeStartsAfterCollection, entry.entityId) &&
            entry.entityId == linkId(entry.carriedValue! as String))
          entry.carriedValue! as String,
    };

    final changes = <Change>[
      for (final earlier in written.difference(listed))
        Change(
          collection: outcomeStartsAfterCollection,
          entityId: linkId(earlier),
          fields: const {},
          tombstone: _host.mintClock(),
        ),
    ];
    final added = listed.difference(written);
    if (added.isEmpty) return changes;

    final outcome =
        await _host.mergedEntity(todosCollection, key.entityId);
    final projectId = outcome.fields['project_id']?.value;
    final userId = outcome.fields['user_id']?.value;
    final order = await _orderOf(
      projectId,
      also: {key.entityId, ...added},
      without: {for (final change in changes) change.entityId},
    );
    for (final earlier in added) {
      final existing = await _host.mergedEntity(
          outcomeStartsAfterCollection, linkId(earlier));
      // Made since the page was written.
      if (existing.tombstone == null && existing.fields.isNotEmpty) continue;
      if (userId is! String ||
          !order.members.contains(earlier) ||
          !order.members.contains(key.entityId) ||
          order.links.closesLoop(key.entityId, earlier)) {
        _refusedLinkCount++;
        continue;
      }
      final clock = _host.mintClock();
      changes.add(Change(
        collection: outcomeStartsAfterCollection,
        entityId: linkId(earlier),
        fields: {
          for (final field in {
            'outcome_id': key.entityId,
            'starts_after_outcome_id': earlier,
            'linked_at': encodeInstant(_instantOf(clock)),
            'user_id': userId,
          }.entries)
            field.key: ClockedValue(field.value, clock),
        },
      ));
    }
    return changes;
  }

  /// The order of the Project [projectId] as merged state has it: the Outcomes
  /// in it among those the known links and [also] name, and the links but for
  /// those in [without].
  Future<({Set<String> members, OutcomeOrder links})> _orderOf(
    Object? projectId, {
    required Set<String> also,
    required Set<String> without,
  }) async {
    final links = <StartsAfterLink>[];
    final named = {...also};
    final refs = {
      for (final members in _members.values)
        for (final ref in members)
          if (ref.startsWith('$outcomeStartsAfterCollection/'))
            ref.substring(outcomeStartsAfterCollection.length + 1),
    };
    for (final ref in refs) {
      final link =
          await _host.mergedEntity(outcomeStartsAfterCollection, ref);
      final later = link.fields['outcome_id']?.value;
      final earlier = link.fields['starts_after_outcome_id']?.value;
      if (link.tombstone != null ||
          without.contains(ref) ||
          later is! String ||
          earlier is! String) {
        continue;
      }
      named.addAll([later, earlier]);
      links.add(StartsAfterLink(
        outcomeId: later,
        startsAfterOutcomeId: earlier,
        linkedAt: link.fields['linked_at']?.value?.toString() ?? '',
      ));
    }
    final members = <String>{};
    if (projectId is String && projectId.isNotEmpty) {
      for (final id in named) {
        final outcome = await _host.mergedEntity(todosCollection, id);
        if (outcome.tombstone == null &&
            outcome.fields['project_id']?.value == projectId) {
          members.add(id);
        }
      }
    }
    return (
      members: members,
      links: OutcomeOrder(memberIds: members, links: links),
    );
  }

  /// Whether the page is frozen: its entity is deleted.
  ///
  /// A deleted page keeps its last content and gains a deletion date. Nothing
  /// a person types into it is taken: the page is not read, only what the
  /// block carries.
  bool _frozen(VaultPageKey key, PageModel page, List<BlockEntry> block) {
    switch (key.kind) {
      case VaultPageKind.outcome:
        return _isTombstoned(block, todosCollection, key.entityId) ||
            page.frontmatter['deleted'] != null;
      case VaultPageKind.capture:
        return _isTombstoned(block, capturesCollection, key.entityId);
      case VaultPageKind.session:
      case VaultPageKind.appOwned:
        return false;
    }
  }

  /// The changes of the entities a page's read touched.
  List<Change> _changesOf(Map<String, Map<String, ClockedValue>> fields,
      _Tombstones tombstones) {
    final entities = {...fields.keys, ...tombstones.keys}.toList()..sort();
    return [
      for (final ref in entities)
        Change(
          collection: ref.substring(0, ref.indexOf('/')),
          entityId: ref.substring(ref.indexOf('/') + 1),
          fields: fields[ref] ?? const {},
          tombstone: tombstones[ref],
        ),
    ];
  }

  /// The values an Outcome page shows, as the page says them.
  Map<String, Object?> _shownOutcomeFields(PageModel page) {
    final notes = page.notes.endsWith('\n')
        ? page.notes.substring(0, page.notes.length - 1)
        : page.notes;
    return {
      'title': _shownValue(page.frontmatter['title']),
      'intent': _shownValue(page.frontmatter['intent']),
      'due_date': _shownValue(page.frontmatter['due']),
      'notes': notes.isEmpty ? null : notes,
    };
  }

  /// The values the page shows that no device wrote: a hand edit, and one the
  /// app can hold.
  void _handEditedOutcomeFields(
    VaultPageKey key,
    PageModel page,
    List<BlockEntry> block,
    void Function(String, String, String, Object?, Hlc) edit,
  ) {
    for (final field in _shownOutcomeFields(page).entries) {
      final value = field.value;
      final entry =
          _entryFor(block, todosCollection, key.entityId, field.key);
      if (entry != null && _matchesDigest(value, entry)) {
        // What a device wrote at that clock: it has already passed through.
        continue;
      }
      if (entry == null && value == null) {
        // Nothing said about it before, and nothing shown: no news.
        continue;
      }
      if (_canCarry(todosCollection, field.key, value)) {
        edit(todosCollection, key.entityId, field.key, value,
            _host.mintClock());
      } else {
        // A hand edit the app cannot hold. It is not carried, so the app keeps
        // the value it has, and the next write puts the page back.
        debugPrint('vault: ${field.key} not taken: the app cannot hold it');
      }
    }
  }

  /// The Capture's clarification, when no device wrote it.
  void _handEditedCaptureField(
    VaultPageKey key,
    PageModel page,
    List<BlockEntry> block,
    void Function(String, String, String, Object?, Hlc) edit,
  ) {
    final value = _shownValue(page.frontmatter['clarified_at']);
    final entry =
        _entryFor(block, capturesCollection, key.entityId, 'clarified_at');
    if (entry != null && _matchesDigest(value, entry)) {
      // What a device wrote at that clock: it has already passed through.
      return;
    }
    if (entry == null && value == null) {
      // Nothing said about it before, and nothing shown: no news.
      return;
    }
    if (_canCarry(capturesCollection, 'clarified_at', value)) {
      edit(capturesCollection, key.entityId, 'clarified_at', value,
          _host.mintClock());
    } else {
      // A hand edit the app cannot hold: it is not carried, and the next
      // write puts the page back.
      debugPrint('vault: clarified_at not taken: the app cannot hold it');
    }
  }

  void _readChecklist(
    VaultPageKey key,
    PageModel page,
    List<BlockEntry> block,
    void Function(String, String, String, Object?, Hlc) addField,
    void Function(String, String, Hlc) addTombstone,
  ) {
    // The Actions the block knows, as they were rendered: current, planned,
    // done; then by position; then by id.
    final tombstoned = {
      for (final entry in block)
        if (entry.isTombstone && entry.collection == actionsCollection)
          entry.entityId,
    };
    final known = <String, Map<String, Object?>>{};
    for (final entry in block) {
      if (entry.collection != actionsCollection ||
          entry.isTombstone ||
          tombstoned.contains(entry.entityId) ||
          !entry.hasCarriedValue) {
        continue;
      }
      (known[entry.entityId] ??= {})[entry.field] = entry.carriedValue;
    }
    int rank(Object? role) => switch (role) {
          'current' => 0,
          'planned' => 1,
          'done' => 2,
          _ => 3,
        };
    final rendered = known.entries
        .where((entry) =>
            rank(entry.value['role']) < 3 && entry.value['text'] is String)
        .toList()
      ..sort((a, b) {
        final byRank = rank(a.value['role']).compareTo(rank(b.value['role']));
        if (byRank != 0) return byRank;
        final byPosition = ((a.value['position'] as int?) ?? 0)
            .compareTo((b.value['position'] as int?) ?? 0);
        return byPosition != 0 ? byPosition : a.key.compareTo(b.key);
      });

    final lines = page.checklist;
    final matchOfLine = List<int?>.filled(lines.length, null);
    final used = <int>{};
    for (var i = 0; i < lines.length; i++) {
      for (var k = 0; k < rendered.length; k++) {
        if (!used.contains(k) && rendered[k].value['text'] == lines[i].text) {
          matchOfLine[i] = k;
          used.add(k);
          break;
        }
      }
    }
    for (var i = 0; i < lines.length; i++) {
      if (matchOfLine[i] == null && i < rendered.length && !used.contains(i)) {
        matchOfLine[i] = i;
        used.add(i);
      }
    }

    String? userId;
    for (final entry in block) {
      if (entry.collection == todosCollection &&
          entry.entityId == key.entityId &&
          entry.field == 'user_id' &&
          entry.carriedValue is String) {
        userId = entry.carriedValue! as String;
      }
    }

    // The planned Actions, in the order the page shows them. `position` is
    // dense among the planned Actions of an Outcome, so the current Action and
    // the done ones take none.
    final planned = <({String actionId, int? mergedPosition})>[];
    final placedLast = <({String actionId, int? mergedPosition})>[];

    final newOrdinals = <String, int>{};
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final matched = matchOfLine[i];
      if (matched != null) {
        final actionId = rendered[matched].key;
        final fields = rendered[matched].value;
        if (fields['text'] != line.text) {
          addField(actionsCollection, actionId, 'text', line.text,
              _host.mintClock());
        }
        final wasDone = fields['role'] == 'done';
        if (line.done && !wasDone) {
          final clock = _host.mintClock();
          addField(actionsCollection, actionId, 'role', 'done', clock);
          addField(actionsCollection, actionId, 'done_at',
              encodeInstant(_instantOf(clock)), clock);
          // A done Action is not in the queue any more.
          if (fields['position'] != null) {
            addField(actionsCollection, actionId, 'position', null, clock);
          }
        } else if (!line.done && wasDone) {
          // Un-ticking puts the Action back at the end of the queue.
          addField(actionsCollection, actionId, 'role', 'planned',
              _host.mintClock());
          placedLast.add((
            actionId: actionId,
            mergedPosition: fields['position'] as int?,
          ));
        } else if (!line.done && fields['role'] == 'planned') {
          planned.add((
            actionId: actionId,
            mergedPosition: fields['position'] as int?,
          ));
        }
      } else if (userId != null) {
        final ordinal = newOrdinals.update(line.text, (count) => count + 1,
            ifAbsent: () => 0);
        final actionId =
            vaultHandEditedActionIdFor(key.entityId, line.text, ordinal);
        final clock = _host.mintClock();
        addField(actionsCollection, actionId, 'outcome_id', key.entityId, clock);
        addField(actionsCollection, actionId, 'user_id', userId, clock);
        addField(actionsCollection, actionId, 'text', line.text, clock);
        addField(actionsCollection, actionId, 'role',
            line.done ? 'done' : 'planned', clock);
        addField(actionsCollection, actionId, 'created_at',
            encodeInstant(_instantOf(clock)), clock);
        if (line.done) {
          addField(actionsCollection, actionId, 'done_at',
              encodeInstant(_instantOf(clock)), clock);
        } else {
          planned.add((actionId: actionId, mergedPosition: null));
        }
      }
    }
    // The positions the order on the page means.
    var position = 0;
    for (final action in [...planned, ...placedLast]) {
      if (action.mergedPosition != position) {
        addField(actionsCollection, action.actionId, 'position', position,
            _host.mintClock());
      }
      position++;
    }
    // A line that is gone, for an Action the block knows, is a deletion. A stale
    // copy lacks both the line and the block entry, so it deletes nothing.
    for (var k = 0; k < rendered.length; k++) {
      if (!used.contains(k)) {
        addTombstone(actionsCollection, rendered[k].key, _host.mintClock());
      }
    }
  }

  DateTime _instantOf(Hlc clock) =>
      DateTime.fromMillisecondsSinceEpoch(clock.wallMs, isUtc: true);

  // --- writing a page --------------------------------------------------------

  Future<void> _writePage(VaultPageKey key) async {
    if (_unlistableKinds.contains(key.kind)) {
      // The folder was not listed in the last pass, so it is left alone: a
      // page written into it would be a page the scan never saw. The write is
      // owed, and it happens once a pass lists the folder.
      _pendingWriteBacks.add(key);
      return;
    }
    if (_untaken.contains(key) || _unreadable.contains(key)) {
      // The host did not take what this page says, so a copy of it still holds
      // an edit the app does not have. Writing the merged state over it would
      // lose that edit: the page is left alone until the host takes it. A page
      // the app cannot read is left alone for the same reason. The write is
      // owed, so a later pass makes it once the page can be read.
      _pendingWriteBacks.add(key);
      return;
    }
    var attempts = 0;
    var fallbacks = 0;
    final previousPath = _paths[key];
    await _ensureOutcomePageName(key);
    while (true) {
      final text = await _render(key);
      if (text == null) {
        // There is nothing to write, so nothing is owed.
        _pendingWriteBacks.remove(key);
        return;
      }
      var path = await _pathFor(key, text);
      String? existing;
      try {
        // May be the cheap read: the page is read again, from the folder as
        // it is now, before anything is taken from it or written over.
        existing = await _folder.read(path, allowRememberedId: true);
      } on Object catch (error) {
        // A file that cannot be read is left alone: the other pages are still
        // written. The page is owed a write-back, and the change that asked
        // for it is not acknowledged.
        debugPrint('vault: $path not read: $error');
        _pendingWriteBacks.add(key);
        rethrow;
      }
      if (existing == null && _unrestoredPaths.contains(path)) {
        // Only a backup is there. A write would put it back as the page and
        // then replace it, and that backup may be the only copy.
        debugPrint('vault: $path not written: its backup is not restored');
        _pendingWriteBacks.add(key);
        return;
      }
      final base = await _baseOf(path);
      // A page that says something else holds an edit to take, and it is taken
      // only from the folder as it is now.
      if (existing != null && existing != text && existing != base) {
        existing = await _rereadForWrite(key, path);
      }
      if (existing == text) {
        // The page already says what the app holds. Where that would record
        // something or remove an old page, the page is read from the folder as
        // it is now first. An unchanged page costs no second read.
        final settled = base == text &&
            !_pendingWriteBacks.contains(key) &&
            (previousPath == null || previousPath == path);
        if (!settled && await _rereadForWrite(key, path) != text) {
          debugPrint('vault: $path changed: left alone');
          _pendingWriteBacks.add(key);
          return;
        }
        if (base != text) await _saveBase(path, text);
        _paths[key] = path;
        _pendingWriteBacks.remove(key);
        await _retireOldPath(key, previousPath, path);
        return;
      }
      if (existing != null) {
        // What is at this path?
        final PageModel page;
        try {
          page = parsePage(existing);
        } on PageParseException catch (error) {
          debugPrint('vault: $path left alone: ${error.message}');
          _pendingWriteBacks.add(key);
          return;
        }
        final id = page.frontmatter['id'];
        if (id is! String) {
          debugPrint('vault: $path left alone: it names no entity');
          _pendingWriteBacks.add(key);
          return;
        }
        if (id != key.entityId) {
          if (await _movedSinceRead(key, path)) {
            _pendingWriteBacks.add(key);
            return;
          }
          // The path holds another entity's page. This entity needs a path of
          // its own — one every device derives the same way — and the other
          // entity's page is left alone.
          if (fallbacks >= 3) {
            debugPrint('vault: $path left alone: another entity holds it');
            _pendingWriteBacks.add(key);
            return;
          }
          // The other page may only be remembered there: no new name is made
          // unless the folder as it is now still holds it.
          if (await _rereadForWrite(key, path) != existing) {
            debugPrint('vault: $path changed: left alone');
            _pendingWriteBacks.add(key);
            return;
          }
          path = _ownPath(key, path);
          _paths[key] = path;
          // The record names the file actually written.
          if (key.kind == VaultPageKind.outcome) {
            await _mintPageName(key, _stemOf(path));
          }
          fallbacks++;
          continue;
        }
        if (existing != base && attempts < 3) {
          // Someone changed the file since this device last saw it: read it
          // before it is overwritten.
          final outcome = await _ingest(key, path, existing, page);
          if (outcome != _Ingest.taken) {
            // The host would not take it, so the file still holds an edit the
            // app does not have. It is not written over.
            if (outcome == _Ingest.refused) {
              _untaken.add(key);
            } else {
              _unreadable.add(key);
            }
            return;
          }
          attempts++;
          continue;
        }
        if (existing != base) {
          // The file keeps changing: the revision in it has not been read, so
          // it is not written over. The write is owed, and a later pass
          // finishes it once the file stops changing.
          debugPrint('vault: $path keeps changing: not written over');
          _pendingWriteBacks.add(key);
          return;
        }
      }
      // A revision that arrived after the read above is kept, not replaced.
      // The folder cannot replace conditionally, so the page is read once more
      // and the write is skipped when it changed: the syncer's revision is
      // there, and the app takes it on the next pass.
      final current = await _rereadForWrite(key, path);
      if (current != existing) {
        debugPrint('vault: $path changed: not written over');
        _pendingWriteBacks.add(key);
        return;
      }
      if (current == null && await _movedSinceRead(key, path)) {
        _pendingWriteBacks.add(key);
        return;
      }
      try {
        await _folder.writeAtomically(path, text);
      } on Object catch (error) {
        // The page was not written: it is owed a write-back.
        debugPrint('vault: $path not written: $error');
        _pendingWriteBacks.add(key);
        rethrow;
      }
      await _saveBase(path, text);
      _paths[key] = path;
      _pendingWriteBacks.remove(key);
      await _retireOldPath(key, previousPath, path);
      return;
    }
  }

  /// The page at [path] as the folder has it now. A read that fails leaves the
  /// page owed a write-back.
  Future<String?> _rereadForWrite(VaultPageKey key, String path) async {
    try {
      return await _folder.read(path);
    } on Object catch (error) {
      debugPrint('vault: $path not read: $error');
      _pendingWriteBacks.add(key);
      rethrow;
    }
  }

  /// Whether the Outcome page the vault wrote at [path] is now in a file the
  /// vault has not read: it was renamed after the last scan looked. Writing the
  /// page again would undo that, so the write waits for the next scan. A page
  /// that was deleted is in no other file, and is written.
  Future<bool> _movedSinceRead(VaultPageKey key, String path) async {
    if (key.kind != VaultPageKind.outcome || await _baseOf(path) == null) {
      return false;
    }
    for (final other in await _folder.listMarkdownFiles(key.kind.folder)) {
      if (other == path) continue;
      try {
        final text = await _folder.read(other);
        if (text == null || text == await _baseOf(other)) continue;
        if (parsePage(text).frontmatter['id'] == key.entityId) return true;
      } on Object catch (error) {
        debugPrint('vault: $other not read: $error');
      }
    }
    return false;
  }

  // --- Outcome page names ----------------------------------------------------

  /// The filename stem every device agreed on for an Outcome's page, or null
  /// when merged state has no usable one.
  Future<String?> _mergedPageStem(String outcomeId) async {
    final record =
        await _host.mergedEntity(vaultOutcomePageNamesCollection, outcomeId);
    if (record.tombstone != null) return null;
    final stem = record.fields['file_stem']?.value;
    if (!isUsableOutcomePageStem(stem)) return null;
    final named = stem! as String;
    if (_windowsFileNames && !isWindowsFileStem(named)) return null;
    return named;
  }

  /// All of a name record that a sheet's bytes carry: a later clock on the
  /// same name is a change too.
  Future<(ClockedValue?, Hlc?)> _nameRecordState(String outcomeId) async {
    final record =
        await _host.mergedEntity(vaultOutcomePageNamesCollection, outcomeId);
    return (record.fields['file_stem'], record.tombstone);
  }

  String _stemOf(String path) {
    final name = path.substring(path.lastIndexOf('/') + 1);
    return name.endsWith('.md') ? name.substring(0, name.length - 3) : name;
  }

  /// Record the filename an Outcome's page is first written under, once, so a
  /// session sheet can link to it. Nothing re-mints while a usable record
  /// exists, so a retitle never changes it.
  Future<void> _ensureOutcomePageName(VaultPageKey key) async {
    if (key.kind != VaultPageKind.outcome) return;
    final outcome = await _host.mergedEntity(todosCollection, key.entityId);
    if (outcome.fields.isEmpty && outcome.tombstone == null) return;
    if (await _mergedPageStem(key.entityId) != null) return;
    final slugPath =
        '${key.kind.folder}/${_slug(outcome.fields['title']?.value)}.md';
    var path = _paths[key] ?? slugPath;
    // A name this device refuses would be refused again as soon as it was
    // recorded, and recorded again, without end.
    if (_windowsFileNames && !isWindowsFileStem(_stemOf(path))) {
      path = slugPath;
    }
    try {
      final held = await _folder.read(path);
      if (held != null) {
        final id = parsePage(held).frontmatter['id'];
        if (id is! String) return;
        if (id != key.entityId) path = _ownPath(key, path);
      }
    } on Object {
      // A path that cannot be read or parsed is left to the write below.
      return;
    }
    final stem = _stemOf(path);
    // A hand-named legacy file is not a name a link can use: the page keeps
    // its path and the sheet names the Outcome without a link.
    if (!isUsableOutcomePageStem(stem)) return;
    await _mintPageName(key, stem);
  }

  Future<void> _mintPageName(VaultPageKey key, String stem) async {
    if (!isUsableOutcomePageStem(stem)) return;
    final refused = await _applyNotingNames([
      Change(
        collection: vaultOutcomePageNamesCollection,
        entityId: key.entityId,
        fields: {'file_stem': ClockedValue(stem, _host.mintClock())},
      ),
    ]);
    if (refused.isNotEmpty) {
      debugPrint('vault: $key page name not taken: the host refused it');
    }
  }

  /// Apply [changes], and note every page name they changed, so the pages that
  /// show it are written again.
  ///
  /// Noted even when the host throws: it can merge a change and then fail, and
  /// the retry would find the name already merged.
  Future<List<RefusedChange>> _applyNotingNames(List<Change> changes) async {
    final namesBefore = {
      for (final change in changes)
        if (change.collection == vaultOutcomePageNamesCollection)
          change.entityId: await _nameRecordState(change.entityId),
    };
    try {
      return await _host.applyRemote(id, changes);
    } finally {
      for (final before in namesBefore.entries) {
        if (await _nameRecordState(before.key) == before.value) continue;
        _register(await _host.mergedEntity(
            vaultOutcomePageNamesCollection, before.key));
        _namedPages.add(VaultPageKey(VaultPageKind.outcome, before.key));
      }
    }
  }

  /// Remove the file a page moved away from, when it is this page as this
  /// device last saw it. Anything else is left for the next scan to read.
  Future<void> _retireOldPath(
      VaultPageKey key, String? oldPath, String newPath) async {
    if (oldPath == null || oldPath == newPath) return;
    try {
      // Storage that ignores letter case answers to both names with one file,
      // so the two must be listed as two. Listed first, so that as little as
      // possible happens between reading the old file and removing it.
      final listed = await _folder.listMarkdownFiles(key.kind.folder);
      if (!listed.contains(oldPath) || !listed.contains(newPath)) return;
      final current = await _folder.read(oldPath);
      if (current == null || current != await _baseOf(oldPath)) return;
      // A syncer may have put another entity's page there, and a scan read it.
      if (parsePage(current).frontmatter['id'] != key.entityId) return;
      await _folder.remove(oldPath);
      await _dropBase(oldPath);
    } on Object catch (error) {
      debugPrint('vault: $oldPath not removed: $error');
    }
  }

  Future<String?> _render(VaultPageKey key) async {
    final members = _members[key];
    if (members == null || members.isEmpty) return null;
    if (key.kind == VaultPageKind.outcome) {
      // A page-name record learnt from a session sheet is not an Outcome: no
      // page is written until the Outcome itself is known.
      final outcome = await _host.mergedEntity(todosCollection, key.entityId);
      if (outcome.fields.isEmpty && outcome.tombstone == null) return null;
      // The page holds the one Project the Outcome is in now. A Project it has
      // left would otherwise stay in this device's block and not in a fresh
      // device's, and the two would rewrite the page for ever.
      final projectId = outcome.fields['project_id']?.value;
      members.removeWhere((ref) => ref.startsWith('$projectsCollection/'));
      if (projectId is String && projectId.isNotEmpty) {
        members.add('$projectsCollection/$projectId');
      }
    }
    final changes = <Change>[];
    for (final ref in members.toList()..sort()) {
      final slash = ref.indexOf('/');
      final change = await _host.mergedEntity(
          ref.substring(0, slash), ref.substring(slash + 1));
      if (change.fields.isEmpty && change.tombstone == null) continue;
      changes.add(change);
    }
    if (changes.isEmpty) return null;
    final titles = <String, String>{};
    for (final earlier in startsAfterIds(key.entityId, changes)) {
      final title = (await _host.mergedEntity(todosCollection, earlier))
          .fields['title']
          ?.value;
      if (title is String) titles[earlier] = title;
    }
    return renderPage(layOutPage(key, changes, titles: titles));
  }

  /// Where this entity's page goes: where it went last, or a name of its own.
  ///
  /// The name is a reading of the entity, never its identity — the frontmatter
  /// id is. Two entities can want the same name, and the one that finds the
  /// name taken moves to a path of its own ([_ownPath]).
  Future<String> _pathFor(VaultPageKey key, String text) async {
    if (key.kind == VaultPageKind.outcome) {
      final named = await _mergedPageStem(key.entityId);
      if (named != null) return '${key.kind.folder}/$named.md';
    }
    final known = _paths[key];
    if (known != null) return known;
    final page = parsePage(text);
    final String stem;
    switch (key.kind) {
      case VaultPageKind.outcome:
        stem = _slug(page.frontmatter['title']);
      case VaultPageKind.session:
        final started = page.frontmatter['started'];
        final date = started is String && started.length >= 10
            ? started.substring(0, 10)
            : 'undated';
        stem = '$date-${key.entityId}';
      case VaultPageKind.capture:
        stem = key.entityId;
      case VaultPageKind.appOwned:
        return appOwnedPagePath(key.entityId);
    }
    return '${key.kind.folder}/$stem.md';
  }

  /// A path of this entity's own, for when the path it wanted holds another
  /// entity's page.
  ///
  /// Derived from the entity's id, so every device that meets the same
  /// collision derives the same path. The id is added to the name the entity
  /// wanted, and added again when the name already ends in it: a name that
  /// ends in another entity's id is a name another entity may hold. A name too
  /// long to take the id is cut, so the result can still be recorded, and cut
  /// further when it ends in the id already, so the result is never [path].
  String _ownPath(VaultPageKey key, String path) {
    final suffix = '-${key.entityId}';
    final folder = path.substring(0, path.lastIndexOf('/') + 1);
    var stem = _stemOf(path);
    final room = maxOutcomePageStemLength - suffix.length;
    if (stem.length > room) {
      var keep = stem.endsWith(suffix)
          ? min(room, stem.length - suffix.length - 1)
          : room;
      // Never between the two halves of a surrogate pair.
      if ((stem.codeUnitAt(keep - 1) & 0xFC00) == 0xD800) keep--;
      stem = stem.substring(0, keep);
    }
    return '$folder$stem$suffix.md';
  }

  String _slug(Object? title) {
    final raw = title is String ? title.toLowerCase() : '';
    var slug = raw
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (slug.isEmpty) return 'untitled';
    if (slug.length > 60) slug = slug.substring(0, 60);
    // On every system, so that all devices derive the same name.
    return isWindowsFileStem(slug) ? slug : '$slug-page';
  }

  // --- base copies -----------------------------------------------------------

  Future<String?> _baseOf(String path) async {
    final row = await _sync.customSelect(
      'SELECT page_text FROM vault_page_bases WHERE page_path = ?',
      variables: [Variable<String>(path)],
    ).getSingleOrNull();
    return row?.read<String>('page_text');
  }

  /// The ids of the pages that have a base copy at any path of [kind].
  Future<Set<String>> _pageIdsOfBases(VaultPageKind kind) async {
    final rows = await _sync.customSelect(
      'SELECT page_text FROM vault_page_bases WHERE page_path LIKE ?',
      variables: [Variable<String>('${kind.folder}/%')],
    ).get();
    final ids = <String>{};
    for (final row in rows) {
      try {
        final id = parsePage(row.read<String>('page_text')).frontmatter['id'];
        if (id is String) ids.add(id);
      } on PageParseException {
        // A base copy that does not parse names no page.
      }
    }
    return ids;
  }

  Future<void> _saveBase(String path, String text) => _sync.customStatement(
        'INSERT OR REPLACE INTO vault_page_bases (page_path, page_text) VALUES (?, ?)',
        [path, text],
      );

  Future<void> _dropBase(String path) => _sync.customStatement(
      'DELETE FROM vault_page_bases WHERE page_path = ?', [path]);
}

/// The tombstones of one page read: `collection/entityId` to the clock the
/// entity was deleted at.
typedef _Tombstones = Map<String, Hlc>;

/// What a page's read ended in.
enum _Ingest {
  /// The host took everything the page said. The page's base copy is saved,
  /// and the page may be written over.
  taken,

  /// The host refused a change. The page still holds something the app does
  /// not have, so it is kept and read again on the next pass.
  refused,

  /// The app cannot read the page: there is no usable block, and nothing to
  /// read it with. The page holds content the app cannot reach, so it is kept
  /// and read again on the next pass.
  unreadable,
}

/// The block a page is read with: its own, or the base copy's when the page's
/// is missing or mangled.
///
/// Throws [_UnreadablePage] when neither can be used: there is nothing to read
/// the page with, and nothing that says what it holds.
List<BlockEntry> _usableBlock(PageModel page, PageModel? base) {
  final block = page.block ?? base?.block;
  if (block == null) {
    throw _UnreadablePage('the page holds no block that can be read');
  }
  return block;
}

/// The block's entry for one field of one entity, or null when the block says
/// nothing about it.
BlockEntry? _entryFor(
    List<BlockEntry> block, String collection, String entityId, String field) {
  BlockEntry? found;
  for (final entry in block) {
    if (entry.collection == collection &&
        entry.entityId == entityId &&
        entry.field == field) {
      found = entry;
    }
  }
  return found;
}

/// Whether the value a page shows is the one the block's clock stamped.
///
/// A value that matches its digest is what a device wrote at that clock; one
/// that does not is a hand edit.
bool _matchesDigest(Object? value, BlockEntry entry) =>
    digestOf(value) == entry.digest ||
    (value == null &&
        (entry.digest == digestOf(null) || entry.digest == digestOf('')));

/// Whether the block says the entity is gone.
bool _isTombstoned(
    List<BlockEntry> block, String collection, String entityId) {
  for (final entry in block) {
    if (entry.isTombstone &&
        entry.collection == collection &&
        entry.entityId == entityId) {
      return true;
    }
  }
  return false;
}

/// The Action positions the block carries, checked before they are read.
///
/// A position that is not a number is a page the app cannot hold: the queue
/// is numbered, and a position the app cannot read is not a position. The
/// page is left alone rather than half-read.
void _validateCarriedPositions(List<BlockEntry> block) {
  for (final entry in block) {
    if (entry.collection != actionsCollection) continue;
    if (entry.field != 'position' || !entry.hasCarriedValue) continue;
    final value = entry.carriedValue;
    if (value != null && value is! int) {
      throw _UnreadablePage(
          'an Action carries a position that is not a number');
    }
  }
}

/// A frontmatter value as the page shows it.
///
/// A key that is absent is a cleared field, and a cleared field is null. A key
/// that is present but holds something else is **not** a cleared field: it is a
/// value the app cannot hold, and it is refused rather than carried as a
/// clear — the app keeps the value it has, and the next write puts the page
/// back.
Object? _shownValue(Object? raw) {
  if (raw == null) return null;
  if (raw is String && raw.isEmpty) return null;
  return raw;
}

/// A page the app cannot read: its block says nothing the app can use.
///
/// The page is left alone — never removed, never written over — and counted,
/// so the failure is reported rather than silent.
class _UnreadablePage implements Exception {
  _UnreadablePage(this.reason);

  final String reason;

  @override
  String toString() => 'UnreadablePage: $reason';
}

/// Whether the app can hold [value] as [field] of [collection].
///
/// A hand edit is a value no device wrote, so it can be one the app cannot
/// hold: a value of the wrong kind, an Outcome's intent that is not one of
/// its three words, a title longer than the row allows. Carrying such a value
/// would put a row the domain store refuses into the sync store, and the
/// Outcome would vanish from the app.
///
/// Such a value is not carried. The app keeps the value it has, and the next
/// write puts the page back.
bool _canCarry(String collection, String field, Object? value) {
  if (value == null) {
    // A field cleared by hand is a value the app can hold — unless the row
    // cannot do without it. `todos.title` and `todos.intent` are NOT NULL, and
    // a null value for either would put a row the store refuses into the sync
    // store: the Outcome would vanish from the app, and every retry would
    // carry the same invalid value again.
    return !(collection == todosCollection &&
        (field == 'title' || field == 'intent'));
  }
  final kind = collectionCodecs[collection]?.columns[field];
  final fits = switch (kind) {
    FieldKind.text => value is String,
    FieldKind.integer => value is num,
    FieldKind.boolean => value is bool || value is int,
    FieldKind.instant => value is String && decodeInstant(value) != null,
    null => true,
  };
  if (!fits) return false;
  // The rules the column contract does not carry.
  if (collection == todosCollection && field == 'intent') {
    return Intent.values.any((intent) => intent.value == value);
  }
  if (collection == todosCollection && field == 'title') {
    return value is String && value.length <= Todos.maxTitleLength;
  }
  return true;
}
