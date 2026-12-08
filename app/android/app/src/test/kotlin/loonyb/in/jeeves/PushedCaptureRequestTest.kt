package loonyb.`in`.jeeves

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File

/**
 * Every rule the push contract puts on a field, and the queue file the Dart
 * drain reads.
 *
 * The full example is asserted against the very fixture the Dart side is held
 * to (`app/test/fixtures/share_inbox/pushed_full.json`), so the Kotlin writer
 * and the Dart reader cannot drift apart.
 */
class PushedCaptureRequestTest {

    private fun parse(vararg fields: Pair<String, Any?>): PushedCaptureRequest =
        PushedCaptureRequest.parse(mapOf(*fields))

    private fun refusal(vararg fields: Pair<String, Any?>): String =
        try {
            parse(*fields)
            fail("expected the send to be refused")
            ""
        } catch (error: IllegalArgumentException) {
            error.message ?: ""
        }

    // --- text ----------------------------------------------------------------

    @Test
    fun `text is required`() {
        assertEquals("field text is required", refusal())
        assertEquals("field text is required", refusal("notes" to "By Friday"))
    }

    @Test
    fun `blank text is refused`() {
        assertEquals("field text is blank", refusal("text" to "   "))
    }

    @Test
    fun `text that is only control characters is refused`() {
        assertEquals("field text is blank", refusal("text" to "\u0000\u0007\u007F"))
    }

    @Test
    fun `text is trimmed, and keeps newlines, tabs and carriage returns`() {
        val request = parse("text" to "  line one\nline\ttwo\r\n  ")
        assertEquals("line one\nline\ttwo", request.text)
    }

    @Test
    fun `the C1 control characters are removed from text and notes`() {
        // U+0080 to U+009F are control characters too, and U+0085 is a line
        // break: a sender must not be able to smuggle one through.
        assertEquals("ab", parse("text" to "a\u0085b").text)
        assertEquals("ab", parse("text" to "a\u009Fb").text)
        assertEquals(
            "ab",
            parse("text" to "Buy milk", "notes" to "a\u0085b").notes,
        )
    }

    @Test
    fun `text at the limit is accepted, and over it is refused`() {
        assertEquals(10_000, parse("text" to "a".repeat(10_000)).text.length)
        assertEquals(
            "field text is over 10000 characters",
            refusal("text" to "a".repeat(10_001)),
        )
    }

    // --- notes ---------------------------------------------------------------

    @Test
    fun `notes are optional, and blank counts as absent`() {
        assertNull(parse("text" to "Buy milk").notes)
        assertNull(parse("text" to "Buy milk", "notes" to "   ").notes)
        assertEquals(
            "By Friday",
            parse("text" to "Buy milk", "notes" to " By Friday ").notes,
        )
    }

    @Test
    fun `notes at the limit are accepted, and over it are refused`() {
        assertEquals(
            20_000,
            parse("text" to "Buy milk", "notes" to "a".repeat(20_000)).notes!!.length,
        )
        assertEquals(
            "field notes is over 20000 characters",
            refusal("text" to "Buy milk", "notes" to "a".repeat(20_001)),
        )
    }

    // --- app_name ------------------------------------------------------------

    @Test
    fun `app_name is optional, one line, and 80 characters at most`() {
        assertNull(parse("text" to "Buy milk").appName)
        assertNull(parse("text" to "Buy milk", "app_name" to "  ").appName)
        assertEquals(
            "Mail Watcher",
            parse("text" to "Buy milk", "app_name" to " Mail Watcher ").appName,
        )
        assertEquals(
            80,
            parse("text" to "Buy milk", "app_name" to "a".repeat(80)).appName!!.length,
        )
        assertEquals(
            "field app_name is over 80 characters",
            refusal("text" to "Buy milk", "app_name" to "a".repeat(81)),
        )
    }

    @Test
    fun `a control character in app_name is refused`() {
        assertEquals(
            "field app_name has a control character",
            refusal("text" to "Buy milk", "app_name" to "Mail\nWatcher"),
        )
        assertEquals(
            "field app_name has a control character",
            refusal("text" to "Buy milk", "app_name" to "Mail\u0000Watcher"),
        )
    }

    @Test
    fun `a C1 control character in app_name is refused`() {
        // U+0085 is a control character and a line break, so this name would
        // not be one line.
        assertEquals(
            "field app_name has a control character",
            refusal("text" to "Buy milk", "app_name" to "Mail\u0085Watcher"),
        )
        assertEquals(
            "field app_name has a control character",
            refusal("text" to "Buy milk", "app_name" to "Mail\u009FWatcher"),
        )
    }

