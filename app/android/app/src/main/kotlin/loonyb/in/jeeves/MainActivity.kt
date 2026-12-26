package loonyb.`in`.jeeves

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.plugins.add(MwaPlugin())
        flutterEngine.plugins.add(CalendarPlugin())
        // The phone's own built-in model, asked for by
        // lib/services/on_device_model.dart. Every answer on a phone that
        // cannot run it is "not ready", so this is safe to register anywhere.
        flutterEngine.plugins.add(OnDeviceModelPlugin())
        // The folder channel: the system folder picker and the document tree it
        // grants. One channel, one picker, no broad storage permission.
        flutterEngine.plugins.add(FolderStoragePlugin())
        // FLAG_SECURE, on request from lib/services/secure_screen.dart. Needed by
        // any surface that shows a secret once: without it the system's recents
        // thumbnail is a real capture of the recovery passphrase, taken with no
        // user action and kept until the task is dismissed.
        //
        // Window-scoped, so the Dart side clears it on the way out. No permission
        // is involved, and nothing is persisted.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SECURE_SCREEN_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setSecure" -> {
                        // Fail *closed*: a malformed call sets the flag rather than
                        // clearing it.
                        val secure = call.argument<Boolean>("secure") ?: true
                        runOnUiThread {
                            if (secure) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                            }
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        // The app's own settings page, asked for by
        // lib/services/app_settings_opener.dart. The OS stops showing its
        // location prompt after two refusals; when it has, this is the only
        // way left for the user to allow the location themselves.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, APP_SETTINGS_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openAppSettings" -> {
                        // A device that refuses the intent is a device without
                        // a settings page: the Dart side carries on without it.
                        val opened = try {
                            startActivity(
                                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                    data = Uri.fromParts("package", packageName, null)
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                            )
                            true
                        } catch (error: Exception) {
                            false
                        }
                        result.success(opened)
                    }
                    else -> result.notImplemented()
                }
            }

        // A Google Maps route, asked for by lib/services/navigation_app_opener.dart.
        // The intent is bound to the Maps package, so a browser can never take
        // the link and quietly keep three waypoints (issue #60). No Maps app
        // means false, and the Dart side says so instead of dropping stops.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NAVIGATION_APP_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openInGoogleMaps" -> {
                        val url = call.argument<String>("url")
                        val opened = try {
                            startActivity(
                                Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                                    setPackage(GOOGLE_MAPS_PACKAGE)
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                            )
                            true
                        } catch (error: Exception) {
                            false
                        }
                        result.success(opened)
                    }
                    else -> result.notImplemented()
                }
            }

        // The link a pushed Capture came from, asked for by
        // lib/services/source_link_opener.dart. A plain ACTION_VIEW with
        // CATEGORY_BROWSABLE, so the app that owns the scheme takes it and
        // nothing can name a component inside Jeeves or another app:
        // `Intent.parseUri` is never used here, and neither is `setPackage`.
        //
        // The link rules a push is held to run again on this side, because a
        // link also reaches a Device by sync, vault and import, which never
        // pass the check at the push.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SOURCE_LINK_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openSourceLink" -> {
                        val link = call.argument<String>("link")
                        if (link == null) {
                            result.success("refused")
                            return@setMethodCallHandler
                        }
                        try {
                            PushedCaptureRequest.checkLink(link)
                        } catch (error: IllegalArgumentException) {
                            result.success("refused")
                            return@setMethodCallHandler
                        }
                        // No resolveActivity pre-check: it would need a
                        // <queries> entry per scheme, and the start attempt is
                        // the check.
                        val opened = try {
                            startActivity(
                                Intent(Intent.ACTION_VIEW, Uri.parse(link)).apply {
                                    addCategory(Intent.CATEGORY_BROWSABLE)
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                },
                            )
                            true
                        } catch (error: ActivityNotFoundException) {
                            false
                        }
                        result.success(if (opened) "opened" else "no_app")
                    }
                    else -> result.notImplemented()
                }
            }

        // The name the platform gives this device, asked for by
        // lib/services/platform_device_name.dart. The OS device name is what
        // the user calls the phone ("Galaxy S23", or whatever they renamed it
        // to); Build.MODEL is the fallback for the devices where that setting
        // is blank or unreadable.
        //
        // A default and nothing more: the user can change it, and it is the
        // user's own preferences Workspace that carries it, never this channel.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEVICE_NAME_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getDeviceName" -> result.success(deviceName())
                    else -> result.notImplemented()
                }
            }
    }

    /**
     * The OS device name, or the model when that setting is blank or cannot
     * be read.
     *
     * The settings read is wrapped because the setting is not guaranteed to
     * be there on every device or every Android version, and a device that
     * cannot answer is still a device — it just answers with its model.
     */
    private fun deviceName(): String {
        val fromSettings: String? = try {
            Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
        } catch (error: Exception) {
            null
        }
        return fromSettings?.takeIf { it.isNotBlank() } ?: Build.MODEL
    }

    private companion object {
        const val SECURE_SCREEN_CHANNEL = "jeeves/secure_screen"
        const val DEVICE_NAME_CHANNEL = "jeeves/device_name"
        const val APP_SETTINGS_CHANNEL = "jeeves/app_settings"
        const val NAVIGATION_APP_CHANNEL = "jeeves/navigation_app"
        const val SOURCE_LINK_CHANNEL = "jeeves/source_link"
        const val GOOGLE_MAPS_PACKAGE = "com.google.android.apps.maps"
    }
}
