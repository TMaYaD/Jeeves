package loonyb.`in`.jeeves

import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.prompt.Generation
import com.google.mlkit.genai.prompt.TextPart
import com.google.mlkit.genai.prompt.generateContentRequest
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Android's own built-in model, run by the system's AICore service.
 *
 * The only file in the app that imports ML Kit, so every other native file
 * still compiles and runs on a phone that has never heard of it.
 *
 * Two rules are load-bearing here and are not to be relaxed:
 *
 *  * [isReady] never starts a download. A phone that can run the model but has
 *    not fetched it answers false, and Jeeves shows nothing. Fetching the
 *    model is the system's decision, not this app's.
 *  * Nothing about what goes in or comes out is logged. The prompt carries the
 *    user's Capture text and the answer becomes their Outcome.
 */
class BuiltInModel {
    private val client = Generation.getClient()

    /** True only when the model can answer right now. */
    suspend fun isReady(): Boolean = client.checkStatus() == FeatureStatus.AVAILABLE

    /**
     * The model's answer, or null when it gave none within the cut-off.
     *
     * Eight seconds is the point where a user has stopped waiting: the row
     * says it is thinking, and a suggestion that arrives after they have moved
     * on is noise. A timed-out request is not retried here — the Dart side
     * treats it as "no suggestion".
     */
    suspend fun generate(prompt: String): String? {
        // No system instruction: it needs a newer model than most phones run,
        // and the prompt carries its own worked examples.
        val request = generateContentRequest(TextPart(prompt)) {
            temperature = 0.2f
            candidateCount = 1
            maxOutputTokens = 64
        }
        val response = withTimeoutOrNull(8_000L) { client.generateContent(request) }
        return response?.candidates?.firstOrNull()?.text
    }

    fun close() = client.close()
}
