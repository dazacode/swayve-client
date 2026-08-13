package dev.seanmusic.music_sync

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import kotlin.math.max
import kotlin.math.roundToInt

// The app's own palette, from lib/app/theme/tokens.dart. Duplicated for the
// same reason the iOS widget duplicates it: a notification is drawn by the
// system, not by Flutter, so it cannot read Dart's theme.
private const val ACCENT = 0xFF6C5CE7.toInt()
private const val ACCENT_LIGHT = 0xFF8B7BF0.toInt()
private const val SUCCESS = 0xFF3ECF7E.toInt()

/**
 * The Android half of the sync's Lock Screen display.
 *
 * It answers the same channel and the same five methods as the iOS runner's
 * SyncActivityBridge, so `lib/core/services/sync_activity.dart` does not know
 * or care which platform is on the other end. What it draws is different,
 * because the platforms offer different things: iOS has a Live Activity in the
 * Dynamic Island, Android has an ongoing notification with a progress bar. The
 * seven fields describing the run are identical either way.
 *
 * The wording is copied from `ios/SyncActivity/SyncActivityWidget.swift` on
 * purpose — the two are separate binaries that can never share a string table,
 * so the only thing keeping them saying the same sentence is that somebody
 * wrote it twice. If one changes, change the other.
 */
