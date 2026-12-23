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
import android.os.IBinder
import com.elvishew.xlog.XLog
import fcore.Fcore
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import net.yuandev.onexray.MainActivity
import net.yuandev.onexray.R
import org.json.JSONArray
import org.json.JSONObject

/**
 * The speed step of «Пинг» (owner, 23.12.2026, notes п. 37): it must finish
 * even when the App is minimized or closed. A foreground service of the App
 * process with its notification «Идёт проверка серверов» (Android lets no
 * App work in the background without one). It starts when «Пинг» is
 * pressed (the App is open then), gets the job when the ping is done, waits
 * the job's delay (or not, when the App goes to the background or is
 * closed) and runs the fcore probes as the App's own speed step does: for
 * each node the test addresses in turn until one gives data; once one has,
 * only that one. The progress is written to [RESULT] after every node; the
 * App reads it while open and after it is opened again.
 */
class FreedoomSpeedService : Service() {
    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private var work: Job? = null
    private var go = CompletableDeferred<Unit>()

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_PREPARE -> {
                foreground()
                if (work == null) waitForJob()
            }
            ACTION_JOB -> {
                foreground()
                run()
            }
            ACTION_NOW -> go.complete(Unit)
            ACTION_STOP -> finish()
            else -> finish()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        scope.cancel()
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

    /** «Пинг» runs: no job yet. Without one in [JOB_WAIT_MS] the service ends. */
    private fun waitForJob() {
        work = scope.launch {
            delay(JOB_WAIT_MS)
            finish()
        }
    }

    private fun run() {
        val raw = try {
            FreedoomBackground.file(this, JOB).readText()
        } catch (error: Exception) {
            XLog.w("FreedoomSpeedService: no job", error)
            finish()
            return
        }
        work?.cancel()
        go = CompletableDeferred()
        work = scope.launch {
            try {
                withTimeoutOrNull(MAX_MS) { measure(JSONObject(raw)) }
            } catch (error: Exception) {
                XLog.w("FreedoomSpeedService: job failed", error)
            }
            finish()
        }
    }

    private suspend fun measure(job: JSONObject) {
        val id = job.optString("id")
        val progress = JSONObject()
            .put("id", id)
            .put("started", false)
            .put("done", false)
            .put("results", JSONArray())
        write(progress)
        // Waiting: the progress is written again now and then, so the App
        // sees the service alive.
        val waitUntil = System.currentTimeMillis() + job.optLong("delayMs", 0)
        while (System.currentTimeMillis() < waitUntil && !go.isCompleted) {
            withTimeoutOrNull(minOf(10_000L, waitUntil - System.currentTimeMillis())) {
                go.await()
            }
            write(progress)
        }
        progress.put("started", true)
        write(progress)
        val nodes = job.optJSONArray("nodes") ?: JSONArray()
        var confirmed: String? = null
        for (i in 0 until nodes.length()) {
            if (!scope.isActive) return
            val node = nodes.getJSONObject(i)
            val name = node.getString("name")
            progress.put("current", name)
            write(progress)
            val requests = node.optJSONArray("requests") ?: JSONArray()
            var result: JSONObject? = null
            var used: String? = null
            for (j in 0 until requests.length()) {
                val request = requests.getJSONObject(j)
                val url = request.getString("url")
                if (confirmed != null && url != confirmed) continue
                val response = try {
                    JSONObject(XrayLock.mutex.withLock { Fcore.invoke(request.getString("request")) })
                } catch (error: Exception) {
                    JSONObject().put("success", false).put("error", error.toString())
                }
                result = response
                used = url
                val data = response.optJSONObject("data")
                if (response.optBoolean("success") && (data?.optLong("bytes") ?: 0) > 0) {
                    confirmed = url
                    break
                }
                if (confirmed != null) break
            }
            if (result != null) {
                progress.getJSONArray("results").put(
                    JSONObject().put("name", name).put("url", used).put("response", result),
                )
            }
        }
        progress.remove("current")
        progress.put("done", true)
        write(progress)
    }

    private fun write(progress: JSONObject) {
        try {
            val file = FreedoomBackground.file(this, RESULT)
            val temp = FreedoomBackground.file(this, "$RESULT.tmp")
            progress.put("at", System.currentTimeMillis())
            temp.writeText(progress.toString())
            temp.renameTo(file)
        } catch (error: Exception) {
            XLog.w("FreedoomSpeedService: progress not written", error)
        }
    }

    private fun finish() {
        running = false
        work?.cancel()
        work = null
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Exception) {
        }
        stopSelf()
    }

    companion object {
        private const val CHANNEL_ID = "net.yuandev.onexray.check"
        private const val NOTIFICATION_ID = 0x5EEC
        private const val ACTION_PREPARE = "net.yuandev.onexray.freedoom.SPEED_PREPARE"
        private const val ACTION_JOB = "net.yuandev.onexray.freedoom.SPEED_JOB"
        private const val ACTION_NOW = "net.yuandev.onexray.freedoom.SPEED_NOW"
        private const val ACTION_STOP = "net.yuandev.onexray.freedoom.SPEED_STOP"
        private const val JOB = "fv-speed-job.json"
        private const val RESULT = "fv-speed-result.json"
        private const val JOB_WAIT_MS = 3 * 60 * 1000L
        private const val MAX_MS = 15 * 60 * 1000L

        /** Whether the speed service runs (a job waits or is measured). */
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

        fun prepare(context: Context): Boolean {
            val sent = send(context, ACTION_PREPARE, foreground = true)
            if (sent) running = true
            return sent
        }

        fun start(context: Context, job: String): Boolean {
            return try {
                FreedoomBackground.file(context, RESULT).delete()
                FreedoomBackground.file(context, JOB).writeText(job)
                val sent = send(context, ACTION_JOB, foreground = true)
                if (sent) running = true
                sent
            } catch (error: Exception) {
                XLog.w("FreedoomSpeedService: job not written", error)
                false
            }
        }

        /** The App went to the background or is closed: the job starts now. */
        fun now(context: Context) {
            if (running) send(context, ACTION_NOW, foreground = false)
        }

        fun stop(context: Context) {
            if (running) send(context, ACTION_STOP, foreground = false)
            running = false
        }

        fun read(context: Context): String? = try {
            FreedoomBackground.file(context, RESULT).takeIf { it.exists() }?.readText()
        } catch (_: Exception) {
            null
        }
    }
}
