package loonyb.`in`.jeeves

import java.net.URI
import java.net.URISyntaxException

/**
 * One Capture another Android app is asking Jeeves to keep, checked against the
 * contract in `docs/PUSH_CAPTURE.md`.
 *
 * Plain Kotlin with no Android imports, so every rule here is testable on the
 * JVM. [parse] is the whole of the field checking: a bad field refuses the
 * whole send, and nothing is shortened or dropped silently. Refusal messages
 * name the field and never repeat its value, so a caller's log cannot leak what
 * it sent.
 */
class PushedCaptureRequest private constructor(
    val text: String,
    val notes: String?,
    val link: String?,
    val appName: String?,
    val itemId: String?,
) {

    /**
     * The version-2 queue file for this push, in the key order the fixture in
     * `app/test/fixtures/share_inbox/pushed_full.json` pins. Every key is
     * always present; [itemId], [notes], [link], [appName] and [senderLabel] are
     * null when there is none.
     *
     * [senderLabel] is what Android called [senderPackage] at the moment the
     * push arrived — not the sender's `app_name`. A build from before it
     * existed reads a file without the key as no label.
     *
     * Written by hand rather than through `org.json`, whose key order is not
     * guaranteed: the Dart reader and this writer are held to one file, and that
     * only means something if the bytes are the same every time.
     */
    fun toJson(
        pushId: String,
        receivedAt: String,
        senderPackage: String,
        senderLabel: String?,
    ): String =
        buildString {
            append('{')
            append("\"version\":2")
            append(",\"pushId\":").append(jsonString(pushId))
            append(",\"receivedAt\":").append(jsonString(receivedAt))
            append(",\"senderPackage\":").append(jsonString(senderPackage))
            append(",\"itemId\":").append(jsonStringOrNull(itemId))
            append(",\"text\":").append(jsonString(text))
            append(",\"notes\":").append(jsonStringOrNull(notes))
            append(",\"link\":").append(jsonStringOrNull(link))
            append(",\"appName\":").append(jsonStringOrNull(appName))
            append(",\"senderLabel\":").append(jsonStringOrNull(senderLabel))
            append('}')
        }

    companion object {
        const val MAX_TEXT_LENGTH = 10_000
        const val MAX_NOTES_LENGTH = 20_000
        const val MAX_LINK_LENGTH = 2_048
        const val MAX_APP_NAME_LENGTH = 80
        const val MAX_ITEM_ID_LENGTH = 512

        private val KNOWN_FIELDS =
            setOf("text", "notes", "link", "app_name", "id")

        /**
         * Schemes that can start a hidden app component, read private files or
         * run script. Everything else is allowed: chat and mail apps use their
         * own (`slack:`, `tg:`, `mailto:`, `tel:`), so a fixed list of allowed
         * schemes would break the purpose of the feature.
         */
        private val REFUSED_SCHEMES = setOf(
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
        )

        /**
         * Checks every field of [values] and returns the Capture to queue.
         *
         * @throws IllegalArgumentException when a field is unknown, is not a
         *   string, is missing, is blank, or is over its limit.
         */
        fun parse(values: Map<String, Any?>): PushedCaptureRequest {
            for (key in values.keys) {
                if (key !in KNOWN_FIELDS) {
                    throw IllegalArgumentException("unknown field $key")
                }
            }
            val text = mutableMapOf<String, String>()
            for ((key, value) in values) {
                if (value !is String) {
                    throw IllegalArgumentException("field $key is not a string")
                }
                requireWholeUtf16(value, key)
                text[key] = value
            }

            val body = text["text"]
                ?: throw IllegalArgumentException("field text is required")
            val checkedText = cleanedText(body, "text", MAX_TEXT_LENGTH)
                ?: throw IllegalArgumentException("field text is blank")
            val checkedNotes = cleanedText(text["notes"], "notes", MAX_NOTES_LENGTH)
            val checkedLink = text["link"]?.trim()?.takeIf { it.isNotEmpty() }
                ?.also { checkLink(it) }
            val checkedAppName = checkAppName(text["app_name"])
            val checkedItemId = checkItemId(text["id"])

            return PushedCaptureRequest(
                text = checkedText,
                notes = checkedNotes,
                link = checkedLink,
                appName = checkedAppName,
                itemId = checkedItemId,
            )
        }

        /**
         * Refuses a value that is not well-formed UTF-16, by field name.
         *
         * The UTF-8 encoder turns an unpaired surrogate into `?`, so two
         * different values become the same bytes — and an item id that becomes
         * `?` would make two different items one Capture. A whole surrogate
         * pair (an emoji, say) is fine.
         */
        private fun requireWholeUtf16(value: String, field: String) {
            var index = 0
            while (index < value.length) {
                val unit = value[index]
                when {
                    Character.isHighSurrogate(unit) -> {
                        if (index + 1 >= value.length ||
                            !Character.isLowSurrogate(value[index + 1])
                        ) {
                            throw IllegalArgumentException(
                                "field $field has an unpaired surrogate",
                            )
                        }
                        index += 2
                    }
                    Character.isLowSurrogate(unit) -> throw IllegalArgumentException(
                        "field $field has an unpaired surrogate",
                    )
                    else -> index += 1
                }
            }
        }

        /**
         * Removes the control characters that are not newline, carriage return
         * or tab, trims, and applies the blank and length rules. Null when the
         * field is absent or blank.
         *
         * "Control character" is [Character.isISOControl], so the C1 range
         * U+0080 to U+009F goes as well — U+0085 in it is a line break.
         */
        private fun cleanedText(value: String?, field: String, limit: Int): String? {
            val cleaned = value
                ?.filter { character ->
                    !Character.isISOControl(character.code) ||
                        character == '\n' || character == '\r' || character == '\t'
                }
                ?.trim()
            if (cleaned.isNullOrEmpty()) return null
            if (cleaned.length > limit) {
                throw IllegalArgumentException("field $field is over $limit characters")
            }
            return cleaned
        }

        /**
         * One line, at most 80 characters, and no control character at all.
         *
         * The name is the sender's own word and the next story displays it, so
         * "one line" is enforced for every way a string can break a line:
         * [Character.isISOControl] covers U+0000 to U+001F, U+007F and the C1
         * range U+0080 to U+009F (U+0085 is a line break), and U+2028 and
         * U+2029 are line and paragraph separators that are not control
         * characters at all.
         */
        private fun checkAppName(value: String?): String? {
            val trimmed = value?.trim()
            if (trimmed.isNullOrEmpty()) return null
            if (trimmed.any {
                    Character.isISOControl(it.code) || it == '\u2028' || it == '\u2029'
                }
            ) {
                throw IllegalArgumentException("field app_name has a control character")
            }
            if (trimmed.length > MAX_APP_NAME_LENGTH) {
                throw IllegalArgumentException(
                    "field app_name is over $MAX_APP_NAME_LENGTH characters",
                )
            }
            return trimmed
        }

        /** Used exactly as given: no trimming, no cleaning. Blank is refused. */
        private fun checkItemId(value: String?): String? {
            if (value == null) return null
            if (value.isBlank()) {
                throw IllegalArgumentException("field id is blank")
            }
            if (value.length > MAX_ITEM_ID_LENGTH) {
                throw IllegalArgumentException(
                    "field id is over $MAX_ITEM_ID_LENGTH characters",
                )
            }
            return value
        }

        /**
         * The link rules. A link is stored so a later story can open it, so a
         * link that could start a hidden component, read a file or run script
         * must never reach the store.
         *
         * `internal` rather than private so the Android channel that opens a
         * stored link runs the very same rules again (a link also arrives by
         * sync, vault and import), and so one set of vectors can hold this and
         * the Dart check to the same answers.
         */
        internal fun checkLink(link: String) {
            if (link.length > MAX_LINK_LENGTH) {
                throw IllegalArgumentException(
                    "field link is over $MAX_LINK_LENGTH characters",
                )
            }
            // 1. Printable ASCII without spaces. An international host name has
            // to arrive in its `xn--` form, so look-alike letters cannot hide a
            // host.
            if (link.any { it.code < 0x21 || it.code > 0x7E }) {
                throw IllegalArgumentException(
                    "field link has a character outside printable ASCII",
                )
            }
            // 2. Parses, and is absolute.
            val uri = try {
                URI(link)
            } catch (error: URISyntaxException) {
                throw IllegalArgumentException("field link is not a URI")
            }
            if (!uri.isAbsolute) {
                throw IllegalArgumentException("field link is not absolute")
            }
            // 3. Not a scheme that can reach inside the phone.
            val scheme = uri.scheme.lowercase()
            if (scheme in REFUSED_SCHEMES) {
                throw IllegalArgumentException("field link uses the refused scheme $scheme")
            }
            // 4. A web link names a host and carries no credentials
            // (`https://bank.com@evil.example`).
            if (scheme == "http" || scheme == "https") {
                if (uri.host.isNullOrEmpty()) {
                    throw IllegalArgumentException("field link has no host")
                }
                if (uri.userInfo != null) {
                    throw IllegalArgumentException("field link carries a user name or password")
                }
            }
            // 5. Any other scheme is the sender's own business.
        }

        private fun jsonStringOrNull(value: String?): String =
            if (value == null) "null" else jsonString(value)

        private fun jsonString(value: String): String {
            val out = StringBuilder(value.length + 2)
            out.append('"')
            for (character in value) {
                when {
                    character == '"' -> out.append("\\\"")
                    character == '\\' -> out.append("\\\\")
                    character == '\n' -> out.append("\\n")
                    character == '\r' -> out.append("\\r")
                    character == '\t' -> out.append("\\t")
                    character.code < 0x20 ->
                        out.append("\\u").append(character.code.toString(16).padStart(4, '0'))
                    else -> out.append(character)
                }
            }
            out.append('"')
            return out.toString()
        }
    }
}
