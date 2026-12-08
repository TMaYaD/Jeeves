package loonyb.`in`.jeeves

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.net.Uri
import java.io.IOException
import java.time.Instant
import java.util.UUID

/**
 * Lets another app on the phone put a Capture in the Jeeves Inbox in the
 * background, with no screen and without Jeeves running:
 * `content://loonyb.in.jeeves.captures/inbox`.
 *
 * A `ContentProvider` rather than an activity or a broadcast because a message
 * watcher is almost always in the background: since Android 10 a background app
 * may not start another app's activity, and a broadcast can neither tell the
 * sender it was refused nor, before Android 14, say who sent it. An insert here
 * returns only once the Capture is safely on disk, or throws with the reason,
 * and Android has already verified which package is calling.
 *
 * The file goes into the share target's queue (`filesDir/share_inbox`), and the
 * Dart drain turns it into a Capture. `docs/PUSH_CAPTURE.md` is the contract.
 *
 * There is nothing to read: `query`, `update` and `delete` are refused, and
 * [getType] returns null.
 */
class PushedCaptureProvider : ContentProvider() {

    /** Nothing to set up: the provider runs at every start of Jeeves. */
    override fun onCreate(): Boolean = true

    override fun insert(uri: Uri, values: ContentValues?): Uri {
        if (uri.pathSegments != listOf(INBOX_PATH)) {
            throw IllegalArgumentException("unknown address")
        }
        // Android names the caller, so the duplicate rule's "same app" is the
        // real app and one app cannot block another's Captures by sending its
        // ids first. A caller Android will not name is refused.
        val senderPackage = callingPackage
            ?: throw SecurityException("Android names no calling package")
        val supplied = values ?: throw IllegalArgumentException("no values")

        val fields = mutableMapOf<String, Any?>()
        for (key in supplied.keySet()) {
            fields[key] = supplied.get(key)
        }
        // Every field rule lives in PushedCaptureRequest, which is plain Kotlin
        // and unit-tested on the JVM.
        val request = PushedCaptureRequest.parse(fields)

        val queue = PendingCaptureQueue(context!!.filesDir)
        val pushId = UUID.randomUUID().toString()
        // What Android calls the sending app, asked now, while the caller is
        // talking to Jeeves: from Android 11 another app's package is visible
        // only for as long as that app is interacting with this provider, and
        // the user's other Devices may not have the app at all. A lookup that
        // fails leaves no label; it never refuses the push.
        val senderLabel = try {
            val packageManager = context!!.packageManager
            SenderLabel.clean(
                packageManager.getApplicationLabel(
                    packageManager.getApplicationInfo(senderPackage, 0),
                ),
            )
        } catch (error: Exception) {
            null
        }
        // Android calls a provider on several threads at once, so counting and
        // writing have to be one step: an app sending in parallel would
        // otherwise pass the limit by however many sends were in flight.
        synchronized(insertLock) {
            if (queue.countPendingFor(senderPackage) >= MAX_PENDING_PER_APP) {
                throw IllegalStateException("queue is full for this app")
            }
            try {
                queue.write(
                    queue.pushFileName(senderPackage, pushId),
                    request.toJson(pushId, Instant.now().toString(), senderPackage, senderLabel),
                )
            } catch (error: IOException) {
                // An IOException cannot cross a binder call as itself.
                throw IllegalStateException("could not queue the Capture", error)
            }
        }
        // The same address it was given, whether or not the id was seen before:
        // the sender learns nothing about the Inbox.
        return uri
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor = throw UnsupportedOperationException("there is nothing to read")

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = throw UnsupportedOperationException("a pushed Capture cannot be updated")

    override fun delete(
        uri: Uri,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = throw UnsupportedOperationException("a pushed Capture cannot be deleted")

    override fun getType(uri: Uri): String? = null

    private companion object {
        const val INBOX_PATH = "inbox"

        /**
         * Guards the count-then-write above. A process-wide lock, because the
         * provider is one instance per process and the files it counts are the
         * process's own.
         */
        val insertLock = Any()

        /**
         * How many of one app's sends may wait for the drain. The next one is
         * refused until Jeeves has been opened, so a faulty or hostile app
         * cannot fill the phone or use up another app's share.
         */
        const val MAX_PENDING_PER_APP = 1_000
    }
}
