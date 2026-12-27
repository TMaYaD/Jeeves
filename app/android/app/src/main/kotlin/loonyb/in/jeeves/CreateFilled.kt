package loonyb.`in`.jeeves

/**
 * Create a document with [create], then fill it with [fill].
 *
 * If [fill] fails, the document is removed with [discard] before the failure
 * is rethrown, so a failed first write normally leaves nothing under the
 * name. A file left half-written is one the next setup reads as whole: an
 * empty or partial `folder.json` refuses the folder to every device, and a
 * partial `member.json` refuses this one.
 *
 * The removal is best-effort. A failure of [discard] itself is added to the
 * original failure as suppressed; the original is the one reported, because
 * it is the one that says what went wrong. The document then stays, and the
 * next setup reads it as whole.
 *
 * Plain Kotlin over a document of any type, with no Android types in it, so
 * the order of the steps is testable on the JVM.
 */
internal fun <D> createFilled(create: () -> D, fill: (D) -> Unit, discard: (D) -> Unit): D {
    val document = create()
    try {
        fill(document)
    } catch (failure: Throwable) {
        try {
            discard(document)
        } catch (cleanup: Throwable) {
            failure.addSuppressed(cleanup)
        }
        throw failure
    }
    return document
}
