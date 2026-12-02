import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/gtd_database.dart';
import '../models/clarify_tally.dart';
import 'auth_provider.dart';
import 'clarify_tally_stream.dart';
import 'database_provider.dart';

export 'user_constants.dart' show kLocalUserId;

/// Stream of the Inbox — Captures with `clarified_at IS NULL` (ADR-0006),
/// newest first.
///
/// The Inbox is never narrowed by the Label filter: a Capture carries no
/// Labels, only tag *hints*, and a hint is a suggestion rather than an
/// assignment. The Inbox is where the user parks what is on their mind, so
/// every Capture still to be processed shows, whatever Labels are selected
/// elsewhere.
final inboxItemsProvider = StreamProvider<List<Capture>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.captureDao.watchInbox();
});

/// Reads the Inbox as a clarify snapshot: Capture ids, oldest first.
///
/// The seam the over-full Inbox's clarify flow loads through, so a test can
/// override it to hold, fail or shape the read without touching the database.
final inboxSnapshotLoaderProvider =
    Provider<Future<List<String>> Function()>((ref) {
  final db = ref.watch(databaseProvider);
  return () async {
    final captures = await db.captureDao.watchInbox().first;
    return captures.reversed.map((c) => c.id).toList();
  };
});

/// Counts a clarify snapshot's Captures clarified and still in the Inbox, as
/// a live stream. A failed read arrives as [ClarifyTally.unavailable].
final inboxSnapshotTallyProvider =
    Provider<Stream<ClarifyTally> Function(List<String> snapshotIds)>((ref) {
  final db = ref.watch(databaseProvider);
  return (ids) => clarifyTallyStream(db.captureDao.watchClarifyTally(ids));
});

/// Notifier exposing inbox mutation operations.
final inboxNotifierProvider = Provider<InboxNotifier>((ref) {
  return InboxNotifier(ref);
});

class InboxNotifier {
  InboxNotifier(this._ref);

  final Ref _ref;

  /// Quick-add: records a raw [title] as a new Capture, unclarified.
  ///
  /// Captures — not Outcomes — are what quick-add produces (ADR-0006): the
  /// user is offloading something that has their attention, and what it should
  /// become is exactly the question clarification answers later. `clarified_at`
  /// is left NULL so the row lands in the Inbox.
  Future<void> addCapture(String title, {String? notes}) async {
    final normalizedTitle = title.trim();
    if (normalizedTitle.isEmpty) {
      throw ArgumentError.value(title, 'title', 'Title cannot be empty');
    }
    final db = _ref.read(databaseProvider);
    final now = DateTime.now();
    final userId = _ref.read(currentUserIdProvider);
    await db.captureDao.insertCapture(CapturesCompanion(
      title: Value(normalizedTitle),
      notes: Value(notes),
      captureSource: const Value('manual'),
      userId: Value(userId),
      createdAt: Value(now),
      updatedAt: Value(now),
    ));
  }
}
