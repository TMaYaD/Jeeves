package loonyb.`in`.jeeves

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The link rules, held to the same vector file the Dart check reads
 * (`app/test/fixtures/source_link_vectors.txt`), so the two implementations
 * cannot drift apart without a red test.
 *
 * Plain text rather than JSON because `org.json` is a stub in JVM unit tests.
 */
class SourceLinkVectorsTest {

    @Test
    fun `every allow line is allowed and every refuse line is refused`() {
        var checked = 0
        vectors().readLines().forEachIndexed { index, raw ->
            val line = raw.trim()
            if (line.isEmpty() || line.startsWith("#")) return@forEachIndexed
            val parts = line.split('\t')
            assertEquals("line ${index + 1} is not <verdict><TAB><link>", 2, parts.size)
            val verdict = parts[0]
            val link = parts[1]
            val refused = try {
                PushedCaptureRequest.checkLink(link)
                false
            } catch (error: IllegalArgumentException) {
                true
            }
            assertEquals("line ${index + 1}: $link", verdict == "refuse", refused)
            checked++
        }
        assertTrue("no vectors were read", checked > 0)
    }

    @Test
    fun `a link at the length limit is accepted, and over it is refused`() {
        val prefix = "https://example.com/"
        val atLimit = prefix + "a".repeat(PushedCaptureRequest.MAX_LINK_LENGTH - prefix.length)
        assertEquals(PushedCaptureRequest.MAX_LINK_LENGTH, atLimit.length)
        PushedCaptureRequest.checkLink(atLimit)

        val overLimit = prefix +
            "a".repeat(PushedCaptureRequest.MAX_LINK_LENGTH - prefix.length + 1)
        try {
            PushedCaptureRequest.checkLink(overLimit)
            throw AssertionError("expected the link over the limit to be refused")
        } catch (error: IllegalArgumentException) {
            assertEquals(
                "field link is over ${PushedCaptureRequest.MAX_LINK_LENGTH} characters",
                error.message,
            )
        }
    }

    /** The vector file, found from wherever Gradle runs the tests. */
    private fun vectors(): File {
        val start = System.getProperty("user.dir")
            ?: throw AssertionError("no working directory to find the vectors from")
        var directory: File? = File(start).absoluteFile
        while (directory != null) {
            val candidate = File(directory, "app/test/fixtures/source_link_vectors.txt")
            if (candidate.isFile) return candidate
            directory = directory.parentFile
        }
        throw AssertionError("could not find app/test/fixtures/source_link_vectors.txt")
    }
}
