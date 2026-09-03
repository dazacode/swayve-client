package dev.seanmusic.music_sync

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Installing a new Swayve over this one, from inside this one.
 *
 * ## What Android actually allows
 *
 * No ordinary app can install anything silently, and none should be able to.
 * What it can do, holding `REQUEST_INSTALL_PACKAGES` and having been granted
 * "install unknown apps" once, is open a [PackageInstaller] session, stream an
 * APK into it and commit it — at which point the *system* shows its own
 * confirmation and the person decides. Every install below goes through that
 * dialog. There is no path here that installs anything without somebody
 * tapping Install.
 *
 * ## Why the session API rather than the old intent
 *
 * `ACTION_VIEW` on a `content://` URI of an APK still works, but it needs a
 * `FileProvider`, a granted read permission on the URI and a `mimeType` string,
 * and it hands the file over to whichever activity claims that type. The
 * session API takes the bytes directly through this process — nothing on the
 * device gets a readable path to the file at all — and it reports back what
 * happened, which the intent never did.
 *
 * ## The signature rule underneath all of it
 *
 * Android accepts an update only when the new APK is signed by exactly the key
 * that signed the installed one. Swayve got a real release keystore in
 * 1.2.0-beta.5.2 for precisely this reason: before it, CI signed every build
 * with a per-machine debug key, and no build could ever be installed over
 * another. See `android/app/build.gradle.kts`.
 */
class UpdateInstallerBridge private constructor(private val activity: Activity) {

    companion object {
        private const val CHANNEL_NAME = "dev.seanmusic.music_sync/updates"

        /** Names the broadcast this app sends itself when a session reports back. */
        private const val ACTION_INSTALL_STATUS =
            "dev.seanmusic.music_sync.INSTALL_STATUS"

        fun attach(activity: Activity, engine: FlutterEngine) {
            val bridge = UpdateInstallerBridge(activity)
            MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME)
                .setMethodCallHandler { call, result -> bridge.handle(call, result) }
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                // Best-first, exactly as Android orders it. The Dart side picks
                // the first release asset matching one of these, so the order
                // is the whole answer: an arm64 phone that took the armeabi-v7a
                // APK would install and run measurably slower.
                "supportedAbis" -> result.success(Build.SUPPORTED_ABIS.toList())

                "canInstallPackages" -> result.success(canInstallPackages())

                "requestInstallPermission" -> result.success(openInstallSettings())

                "installApk" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrEmpty()) {
                        result.error("bad_arguments", "installApk needs a path", null)
                    } else {
                        install(File(path))
                        result.success(null)
                    }
                }

                else -> result.notImplemented()
            }
        } catch (error: Exception) {
            result.error("install_failed", error.message, null)
        }
    }

    /**
     * Whether Android will let this app start an install at all.
     *
     * The per-app permission, and the page that grants it, both arrived in
     * Oreo. Before that "unknown sources" was one global switch with no
     * per-app question to ask, so the honest answer on 7.x is yes -- either
     * the device allows sideloading or the installer itself will say so.
     *
     * Guarded rather than left to fail: `canRequestPackageInstalls` on API 24
     * throws `NoSuchMethodError`, which is an Error rather than an Exception
     * and would go straight past the catch in [handle] and take the app down.
     * minSdk here is 24.
     */
    private fun canInstallPackages(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            activity.packageManager.canRequestPackageInstalls()
        } else {
            true
        }

    /**
     * The one Settings page that grants this app the right to install.
     *
     * Deep-linked to Swayve's own entry rather than the list of every app,
     * which is a page people genuinely fail to find. Returns false when the
     * screen does not exist on this device -- which includes every device
     * older than Oreo, where the screen was never added -- and the caller says
     * where to go in words instead.
     */
    private fun openInstallSettings(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false

        val intent = Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:${activity.packageName}"),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

        return try {
            activity.startActivity(intent)
            true
        } catch (error: Exception) {
            false
        }
    }

    private fun install(apk: File) {
        require(apk.exists()) { "the downloaded file is no longer there" }

        val installer = activity.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(
            PackageInstaller.SessionParams.MODE_FULL_INSTALL,
        ).apply {
            setAppPackageName(activity.packageName)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                // Keeps the app from being killed the instant the session
                // commits, so the confirmation dialog is not racing a dying
                // process for the foreground.
                setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
            }
        }

        val sessionId = installer.createSession(params)
        installer.openSession(sessionId).use { session ->
            session.openWrite("swayve", 0, apk.length()).use { out ->
                apk.inputStream().use { input -> input.copyTo(out) }
                session.fsync(out)
            }

            registerStatusReceiver()
            session.commit(statusIntent(sessionId).intentSender)
        }
    }

    private fun statusIntent(sessionId: Int): PendingIntent {
        val intent = Intent(ACTION_INSTALL_STATUS).setPackage(activity.packageName)
        return PendingIntent.getBroadcast(
            activity,
            sessionId,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
        )
    }

    /**
     * Catches the session's answer, whose only interesting value is
     * [PackageInstaller.STATUS_PENDING_USER_ACTION] — that is Android saying
     * "ask them", and handing back the intent that does the asking. Failing to
     * start it is how an install silently never happens.
     */
    private fun registerStatusReceiver() {
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                val status = intent.getIntExtra(
                    PackageInstaller.EXTRA_STATUS,
                    PackageInstaller.STATUS_FAILURE,
                )
                if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                    @Suppress("DEPRECATION")
                    val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                    confirm?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    confirm?.let { activity.startActivity(it) }
                    // Left registered: the same session broadcasts again with
                    // the real outcome once the dialog is answered.
                    return
                }
                // Success arrives as the process being replaced, so there is
                // nothing to report on that path; anything else is over.
                try {
                    context.unregisterReceiver(this)
                } catch (error: IllegalArgumentException) {
                    // Already gone. Nothing to undo.
                }
            }
        }

        val filter = IntentFilter(ACTION_INSTALL_STATUS)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            activity.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            activity.registerReceiver(receiver, filter)
        }
    }
}
