/// Sends the Captures that were typed earlier and never left the device (#1597).
///
/// The Captures and their fields come from `SyncHostService.unsentCaptures`,
/// which reads state rather than remembering a run: authoring one gives its
/// `created_at` a real clock, so the next activation does not find it again.
///
/// **The clock is the Capture's creation time, not now.** What is sent is what
/// the Capture said when it was made, as far as this device still knows. Any
/// edit, clarification or deletion made since, on this device or another, is
/// later than that and wins, including one that arrives after this pass.
///
/// **Except when the creation time is at or past the current clock** (the device
/// clock was wrong). It is then sent at the current clock, which also beats an
/// edit or deletion made elsewhere before this pass and not yet pulled.
///
/// **This is not a second initial upload.** That one sends whole records at the
/// current time, so run again it would overwrite a newer edit, or assert a null
/// `clarified_at` over a Capture another device had clarified.
library;

import 'dart:developer' as developer;
import 'dart:math' show max;

import 'collection_codecs.dart' show capturesCollection;
import 'envelope.dart' show SyncRejection;
import 'hlc.dart';
import 'host/sync_host_service.dart' show UnsentCapture;
import 'sync_client.dart';

/// What one pass did.
class UnsentCaptureUploadReport {
  const UnsentCaptureUploadReport({
    required this.sentCount,
    required this.refusedCount,
  });

  final int sentCount;
  final int refusedCount;
}

/// Author [readUnsentCaptures]'s result through [gtdClient].
///
/// A creation time at or past the current clock is sent at the current clock
/// instead, so that later edits still win (see the library comment for what it
/// costs). One at or before the epoch is sent one millisecond after it: a wall
/// time of zero is the seeder's floor, which would read as never sent for ever.
///
/// [isCancelled] is asked as each Capture's op is committed, so a sign-out stops
/// the pass with nothing more queued or claimed for the old account, even one
/// that lands while the op is being built.
///
/// A refused Capture is logged and stays unsent; the next activation retries it.
Future<UnsentCaptureUploadReport> runUnsentCaptureUpload({
  required Future<List<UnsentCapture>> Function() readUnsentCaptures,
  required Hlc Function() mintClock,
  required SyncClient gtdClient,
  bool Function()? isCancelled,
}) async {
  final now = mintClock();
  var sent = 0;
  var refused = 0;
  for (final capture in await readUnsentCaptures()) {
    try {
      await gtdClient.capture(
        collection: capturesCollection,
        entityId: capture.entityId,
        fields: capture.fields,
        clock: capture.createdAtMs < now.wallMs
            ? Hlc(max(capture.createdAtMs, 1), 0, now.memberIdHex)
            : now,
        isCancelled: isCancelled,
      );
      sent++;
    } on AuthoringCancelled {
      break;
    } on SyncRejection catch (rejection) {
      refused++;
      developer.log(
        'unsent Capture refused; left for the next activation',
        name: 'jeeves.sync.unsent_capture_upload',
        level: 900, // WARNING
        error: '${capture.entityId}: '
            '${rejection.reason.code}: ${rejection.message}',
      );
    }
  }
  return UnsentCaptureUploadReport(sentCount: sent, refusedCount: refused);
}