    @Test
    fun `a line or paragraph separator in app_name is refused`() {
        // Not control characters, and still line breaks: the name must be one
        // line, and the next story displays it.
        assertEquals(
            "field app_name has a control character",
            refusal("text" to "Buy milk", "app_name" to "Mail\u2028Watcher"),
        )
        assertEquals(
            "field app_name has a control character",
            refusal("text" to "Buy milk", "app_name" to "Mail\u2029Watcher"),
        )
    }

    // --- id ------------------------------------------------------------------

    @Test
    fun `id is optional, used exactly as given, and blank is refused`() {
        assertNull(parse("text" to "Buy milk").itemId)
        assertEquals(" m-123 ", parse("text" to "Buy milk", "id" to " m-123 ").itemId)
        assertEquals("field id is blank", refusal("text" to "Buy milk", "id" to "   "))
        assertEquals(
            512,
            parse("text" to "Buy milk", "id" to "a".repeat(512)).itemId!!.length,
        )
        assertEquals(
            "field id is over 512 characters",
            refusal("text" to "Buy milk", "id" to "a".repeat(513)),
        )
    }

    // --- whole UTF-16 --------------------------------------------------------

    @Test
    fun `an unpaired surrogate in id is refused`() {
        // The UTF-8 encoder turns a lone surrogate into `?`, so two different
        // item ids could become one Capture id.
        assertEquals(
            "field id has an unpaired surrogate",
            refusal("text" to "Buy milk", "id" to "\uD800"),
        )
        assertEquals(
            "field id has an unpaired surrogate",
            refusal("text" to "Buy milk", "id" to "m-\uDC00"),
        )
    }

    @Test
    fun `an unpaired surrogate in text is refused`() {
        assertEquals(
            "field text has an unpaired surrogate",
            refusal("text" to "Buy \uD800 milk"),
        )
    }

    @Test
    fun `an unpaired surrogate is refused by field name in every field`() {
        assertEquals(
            "field notes has an unpaired surrogate",
            refusal("text" to "Buy milk", "notes" to "By \uD800 Friday"),
        )
        assertEquals(
            "field app_name has an unpaired surrogate",
            refusal("text" to "Buy milk", "app_name" to "Mail \uD800 Watcher"),
        )
        assertEquals(
            "field link has an unpaired surrogate",
            refusal("text" to "Buy milk", "link" to "https://example.com/\uD800"),
        )
    }

    @Test
    fun `a whole surrogate pair is kept`() {
        // U+1F600 is a high surrogate followed by a low one, and is fine.
        val request = parse("text" to "Buy \uD83D\uDE00 milk", "id" to "m-\uD83D\uDE00")
        assertEquals("Buy \uD83D\uDE00 milk", request.text)
        assertEquals("m-\uD83D\uDE00", request.itemId)
    }

    // --- shape ---------------------------------------------------------------

    @Test
    fun `an unknown field is refused by name`() {
        assertEquals("unknown field subject", refusal("text" to "Buy milk", "subject" to "Hi"))
    }

    @Test
    fun `a value that is not a string is refused by name`() {
        assertEquals("field notes is not a string", refusal("text" to "Buy milk", "notes" to 42))
        assertEquals("field text is not a string", refusal("text" to 42))
        assertEquals("field link is not a string", refusal("text" to "Buy milk", "link" to null))
    }

    @Test
    fun `a refusal message never repeats the value it refused`() {
        val message = linkRefusal("https://user:hunter2@example.com")
        assertEquals("field link carries a user name or password", message)
        assertFalse(message.contains("hunter2"))
    }

    // --- links ---------------------------------------------------------------

    private fun linkRefusal(link: String): String = refusal("text" to "Buy milk", "link" to link)

    @Test
    fun `web, chat, mail and phone links are accepted`() {
        for (link in listOf(
            "https://mail.example.com/m/123",
            "http://example.com",
            "slack://channel?team=T1&id=C1",
            "mailto:a@example.com",
            "tel:+911234567890",
        )) {
            assertEquals(link, parse("text" to "Buy milk", "link" to link).link)
        }
    }

    @Test
    fun `every scheme that reaches inside the phone is refused, in any case`() {
        for (scheme in listOf(
            "intent",
            "android-app",
            "android.resource",
            "file",
            "content",
            "javascript",
            "vbscript",
            "data",
            "blob",
            "about",
            "jar",
        )) {
            assertEquals(
                "field link uses the refused scheme $scheme",
                linkRefusal("$scheme://something"),
            )
        }
        assertEquals(
            "field link uses the refused scheme intent",
            linkRefusal("InTeNt://something"),
        )
    }

    @Test
    fun `a relative link is refused`() {
        assertEquals("field link is not absolute", linkRefusal("/inbox/123"))
        assertEquals("field link is not absolute", linkRefusal("example.com/m/123"))
    }

    @Test
    fun `a web link needs a host`() {
        assertEquals("field link has no host", linkRefusal("https:///path"))
        // `java.net.URI` refuses this one outright, so it never reaches the
        // host rule — refused either way, which is what the rule is for.
        assertEquals("field link is not a URI", linkRefusal("http://"))
    }

