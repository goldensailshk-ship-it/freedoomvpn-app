package net.yuandev.onexray.freedoom

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import com.elvishew.xlog.XLog
import net.yuandev.onexray.MainActivity
import net.yuandev.onexray.R

/**
 * Keeps the App process working while a server check runs (owner,
 * 23–25.12.2026, notes п. 37, 41): a foreground service with its
 * notification «Идёт проверка серверов» — without one Android freezes a
 * minimized App and cuts its network. Started when a check starts (Android
 * allows it while the App is open, or when the App is exempt from battery
 * optimization), stopped when the check ends; at most [MAX_MS].
 */
class FreedoomSpeedService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private val limit = Runnable { finish() }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_PREPARE -> {
                foreground()
                main.removeCallbacks(limit)
                main.postDelayed(limit, MAX_MS)
            }
            else -> finish()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        main.removeCallbacks(limit)
        running = false
        super.onDestroy()
    }

    private fun foreground() {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    getString(R.string.check_notification_channel),
                    NotificationManager.IMPORTANCE_LOW,
                ).apply { setShowBadge(false) },
            )
        }
        val open = PendingIntent.getActivity(
            this,
            NOTIFICATION_ID,
            Intent(this, MainActivity::class.java).addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP,
            ),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
        }
        val notification = builder
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(getString(R.string.check_notification_title))
            .setContentText(getString(R.string.check_notification_text))
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setLocalOnly(true)
            .build()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (error: Exception) {
            XLog.w("FreedoomSpeedService: foreground refused", error)
        }
    }

    private fun finish() {
        running = false
        main.removeCallbacks(limit)
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Exception) {
        }
        stopSelf()
    }

    companion object {
        private const val CHANNEL_ID = "net.yuandev.onexray.check"
        private const val NOTIFICATION_ID = 0x5EEC
        private const val ACTION_PREPARE = "net.yuandev.onexray.freedoom.CHECK_KEEP"
        private const val ACTION_STOP = "net.yuandev.onexray.freedoom.CHECK_STOP"
        private const val MAX_MS = 20 * 60 * 1000L

        @Volatile
        var running = false

        private fun send(context: Context, action: String, foreground: Boolean): Boolean = try {
            val intent = Intent(context, FreedoomSpeedService::class.java).setAction(action)
            if (foreground && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
            true
        } catch (error: Exception) {
            XLog.w("FreedoomSpeedService: $action not sent", error)
            false
        }

        /** A check starts: the process keeps working until [stop]. */
        fun prepare(context: Context): Boolean {
            val sent = send(context, ACTION_PREPARE, foreground = true)
            if (sent) running = true
            return sent
        }

        fun stop(context: Context) {
            if (running) send(context, ACTION_STOP, foreground = false)
            running = false
        }
    }
}
