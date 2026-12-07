package loonyb.`in`.jeeves

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The name Android gives the app that pushed a Capture, cleaned to one line of
 * at most 80 characters — the same shape `app_name` is held to, applied to a
 * value the sender did not choose.
 */
class SenderLabelTest {

    @Test
    fun `a plain label is kept, trimmed`() {
        assertEquals("Mail", SenderLabel.clean("  Mail  "))
    }

    @Test
    fun `no label is null`() {
        assertNull(SenderLabel.clean(null))
    }

    @Test
    fun `a blank label is null`() {
        assertNull(SenderLabel.clean(""))
        assertNull(SenderLabel.clean("   "))
    }

    @Test
    fun `a label over 80 UTF-16 units is null`() {
        assertEquals(80, SenderLabel.clean("a".repeat(80))!!.length)
        assertNull(SenderLabel.clean("a".repeat(81)))
    }

    @Test
    fun `a label with a line break is null`() {
        assertNull(SenderLabel.clean("Mail\nWatcher"))
        assertNull(SenderLabel.clean("Mail\rWatcher"))
        assertNull(SenderLabel.clean("Mail\tWatcher"))
    }

    @Test
    fun `a label with a C1 control character is null`() {
        // U+0085 is a line break that is not a control character in every
        // language's eyes; U+009F closes the C1 range.
        assertNull(SenderLabel.clean("Mail\u0085Watcher"))
        assertNull(SenderLabel.clean("Mail\u009FWatcher"))
    }

    @Test
    fun `a label with a line or paragraph separator is null`() {
        assertNull(SenderLabel.clean("Mail\u2028Watcher"))
        assertNull(SenderLabel.clean("Mail\u2029Watcher"))
    }

    @Test
    fun `an emoji label is kept`() {
        assertEquals("Mail \uD83D\uDCEC", SenderLabel.clean("Mail \uD83D\uDCEC"))
    }
}