    @Test
    fun `a web link may not carry a user name or password`() {
        assertEquals(
            "field link carries a user name or password",
            linkRefusal("https://bank.com@evil.example"),
        )
        assertEquals(
            "field link carries a user name or password",
            linkRefusal("https://user:secret@example.com"),
        )
    }

    @Test
    fun `a space, a newline or a non-ASCII character is refused`() {
        assertEquals(
            "field link has a character outside printable ASCII",
            linkRefusal("https://example.com/a b"),
        )
        assertEquals(
            "field link has a character outside printable ASCII",
            linkRefusal("https://example.com/a\nb"),
        )
        assertEquals(
            "field link has a character outside printable ASCII",
            linkRefusal("https://exämple.com"),
        )
    }

    @Test
    fun `a link at 2048 characters is accepted`() {
        val atLimit = "https://example.com/" + "a".repeat(2_048 - 20)
        assertEquals(2_048, atLimit.length)
        assertEquals(atLimit, parse("text" to "Buy milk", "link" to atLimit).link)
    }

    @Test
    fun `a link over 2048 characters is refused`() {
        val long = "https://example.com/" + "a".repeat(2_048)
        assertEquals("field link is over 2048 characters", linkRefusal(long))
    }

    @Test
    fun `a link that is not a URI is refused`() {
        // Printable ASCII, so it passes rule 1 and fails rule 2.
        assertEquals("field link is not a URI", linkRefusal("https://example.com/%zz"))
    }

    // --- the queue file ------------------------------------------------------

    @Test
    fun `the full example writes the fixture the Dart reader is held to`() {
        val request = parse(
            "text" to "Reply to Priya about the lease",
            "notes" to "She needs an answer by Friday",
            "link" to "https://mail.example.com/m/123",
            "app_name" to "Mail Watcher",
            "id" to "m-123",
        )
        val json = request.toJson(
            pushId = "55555555-5555-4555-8555-555555555555",
            receivedAt = "2026-12-05T08:00:00Z",
            senderPackage = "com.example.mailwatcher",
            senderLabel = null,
        )
        assertEquals(fixture("pushed_full.json"), json)
    }

    @Test
    fun `a text-only push writes every key, with null for what it left out`() {
        val json = parse("text" to "Buy milk").toJson(
            pushId = "66666666-6666-4666-8666-666666666666",
            receivedAt = "2026-12-05T08:01:00Z",
            senderPackage = "com.example.mailwatcher",
            senderLabel = null,
        )
        assertEquals(fixture("pushed_text_only.json"), json)
    }

    @Test
    fun `the name Android gave the sender is written as senderLabel`() {
        val request = parse(
            "text" to "Reply to Priya about the lease",
            "notes" to "She needs an answer by Friday",
            "link" to "https://mail.example.com/m/123",
            "app_name" to "Mail Watcher",
            "id" to "m-123",
        )
        val json = request.toJson(
            pushId = "55555555-5555-4555-8555-555555555555",
            receivedAt = "2026-12-05T08:00:00Z",
            senderPackage = "com.example.mailwatcher",
            senderLabel = "Mail",
        )
        assertEquals(fixture("pushed_with_sender_label.json"), json)
    }

    @Test
    fun `a senderLabel that is not a plain label is escaped`() {
        val json = parse("text" to "Buy milk").toJson(
            pushId = "p",
            receivedAt = "2026-12-05T08:00:00Z",
            senderPackage = "com.example.mailwatcher",
            senderLabel = "say \"hi\"\\",
        )
        assertTrue(
            "unexpected encoding: $json",
            json.contains("\"senderLabel\":\"say \\\"hi\\\"\\\\\""),
        )
    }

    @Test
    fun `a quote, a backslash and a newline are escaped`() {
        val json = parse("text" to "say \"hi\"\\ then\nleave").toJson(
            pushId = "p",
            receivedAt = "2026-12-05T08:00:00Z",
            senderPackage = "com.example.mailwatcher",
            senderLabel = null,
        )
        assertTrue(
            "unexpected encoding: $json",
            json.contains("\"text\":\"say \\\"hi\\\"\\\\ then\\nleave\""),
        )
    }

    /** The pinned fixture, found from wherever Gradle runs the tests. */
    private fun fixture(name: String): String {
        val start = System.getProperty("user.dir")
            ?: throw AssertionError("no working directory to find the fixture from")
        var directory: File? = File(start).absoluteFile
        while (directory != null) {
            val candidate = File(directory, "app/test/fixtures/share_inbox/$name")
            if (candidate.isFile) return candidate.readText().trim()
            directory = directory.parentFile
        }
        throw AssertionError("could not find app/test/fixtures/share_inbox/$name")
    }
}