class SyncActivityBridge private constructor(
    activity: Activity,
    private val appContext: Context,
) {

    companion object {
        private const val CHANNEL_NAME = "dev.seanmusic.music_sync/sync_activity"

        /** Distinct from the playback channel declared in lib/main.dart. */
        private const val NOTIFICATION_CHANNEL_ID = "dev.seanmusic.music_sync.sync"

        private const val PERMISSION_REQUEST = 0x5163

        fun attach(activity: Activity, engine: FlutterEngine) {
            val bridge = SyncActivityBridge(activity, activity.applicationContext)
            val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME)
            channel.setMethodCallHandler { call, result -> bridge.handle(call, result) }
        }
    }

    private val activityRef = WeakReference(activity)
    private val manager = NotificationManagerCompat.from(appContext)
    private val main = Handler(Looper.getMainLooper())

    /** Whether a notification is on screen, and whether the service holds it. */
    private var showing = false
    private var serviceRunning = false
    private var askedForPermission = false
    private var dismissal: Runnable? = null

    init {
        createChannel()
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        @Suppress("UNCHECKED_CAST")
        val arguments = (call.arguments as? Map<String, Any?>).orEmpty()

        when (call.method) {
            "show" -> result.success(show(arguments))
            "end" -> result.success(end(arguments))
            "support" -> result.success(support())
            "openNotificationSettings" -> result.success(openNotificationSettings())
            "holdBackgroundTime" -> result.success(hold())
            "releaseBackgroundTime" -> {
                release()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    // ------------------------------------------------------------------ channel

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return

        val channel = NotificationChannel(
            NOTIFICATION_CHANNEL_ID,
            "Sync progress",
            // Low: a transfer that takes an hour must not buzz the phone every
            // time the song changes. It is something to glance at, not to be
            // told about.
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "Shows how far a music sync has got, and whether it is still running."
            setShowBadge(false)
            enableVibration(false)
            setSound(null, null)
        }

        appContext.getSystemService(NotificationManager::class.java)
            ?.createNotificationChannel(channel)
    }

    // --------------------------------------------------------------------- show

    private fun show(arguments: Map<String, Any?>): Boolean {
        // Android 13 wants asking. The request is fired once and its answer is
        // never awaited: the sync is not waiting on a notification, and the
        // settings screen already knows how to report a refusal and offer the
        // way to undo it.
        requestPermissionOnce()

        val state = SyncState.from(arguments)
        val notification = build(state)

        cancelScheduledDismissal()

        // The transfer is exactly the kind of work a dataSync service exists
        // for, so the notification and the service are the same object: the
        // service is started with it and stopped when the run ends.
        if (!serviceRunning && startService(notification)) {
            serviceRunning = true
        } else {
            post(notification)
        }

        showing = notificationsAllowed()
        return showing
    }

    private fun end(arguments: Map<String, Any?>): Boolean {
        cancelScheduledDismissal()

        val dismissIn = (arguments["dismissIn"] as? Number)?.toDouble() ?: 0.0
        val hasPhase = arguments["phase"] is String

        // The service must let go first. While it is running the notification
        // is its foreground notification and the system will not remove it.
        stopService()

        if (!hasPhase || dismissIn <= 0.0) {
            // hide(): no closing state, nothing to leave behind.
            manager.cancel(SyncForegroundService.NOTIFICATION_ID)
            showing = false
            return false
        }

        post(build(SyncState.from(arguments)))
        showing = notificationsAllowed()

        val runnable = Runnable {
            manager.cancel(SyncForegroundService.NOTIFICATION_ID)
            showing = false
            dismissal = null
        }
        dismissal = runnable
        main.postDelayed(runnable, (dismissIn * 1000).toLong())

        return showing
    }

    private fun cancelScheduledDismissal() {
        dismissal?.let { main.removeCallbacks(it) }
        dismissal = null
    }

    // ------------------------------------------------------------ notification

    private fun build(state: SyncState): Notification {
        val copy = SyncCopy.of(state)

        val builder = NotificationCompat.Builder(appContext, NOTIFICATION_CHANNEL_ID)
            .setSmallIcon(copy.icon)
            .setColor(copy.colour)
            .setColorized(false)
            .setContentTitle(copy.headline)
            .setContentText(copy.detail)
            .setStyle(NotificationCompat.BigTextStyle().bigText(copy.detail))
            .setContentIntent(openApp())
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            // Ongoing while there is work; dismissible once there is not, so a
            // finished run can be swiped away rather than waiting out its timer.
            .setOngoing(state.isRunning)
            .setAutoCancel(!state.isRunning)

        if (!state.isFinished && state.total > 0) {
            builder.setProgress(1000, (state.fraction * 1000).roundToInt(), false)
            builder.setSubText("${state.completed} of ${state.total}")
        }

        return builder.build()
    }

    private fun openApp(): PendingIntent? {
        val intent = appContext.packageManager
            .getLaunchIntentForPackage(appContext.packageName)
            ?.apply { flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_NEW_TASK }
            ?: return null

        return PendingIntent.getActivity(
            appContext,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun post(notification: Notification) {
        if (!notificationsAllowed()) return
        try {
            manager.notify(SyncForegroundService.NOTIFICATION_ID, notification)
        } catch (_: SecurityException) {
            // Permission withdrawn between the check and the call.
        }
    }

    // ---------------------------------------------------------------- service

    private fun startService(notification: Notification): Boolean {
        return try {
            SyncForegroundService.start(appContext, notification)
            true
        } catch (error: Exception) {
            // Android 12+ refuses a foreground service started from the
            // background. That is survivable: the notification still draws, and
            // the transfer runs for as long as the process happens to live.
            SyncForegroundService.pending = null
            false
        }
    }

    private fun stopService() {
        if (!serviceRunning) return
        serviceRunning = false
        SyncForegroundService.stop(appContext)
    }

    // -------------------------------------------------------- background time

    /**
     * Where the two platforms stop agreeing.
     *
     * On iOS this borrows about thirty seconds and the sync stops when they run
     * out. Here the foreground service is already carrying the run and there is
     * no clock on it, so the honest answer is simply yes — and
     * `backgroundTimeExpiring` is never sent, because the time never expires.
     */
    private fun hold(): Boolean {
        if (serviceRunning) return true
        val notification = SyncForegroundService.pending
            ?: return showing // Nothing to promote; the run continues regardless.
        serviceRunning = startService(notification)
        return true
    }

    private fun release() {
        // Deliberately nothing. On iOS this hands back a scarce loan; here the
        // service is tied to the run rather than to the app being off screen,
        // and stopping it on the way back to the foreground would only have to
        // start it again on the way out.
    }

    // ---------------------------------------------------------------- support

    private fun support(): Map<String, Any?> = mapOf(
        "appId" to appContext.packageName,
        // Empty on purpose. The Dart side uses this to catch a sideloaded iOS
        // app whose widget extension was renamed out from under it; Android has
        // no such thing, and an empty value skips that check rather than
        // inventing an identifier to satisfy it.
        "extensionId" to "",
        "systemTooOld" to false,
        "hasExtension" to true,
        "enabled" to notificationsAllowed(),
    )

    /**
     * Opens this app's notification settings.
     *
     * The counterpart of the iOS `app-settings:` link, and the same argument
     * for it: the switch that silences the sync notification is not one the
     * app may set for itself, so the least it can do is open the page holding
     * it rather than describing where to find it.
     */
    private fun openNotificationSettings(): Boolean {
        val intent = Intent().apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                action = android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS
                putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, appContext.packageName)
                putExtra(
                    android.provider.Settings.EXTRA_CHANNEL_ID,
                    NOTIFICATION_CHANNEL_ID,
                )
            } else {
                action = android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS
                data = android.net.Uri.fromParts("package", appContext.packageName, null)
            }
        }

        return try {
            appContext.startActivity(intent)
            true
        } catch (error: Exception) {
            false
        }
    }

    private fun notificationsAllowed(): Boolean {
        if (!manager.areNotificationsEnabled()) return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return true

        val channel = manager.getNotificationChannel(NOTIFICATION_CHANNEL_ID)
        return channel == null || channel.importance != NotificationManager.IMPORTANCE_NONE
    }

    private fun requestPermissionOnce() {
        if (askedForPermission) return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        askedForPermission = true

        val granted = ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) return

        val activity = activityRef.get() ?: return
        ActivityCompat.requestPermissions(
            activity,
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            PERMISSION_REQUEST,
        )
    }
}

