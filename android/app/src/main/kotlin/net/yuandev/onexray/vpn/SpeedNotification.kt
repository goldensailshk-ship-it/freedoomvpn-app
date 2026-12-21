package net.yuandev.onexray.vpn

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.drawable.Icon
import android.os.Build
import com.elvishew.xlog.XLog
import net.yuandev.onexray.MainActivity
import net.yuandev.onexray.R

/**
 * The incoming speed next to the FreedoomVPN icon in the status bar (owner,
 * 22.12.2026, notes п. 33, variant a): a second, silent notification whose
 * small icon is the number drawn as a picture («1.2» over «МБ/с»). Shown
 * while the VPN is connected; removed with it.
 */
object SpeedNotification {
    private const val CHANNEL_ID = "net.yuandev.onexray.speed"
    private const val NOTIFICATION_ID = 0x5EED
    private const val ICON_SIZE = 96
    private var lastText: String? = null

    fun show(context: Context, downloadSpeed: Long?) {
        val bytes = downloadSpeed ?: 0L
        val unit = SpeedUnits.unitOf(bytes)
        val number = SpeedUnits.shortNumber(bytes, unit)
        val unitText = context.getString(
            R.string.traffic_per_second,
            SpeedUnits.unitName(context, unit),
        )
        val text = "$number $unitText"
        if (text == lastText) return
        lastText = text
        try {
            val manager = context.getSystemService(NotificationManager::class.java)
            ensureChannel(context, manager)
            val open = PendingIntent.getActivity(
                context,
                NOTIFICATION_ID,
                Intent(context, MainActivity::class.java).addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP,
                ),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context).setPriority(Notification.PRIORITY_LOW)
            }
            manager.notify(
                NOTIFICATION_ID,
                builder
                    .setSmallIcon(Icon.createWithBitmap(icon(number, unitText)))
                    .setContentTitle(context.getString(R.string.speed_notification_title))
                    .setContentText(text)
                    .setContentIntent(open)
                    .setOngoing(true)
                    .setOnlyAlertOnce(true)
                    .setShowWhen(false)
                    .setLocalOnly(true)
                    .build(),
            )
        } catch (error: Exception) {
            XLog.e("Update speed notification failed", error)
        }
    }

    fun cancel(context: Context) {
        lastText = null
        try {
            context.getSystemService(NotificationManager::class.java).cancel(NOTIFICATION_ID)
        } catch (error: Exception) {
            XLog.e("Cancel speed notification failed", error)
        }
    }

    private fun ensureChannel(context: Context, manager: NotificationManager) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        // Low importance: the icon shows in the status bar, without sound.
        manager.createNotificationChannel(
            NotificationChannel(
                CHANNEL_ID,
                context.getString(R.string.speed_notification_channel),
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                setShowBadge(false)
                enableVibration(false)
                setSound(null, null)
            },
        )
    }

    /** Two lines, white on transparent: Android tints status bar icons. */
    private fun icon(number: String, unit: String): Bitmap {
        val bitmap = Bitmap.createBitmap(ICON_SIZE, ICON_SIZE, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        val condensed = Typeface.create("sans-serif-condensed", Typeface.BOLD)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            typeface = condensed
            textAlign = Paint.Align.CENTER
        }
        fun fit(text: String, size: Float, maxWidth: Float) {
            paint.textSize = size
            val width = paint.measureText(text)
            if (width > maxWidth) paint.textSize = size * maxWidth / width
        }
        val center = ICON_SIZE / 2f
        fit(number, 54f, ICON_SIZE - 2f)
        canvas.drawText(number, center, 50f, paint)
        fit(unit, 36f, ICON_SIZE - 2f)
        canvas.drawText(unit, center, 90f, paint)
        return bitmap
    }
}
