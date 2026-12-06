package loonyb.`in`.jeeves

import java.io.File
import java.io.FileOutputStream
import java.io.IOException

/**
 * The folder the native side queues Captures in for the Dart drain
 * (`filesDir/share_inbox`), and the one way a file gets into it.
 *
 * Two callers write here and nothing else does: [ShareReceiverActivity] for a
 * share, and [PushedCaptureProvider] for a Capture another app pushed in. Both
 * go through [write], so a queued file is durable before either caller reports
 * success — written to `.tmp`, fsynced, then renamed, so a process killed
 * anywhere in between leaves either the old state or the whole file, never a
 * half-written one the drain would have to guess about.
 *
 * Plain Kotlin over [java.io.File]: no Android imports, so the rules are
 * testable on the JVM.
 */
class PendingCaptureQueue(private val filesDir: File) {

    private val inbox: File get() = File(filesDir, INBOX_DIRECTORY)

    /**
     * Publishes [contents] as `share_inbox/<fileName>`, durably.
     *
     * Throws [IOException] when the file cannot be written or published; no
     * `.tmp` file is left behind in either case.
     */
    fun write(fileName: String, contents: String) {
        val directory = inbox
        directory.mkdirs()
        val temporary = File(directory, "$fileName.tmp")
        try {
            FileOutputStream(temporary).use { sink ->
                sink.write(contents.toByteArray(Charsets.UTF_8))
                sink.fd.sync()
            }
            if (!temporary.renameTo(File(directory, fileName))) {
                throw IOException("could not publish pending capture")
            }
        } finally {
            // A `.tmp` is neither counted against a sending app's limit nor
            // drained, so one left behind by a write or an fsync that threw
            // would sit in the queue for ever. After a successful rename there
            // is nothing at this path, and `delete` then does nothing.
            temporary.delete()
        }
    }

    /** The file name a push from [senderPackage] is queued under. */
    fun pushFileName(senderPackage: String, pushId: String): String =
        "push-$senderPackage-$pushId.json"

    /**
     * How many of [senderPackage]'s pushes are still waiting for the drain.
     *
     * A package name cannot contain `-`, so the `push-<package>-` prefix is
     * exact: `com.foo` never counts `com.foo.bar`'s files.
     */
    fun countPendingFor(senderPackage: String): Int {
        val prefix = "push-$senderPackage-"
        return inbox.listFiles()
            ?.count { it.isFile && it.name.startsWith(prefix) && it.name.endsWith(".json") }
            ?: 0
    }

    companion object {
        const val INBOX_DIRECTORY = "share_inbox"
    }
}
