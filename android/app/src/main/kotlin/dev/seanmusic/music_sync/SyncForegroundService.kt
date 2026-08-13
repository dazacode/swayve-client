package dev.seanmusic.music_sync

import android.app.Notification
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.ServiceCompat

/**
 * Keeps a transfer alive while the app is in the background.
 *
 * This is where the two platforms genuinely diverge rather than merely differ.
 * iOS can only borrow about thirty seconds with `beginBackgroundTask`, so the
 * app there stops the sync on the way out and says so; Android will run a
 * `dataSync` service for as long as there is work, so the download actually
 * continues and the notification is telling the truth when it counts upwards.
 *
 * The service owns no state of its own. The notification it runs in the
 * foreground with is built by [SyncActivityBridge], which is the only thing
 * that knows what the sync is doing.
 */
class SyncForegroundService : Service() {

    companion object {
        /** The notification this service runs in the foreground with. */
        const val NOTIFICATION_ID = 0x5163 // "SYNC", loosely

        /**
         * Handed over before [start] rather than through the Intent, because a
         * Notification is a Parcelable with a bitmap in it and Android's
         * transaction buffer is small enough that a large cover would trip it.
         */
        @Volatile
        var pending: Notification? = null

        fun start(context: Context, notification: Notification) {
            pending = notification
            val intent = Intent(context, SyncForegroundService::class.java)
            // startForegroundService obliges us to call startForeground within
            // five seconds; onStartCommand does it synchronously, so the window
            // is never actually open.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            pending = null
            context.stopService(Intent(context, SyncForegroundService::class.java))
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = pending
        if (notification == null) {
            // Nothing to show. Stopping rather than promoting avoids the
            // "started a foreground service and never called startForeground"
            // crash, which is what an empty pending slot would otherwise cause.
            stopSelf(startId)
            return START_NOT_STICKY
        }

        ServiceCompat.startForeground(
            this,
            NOTIFICATION_ID,
            notification,
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            } else {
                0
            },
        )

        // Deliberately not sticky. If Android kills this process mid-transfer,
        // the queue on disk is what continues the run when the app is opened
        // again — a service restarted without the Flutter engine behind it
        // would show a progress bar that nothing is moving.
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        pending = null
        super.onDestroy()
    }
}
