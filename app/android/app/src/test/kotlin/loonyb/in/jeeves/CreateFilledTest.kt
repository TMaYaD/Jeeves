package loonyb.`in`.jeeves

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.file.Files

/**
 * Creating a document and then filling it: a failed fill is cleaned up before
 * the failure is reported, because a half-written file is one the next setup
 * reads as whole. The clean-up is best-effort, so a removal that fails is
 * reported alongside the original failure instead of replacing it.
 *
 * The document is a real file in a real temporary directory, so the rules are
 * asserted on the file system rather than on a stand-in.
 */
class CreateFilledTest {

    private fun directory(): File = Files.createTempDirectory("create_filled").toFile()

    /**
     * The document as the storage provider hands it over: already created, and
     * still empty. The provider makes the document before the first write is
     * attempted, so a test that starts from a name that is not on disk proves
     * nothing about the clean-up.
     */
    private fun createdByProvider(file: File): File = file.apply { check(createNewFile()) }

    /** The failure [block] raised, or a failed assertion when it raised none. */
    private fun failureFrom(block: () -> Unit): IOException = try {
        block()
        throw AssertionError("expected the write to fail")
    } catch (error: IOException) {
        error
    }

    @Test
    fun `a fill that fails part-way leaves no file, and the fill's error is the one thrown`() {
        val file = File(directory(), "folder.json")
        val failure = IOException("disk full")

        val thrown = failureFrom {
            createFilled<File>(
                create = { createdByProvider(file) },
                fill = { document ->
                    document.writeText("{\"version\":1")
                    throw failure
                },
                discard = { document -> document.delete() },
            )
        }

        assertSame(failure, thrown)
        assertFalse("the half-written file was left behind", file.exists())
    }

    @Test
    fun `a fill that cannot open the document leaves no file`() {
        val file = File(directory(), "member.json")

        val thrown = failureFrom {
            createFilled<File>(
                create = { createdByProvider(file) },
                fill = { throw IOException("could not open member.json for writing") },
                discard = { document -> document.delete() },
            )
        }

        assertEquals("could not open member.json for writing", thrown.message)
        assertFalse("the file was left behind", file.exists())
    }

    @Test
    fun `a discard that also fails still reports the fill's error`() {
        val file = File(directory(), "folder.json")
        val failure = IOException("disk full")
        val cleanupFailure = IOException("the storage provider refused the delete")

        val thrown = failureFrom {
            createFilled<File>(
                create = { createdByProvider(file) },
                fill = { throw failure },
                discard = { throw cleanupFailure },
            )
        }

        assertSame(failure, thrown)
        assertEquals(listOf(cleanupFailure), thrown.suppressed.toList())
    }

    @Test
    fun `a fill that succeeds keeps the file and its bytes`() {
        val file = File(directory(), "folder.json")
        var discarded = false

        val created = createFilled(
            create = { createdByProvider(file) },
            fill = { document -> document.writeText("{\"version\":1}") },
            discard = { discarded = true },
        )

        assertEquals(file, created)
        assertEquals("{\"version\":1}", file.readText())
        assertFalse("the file was discarded", discarded)
    }
}
