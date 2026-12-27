/// The interface between the app and a sync plugin.
///
/// The device database is the source of truth on every device and sync is a
/// plugin: a plugin carries changes between this device and somewhere else, and
/// never decides what a field's value is. The app does, with the merge
/// strategies it already has. Design: `docs/proposals/sync-plugins.md`.
library;

import '../collection_codecs.dart' show vaultOnlyCollections;
import '../hlc.dart';
import '../sync_rejection.dart';
import 'change.dart';

/// A change the host refused, with the refusal that says why.
///
/// The [change] is the very object the host was handed, so a carrier can match
/// a refusal to what carried it; the [rejection] is the merge's own reason.
typedef RefusedChange = ({Change change, SyncRejection rejection});

/// What the app gives a plugin.
abstract interface class SyncHost {
  /// Merge remote changes, project, reconcile, and forward them to every other
  /// attached plugin. Idempotent: a change already merged is a no-op.
  ///
  /// Returns the changes the host **refused** — the ones it could not merge
  /// deterministically — each with the refusal that says why. A refused change
  /// is not merged, but it does not stall the batch: the changes around it are
  /// merged and projected as usual. A caller that must know whether its content
  /// was taken reads this list: a change that is not in it was taken.
  Future<List<RefusedChange>> applyRemote(
      String sourcePluginId, List<Change> changes);

  /// Current merged state, for a plugin's first upload or full rewrite.
  ///
  /// Every entity the host holds any trace of, with the same effective
  /// visibility [mergedEntity] reports.
  Stream<Change> snapshot();

  /// What a plugin whose medium keeps a record of changes uploads first: every
  /// entity of [snapshot], with its **stored** deletion, if it has one, and only
  /// the fields whose clock is newer than that deletion. An entity that was never
  /// deleted comes with all its fields. Local writes still waiting to be merged
  /// are merged first, and the read fails if they cannot be.
  ///
  /// The deletion is there for a revived entity too, unlike [mergedEntity]: a
  /// receiver that holds the older values needs it to hide them, and no value
  /// older than the deletion leaves this device.
  ///
  /// The vault's own bookkeeping ([vaultOnlyCollections]) is left out: it never
  /// enters an op log. [snapshot] still has it, for the vault.
  Stream<Change> uploadSnapshot();

  /// One entity's merged state — every field the host holds with its clock, and
  /// its tombstone — as the host holds it right now. What a plugin whose medium
  /// shows state (rather than changes) renders from; [deliver] is then only the
  /// signal that the entity changed, so the plugin never compares clocks
  /// itself.
  ///
  /// The tombstone is the entity's **effective** deletion: it is there only
  /// while the entity is not revived. The host's own rule — the merge core's,
  /// and the SQL in `merge_state.dart` — is that a field whose clock is newer
  /// than the tombstone is live and revives the entity. So an entity that was
  /// deleted and then written again is live, and comes back with no tombstone.
  ///
  /// The fields are every field the host holds, live or not. A deleted entity's
  /// hidden values are what a plugin needs to preserve what the entity held.
  Future<Change> mergedEntity(String collection, String entityId);

  /// A fresh clock, for a plugin whose medium carries none.
  Hlc mintClock();
}

/// What a plugin implements.
abstract interface class SyncPlugin {
  String get id;

  Future<void> start(SyncHost host);

  Future<void> stop();

  /// The next changes after this plugin's acknowledged position in the host's
  /// change sequence — local writes and other plugins' changes alike. Returns
  /// the highest sequence number the plugin has durably handed off, which
  /// acknowledges a contiguous prefix: every change up to it, with no gaps.
  Future<int> deliver(List<SequencedChange> changes);

  Stream<PluginHealth> get health;
}
