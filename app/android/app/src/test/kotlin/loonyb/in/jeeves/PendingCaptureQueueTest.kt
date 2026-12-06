package loonyb.`in`.jeeves

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** The queue folder both native callers write into, and the per-app count. */
class PendingCaptureQueueTest {

    private fun queue(): Pair<PendingCaptureQueue, File> {
        val filesDir = Files.createTempDirectory("pending_capture_queue").toFile()
        return PendingCaptureQueue(filesDir) to filesDir
    }

    private fun inbox(filesDir: File) = File(filesDir, "share_inbox")

    @Test
    fun `a written file is in the inbox, and no temporary file is left behind`() {
        val (queue, filesDir) = queue()

        queue.write("share-1.json", """{"version":1}""")

        val written = File(inbox(filesDir), "share-1.json")
        assertTrue(written.isFile)
        assertEquals("""{"version":1}""", written.readText())
        assertEquals(listOf("share-1.json"), inbox(filesDir).list()!!.sorted())
        assertFalse(inbox(filesDir).list()!!.any { it.endsWith(".tmp") })
    }

    @Test
    fun `a failed publish leaves no temporary file behind`() {
        val (queue, filesDir) = queue()
        val inbox = inbox(filesDir)
        inbox.mkdirs()
        // A directory where the published file should go makes the rename fail.
        File(inbox, "share-1.json").mkdirs()

        val failed = try {
            queue.write("share-1.json", "{}")
            false
        } catch (error: java.io.IOException) {
            true
        }

        assertTrue("expected the publish to fail", failed)
        assertFalse(inbox.list()!!.any { it.endsWith(".tmp") })
    }

    @Test
    fun `a failed write leaves no temporary file behind`() {
        val (queue, filesDir) = queue()
        val inbox = inbox(filesDir)
        inbox.mkdirs()
        // A directory where the temporary file should go makes opening the
        // sink throw, so the write fails after the folder was made. A `.tmp`
        // is neither counted against a sending app's limit nor drained, so one
        // left behind here would sit in the queue for ever.
        File(inbox, "share-1.json.tmp").mkdirs()

        val failed = try {
            queue.write("share-1.json", "{}")
            false
        } catch (error: java.io.IOException) {
            true
        }

        assertTrue("expected the write to fail", failed)
        assertEquals(emptyList<String>(), inbox.list()!!.toList())
    }

    @Test
    fun `the count for one app does not include another app's files`() {
        val (queue, _) = queue()
        queue.write(queue.pushFileName("com.foo", "push-1"), "{}")
        queue.write(queue.pushFileName("com.foo", "push-2"), "{}")
        queue.write(queue.pushFileName("com.foo.bar", "push-3"), "{}")
        queue.write("share-1.json", "{}")

        assertEquals(2, queue.countPendingFor("com.foo"))
        assertEquals(1, queue.countPendingFor("com.foo.bar"))
        assertEquals(0, queue.countPendingFor("com.foobar"))
        assertEquals(0, queue.countPendingFor("com.other"))
    }

    @Test
    fun `a temporary file is not counted as waiting`() {
        val (queue, filesDir) = queue()
        queue.write(queue.pushFileName("com.foo", "push-1"), "{}")
        File(inbox(filesDir), queue.pushFileName("com.foo", "push-2") + ".tmp")
            .writeText("{}")

        assertEquals(1, queue.countPendingFor("com.foo"))
    }

    @Test
    fun `an app with no queue folder has nothing waiting`() {
        val (queue, _) = queue()
        assertEquals(0, queue.countPendingFor("com.foo"))
    }
}