/** The run, as the Dart side describes it. Mirrors SyncActivityAttributes. */
private data class SyncState(
    val phase: String,
    val completed: Int,
    val total: Int,
    val title: String,
    val artist: String,
    val fileProgress: Double,
    val failures: Int,
) {
    val isRunning get() = phase == "running"
    val isFinished get() = phase == "finished"
    val remaining get() = max(total - completed, 0)

    /** Songs done, plus how far into the one in flight. */
    val fraction: Double
        get() {
            if (total <= 0) return 0.0
            val partial = if (isRunning) fileProgress.coerceIn(0.0, 1.0) else 0.0
            return ((completed + partial) / total).coerceIn(0.0, 1.0)
        }

    val song: String
        get() = when {
            title.isNotEmpty() && artist.isNotEmpty() -> "$title — $artist"
            title.isNotEmpty() -> title
            else -> artist
        }

    companion object {
        fun from(arguments: Map<String, Any?>) = SyncState(
            // A String rather than an enum, exactly as on iOS: an unrecognised
            // phase should read as "paused" rather than fail to decode.
            phase = arguments["phase"] as? String ?: "paused",
            completed = (arguments["completed"] as? Number)?.toInt() ?: 0,
            total = (arguments["total"] as? Number)?.toInt() ?: 0,
            title = arguments["title"] as? String ?: "",
            artist = arguments["artist"] as? String ?: "",
            fileProgress = (arguments["fileProgress"] as? Number)?.toDouble() ?: 0.0,
            failures = (arguments["failures"] as? Number)?.toInt() ?: 0,
        )
    }
}

/** One place the three renderings are worded, so they cannot drift apart. */
private data class SyncCopy(
    val headline: String,
    val detail: String,
    val icon: Int,
    val colour: Int,
) {
    companion object {
        fun of(state: SyncState): SyncCopy = when {
            state.isFinished -> SyncCopy(
                headline = "Sync finished",
                detail = buildString {
                    append("${state.completed} ${songs(state.completed)} arrived")
                    if (state.failures > 0) {
                        append(", ${state.failures} could not be transferred")
                    }
                },
                icon = R.drawable.ic_stat_sync_done,
                colour = SUCCESS,
            )

            state.isRunning -> SyncCopy(
                headline = "Syncing music",
                detail = state.song.ifEmpty { "${state.remaining} to go" },
                icon = R.drawable.ic_stat_sync,
                colour = ACCENT,
            )

            else -> SyncCopy(
                headline = "Sync paused",
                detail = "${state.remaining} ${songs(state.remaining)} left — " +
                    "open Music Sync to continue.",
                icon = R.drawable.ic_stat_sync_paused,
                colour = ACCENT_LIGHT,
            )
        }

        private fun songs(count: Int) = if (count == 1) "song" else "songs"
    }
}
