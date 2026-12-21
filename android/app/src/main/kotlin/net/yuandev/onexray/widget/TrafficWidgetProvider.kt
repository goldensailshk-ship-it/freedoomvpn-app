package net.yuandev.onexray.widget

import android.app.ActivityOptions
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.os.Build
import android.net.Uri
import android.os.Bundle
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider
import net.yuandev.onexray.MainActivity
import net.yuandev.onexray.R
import net.yuandev.onexray.pigeon.VpnStatus
import net.yuandev.onexray.vpn.OneVpnService
import net.yuandev.onexray.vpn.TrafficSample
import net.yuandev.onexray.vpn.VpnController
import java.util.Locale

class TrafficWidgetProvider : HomeWidgetProvider() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_LOCALE_CHANGED) {
            publish(context, status, sample)
            return
        }
        if (intent.action != ACTION_START) {
            super.onReceive(context, intent)
            return
        }
        // Neither a TUN address nor the widget's last rendering identifies a
        // running OneXray instance. The service handles repeated starts itself.
        when (VpnController.startSavedVpn(context)) {
            VpnController.SavedStartResult.STARTED -> publish(context, VpnStatus.CONNECTING)
            VpnController.SavedStartResult.OPEN_APP -> {
                try {
                    openAppForStart(context)
                } catch (error: Exception) {
                    VpnController.reportStartFailure(context, error.message)
                }
            }
            VpnController.SavedStartResult.FAILED -> {
                publish(context, VpnStatus.DISCONNECTED)
                VpnController.reportStartFailure(context, VpnController.lastError)
            }
        }
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) = render(context, appWidgetManager, appWidgetIds)

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) = render(context, appWidgetManager, intArrayOf(appWidgetId))

    companion object {
        private const val ACTION_START = "net.yuandev.onexray.widget.START_VPN"
        // The provider and VPN service share :native. No counters are written to
        // SharedPreferences, and the stopped Flutter process is not a producer.
        private var status = VpnStatus.DISCONNECTED
        private var sample: TrafficSample? = null

        fun publish(context: Context, status: VpnStatus, sample: TrafficSample? = null) {
            this.status = status
            this.sample = sample
            val manager = AppWidgetManager.getInstance(context)
            render(context, manager, manager.getAppWidgetIds(ComponentName(context, TrafficWidgetProvider::class.java)))
        }

        private fun render(context: Context, manager: AppWidgetManager, ids: IntArray) {
            if (ids.isEmpty()) return
            val compact = createViews(context, R.layout.traffic_widget_compact)
            val regular = createViews(context, R.layout.traffic_widget)
            if (Build.VERSION.SDK_INT >= 31) {
                // Let the host select and cache the layout for its actual size,
                // including resizing/rotation while the VPN service is stopped.
                manager.updateAppWidget(ids, RemoteViews(mapOf(
                    SizeF(260f, 116f) to compact,
                    SizeF(280f, 180f) to regular,
                )))
            } else {
                for (id in ids) {
                    val options = manager.getAppWidgetOptions(id)
                    fun layout(widthKey: String, heightKey: String): RemoteViews =
                        if (options.getInt(widthKey) >= 280 && options.getInt(heightKey) >= 180)
                            regular else compact
                    manager.updateAppWidget(id, RemoteViews(
                        layout(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT),
                        layout(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT),
                    ))
                }
            }
        }

        private fun createViews(context: Context, layout: Int): RemoteViews {
            val freedoom = freedoomInfo(context)
            // The App knows the VPN stopped even when this process missed it
            // (trial run 21.12.2026: «Подключено» after the VPN was gone).
            val shown = if (status == VpnStatus.CONNECTED && freedoom.vpn == "off")
                VpnStatus.DISCONNECTED else status
            val label = when (shown) {
                VpnStatus.CONNECTED -> R.string.quick_settings_tile_status_connected
                VpnStatus.CONNECTING -> R.string.quick_settings_tile_status_connecting
                VpnStatus.DISCONNECTING -> R.string.quick_settings_tile_status_disconnecting
                else -> R.string.traffic_widget_disconnected
            }
            val connected = shown == VpnStatus.CONNECTED
            val busy = shown == VpnStatus.CONNECTING || shown == VpnStatus.DISCONNECTING
            val actionLabel = context.getString(when {
                busy -> label
                connected -> R.string.traffic_stop_vpn
                else -> R.string.traffic_start_vpn
            })
            val traffic = if (connected) sample else null
            val openApp = HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java)
            return RemoteViews(context.packageName, layout).apply {
                setInt(R.id.traffic_widget, "setLayoutDirection", context.resources.configuration.layoutDirection)
                setTextViewText(R.id.traffic_status, context.getString(label))
                setInt(R.id.traffic_status_dot, "setImageLevel", when {
                    connected -> 2
                    busy -> 1
                    else -> 0
                })
                // «Автовыбор» / «Ручной выбор»: the chosen one in the muted
                // green; a tap opens the App, which switches the mode.
                val auto = freedoom.mode != "manual"
                mode(context, R.id.traffic_mode_auto, auto, "auto")
                mode(context, R.id.traffic_mode_manual, !auto, "manual")
                // The server: «Автовыбор» the one in use (as on «Главная»),
                // «Ручной выбор» the one chosen by the person.
                val server = freedoom.server
                    ?: if (connected && auto) context.getString(R.string.traffic_detecting) else ""
                setTextViewText(R.id.traffic_server, server)
                setTextViewText(
                    R.id.traffic_ping,
                    freedoom.ping?.let { context.getString(R.string.traffic_ping_ms, it) } ?: "—",
                )
                setTextViewText(R.id.traffic_speed, speedText(context, traffic))
                setTextViewText(R.id.traffic_session, sessionText(context, traffic))
                setOnClickPendingIntent(R.id.traffic_header, openApp)
                setOnClickPendingIntent(R.id.traffic_data, openApp)
                setOnClickPendingIntent(R.id.traffic_server, openApp)
                setContentDescription(R.id.traffic_action, actionLabel)
                setTextViewText(
                    R.id.traffic_action_text,
                    context.getString(if (connected || (busy && status == VpnStatus.DISCONNECTING))
                        R.string.traffic_disconnect else R.string.traffic_connect),
                )
                setTextColor(
                    R.id.traffic_action_text,
                    context.getColor(if (connected || busy) R.color.traffic_primary else R.color.traffic_on_action),
                )
                // The passive icon state selects resource colors at inflation
                // time, including cached RemoteViews after a theme change.
                setBoolean(R.id.traffic_action_icon, "setEnabled", connected || busy)
                setInt(R.id.traffic_action, "setBackgroundResource",
                    if (connected || busy) R.drawable.traffic_action_stop else R.drawable.traffic_action_start)
                setViewVisibility(R.id.traffic_action_icon, if (busy) View.GONE else View.VISIBLE)
                setViewVisibility(R.id.traffic_action_progress, if (busy) View.VISIBLE else View.GONE)
                setBoolean(R.id.traffic_action, "setEnabled", !busy)
                setOnClickPendingIntent(R.id.traffic_action, when {
                    busy -> null
                    connected -> PendingIntent.getService(
                        context, 102,
                        Intent(context, OneVpnService::class.java).setAction(OneVpnService.ACTION_STOP),
                        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                    )
                    else -> startIntent(context)
                })
            }
        }

        private fun RemoteViews.mode(context: Context, id: Int, on: Boolean, value: String) {
            setInt(id, "setBackgroundResource",
                if (on) R.drawable.traffic_mode_on else R.drawable.traffic_mode_off)
            setTextColor(id, context.getColor(if (on) R.color.traffic_primary else R.color.traffic_on_action))
            setOnClickPendingIntent(id, HomeWidgetLaunchIntent.getActivity(
                context, MainActivity::class.java, Uri.parse("$MODE_URI$value"),
            ))
        }

        /** The App opens with this link and switches the mode (FreedoomWidgetSync). */
        private const val MODE_URI = "freedoomvpn://mode?set="

        private class FreedoomInfo(
            val mode: String?,
            val server: String?,
            val ping: String?,
            val vpn: String?,
        )

        /** The App writes these through home_widget (another process). */
        @Suppress("DEPRECATION")
        private fun freedoomInfo(context: Context): FreedoomInfo {
            val prefs = context.getSharedPreferences(
                "HomeWidgetPreferences",
                Context.MODE_MULTI_PROCESS,
            )
            fun text(key: String): String? =
                (prefs.all[key] as? String)?.takeIf { it.isNotEmpty() }
            return FreedoomInfo(text("fv_mode"), text("fv_server"), text("fv_ping"), text("fv_vpn"))
        }

        /** Size in [unit] steps of 1000 (B, KB, MB, GB) as the App shows it. */
        private fun unitOf(bytes: Long): Int {
            var unit = 0
            var value = bytes.toDouble()
            while (value >= 1000 && unit < 3) {
                value /= 1000
                unit++
            }
            return unit
        }

        private fun number(bytes: Long, unit: Int): String {
            if (unit == 0) return bytes.toString()
            var value = bytes.toDouble()
            repeat(unit) { value /= 1000 }
            val digits = when {
                value >= 100 -> 0
                value >= 10 -> 1
                else -> 2
            }
            return String.format(Locale.getDefault(), "%.${digits}f", value)
                .let { if (digits > 0) it.trimEnd('0').trimEnd(',', '.') else it }
        }

        private fun unitName(context: Context, unit: Int): String = context.getString(when (unit) {
            0 -> R.string.traffic_unit_b
            1 -> R.string.traffic_unit_kb
            2 -> R.string.traffic_unit_mb
            else -> R.string.traffic_unit_gb
        })

        /** «↓524 ↑38 КБ/с»: both directions in the unit of the larger one. */
        private fun speedText(context: Context, sample: TrafficSample?): String {
            val down = sample?.downloadSpeed ?: return "—"
            val up = sample.uploadSpeed ?: 0L
            val unit = unitOf(maxOf(down, up))
            return "↓${number(down, unit)} ↑${number(up, unit)} " +
                context.getString(R.string.traffic_per_second, unitName(context, unit))
        }

        /** «↓1,05 МБ ↑160 КБ»: the traffic of this session. */
        private fun sessionText(context: Context, sample: TrafficSample?): String {
            val down = sample?.downlink ?: return "—"
            val up = sample.uplink
            fun part(bytes: Long): String {
                val unit = unitOf(bytes)
                return "${number(bytes, unit)} ${unitName(context, unit)}"
            }
            return "↓${part(down)} ↑${part(up)}"
        }

        private fun startIntent(context: Context): PendingIntent {
            return PendingIntent.getBroadcast(
                context, 101, Intent(context, TrafficWidgetProvider::class.java).setAction(ACTION_START),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        }

        private fun openAppForStart(context: Context) {
            val creationOptions = ActivityOptions.makeBasic()
            if (Build.VERSION.SDK_INT >= 35) {
                creationOptions.setPendingIntentCreatorBackgroundActivityStartMode(
                    ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED
                )
            }
            val openApp = PendingIntent.getActivity(
                context, 101, VpnController.buildShortcutStartIntent(context),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                creationOptions.toBundle(),
            )
            val sendOptions = ActivityOptions.makeBasic()
            if (Build.VERSION.SDK_INT >= 34) {
                sendOptions.setPendingIntentBackgroundActivityStartMode(
                    ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED
                )
            }
            openApp.send(context, 0, null, null, null, null, sendOptions.toBundle())
        }
    }
}
