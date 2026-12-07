package loonyb.`in`.jeeves

/**
 * The name Android gives the app that pushed a Capture, cleaned to one line of
 * at most 80 characters.
 *
 * The label is Android's, not the sender's word: it comes from the package
 * Android verified as the caller. It still has to be one line and short, because
 * Jeeves shows it beside a link, so it is held to the same shape `app_name` is
 * (docs/PUSH_CAPTURE.md).
 *
 * Plain Kotlin with no Android imports, so every rule here is testable on the
 * JVM. A label that breaks a rule is null, never a refusal: the push itself is
 * fine, Jeeves simply has no name to show for it.
 */
object SenderLabel {

    /** The most a label may be, in UTF-16 units — the `app_name` limit. */
    const val MAX_LENGTH = 80

    /**
     * The cleaned label, or null when there is none to show.
     *
     * "Control character" is [Character.isISOControl], so the C1 range U+0080
     * to U+009F goes as well — U+0085 in it is a line break — and U+2028 and
     * U+2029 are line and paragraph separators that are not control characters
     * at all.
     */
    fun clean(raw: CharSequence?): String? {
        val trimmed = raw?.toString()?.trim() ?: return null
        if (trimmed.isEmpty()) return null
        if (trimmed.length > MAX_LENGTH) return null
        for (character in trimmed) {
            if (Character.isISOControl(character.code) ||
                character == '\u2028' || character == '\u2029'
            ) {
                return null
            }
        }
        return trimmed
    }
}
