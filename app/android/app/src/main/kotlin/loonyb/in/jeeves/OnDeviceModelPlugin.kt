package loonyb.`in`.jeeves

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * The phone's built-in model, asked for by `lib/services/on_device_model.dart`.
 *
 * Channel: "jeeves/on_device_model".
 *
 *   isReady() -> Boolean
 *   generate({prompt}) -> String?    null when there is no answer
 *
 * Every answer is false or null on a phone that cannot run the model, and no
 * answer ever throws: a suggestion is an offer, and a phone without one must
 * clarify exactly as it did before.
 */
class OnDeviceModelPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null
    private var scope: CoroutineScope? = null
    private var model: BuiltInModel? = null
    private var inFlight: Job? = null
    private var pendingGenerate: MethodChannel.Result? = null
    private lateinit var appContext: Context

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).apply {
            setMethodCallHandler(this@OnDeviceModelPlugin)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        // A call still waiting answers null rather than hanging: its Dart
        // future would otherwise never complete.
        pendingGenerate?.success(null)
        pendingGenerate = null
        inFlight?.cancel()
        inFlight = null
        scope?.cancel()
        scope = null
        try {
            model?.close()
        } catch (error: Exception) {
            logFailure("close", error)
        }
        model = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isReady" -> isReady(result)
            "generate" -> generate(call, result)
            else -> result.notImplemented()
        }
    }

    private fun isReady(result: MethodChannel.Result) {
        val scope = scope
        if (scope == null || !supported()) {
            result.success(false)
            return
        }
        scope.launch {
            val ready = try {
                model().isReady()
            } catch (error: Exception) {
                logFailure("isReady", error)
                false
            }
            result.success(ready)
        }
    }

    private fun generate(call: MethodCall, result: MethodChannel.Result) {
        val scope = scope
        val prompt = call.argument<String>("prompt")
        if (scope == null || prompt == null || !supported()) {
            result.success(null)
            return
        }
        // One request at a time. The call before this one is abandoned and
        // answers null, so an answer nobody is waiting for is never generated
        // and no Dart future is left open.
        inFlight?.cancel()
        pendingGenerate?.success(null)
        pendingGenerate = result
        inFlight = scope.launch {
            val answer = try {
                model().generate(prompt)
            } catch (cancelled: CancellationException) {
                // Only our own cancellation may go unanswered: whoever
                // cancelled this job has already answered the call. The
                // library waits on a future, and a future cancelled on
                // Google's side raises the same exception while this job is
                // still running — that call has nobody to answer it, so it
                // answers null like any other failure.
                if (!isActive) throw cancelled
                null
            } catch (error: Exception) {
                logFailure("generate", error)
                null
            }
            // A cancelled call has already been answered null by whoever
            // cancelled it; answering twice would be an error of its own.
            if (isActive) {
                pendingGenerate = null
                result.success(answer)
            }
        }
    }

    /**
     * Whether this phone can run the model at all.
     *
     * Asked before any ML Kit class is touched: the library declares API 26,
     * and a phone without the AICore package has nothing to answer with.
     */
    @Suppress("DEPRECATION")
    private fun supported(): Boolean {
        if (Build.VERSION.SDK_INT < 26) return false
        return try {
            appContext.packageManager.getPackageInfo(AICORE_PACKAGE, 0)
            true
        } catch (missing: PackageManager.NameNotFoundException) {
            false
        }
    }

    private fun model(): BuiltInModel = model ?: BuiltInModel().also { model = it }

    /**
     * Records that a call failed, and nothing else.
     *
     * The prompt is the user's Capture text and the answer becomes their
     * Outcome, so neither may reach a log. The kind of failure is enough to
     * tell a missing model from a busy one.
     */
    private fun logFailure(method: String, error: Throwable) {
        Log.w(TAG, "$method failed: ${error.javaClass.simpleName}")
    }

    private companion object {
        const val CHANNEL = "jeeves/on_device_model"
        const val AICORE_PACKAGE = "com.google.android.aicore"
        const val TAG = "JeevesOnDeviceModel"
    }
}
