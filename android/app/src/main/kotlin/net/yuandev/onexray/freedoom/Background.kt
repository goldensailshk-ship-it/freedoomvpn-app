package net.yuandev.onexray.freedoom

import android.annotation.SuppressLint
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import com.elvishew.xlog.XLog
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * The App's work in the background (owner, 23.12.2026, notes п. 37):
 * - the battery-optimization exemption, asked by the system window, so the
 *   phone does not cut the App's network when it needs it;
 * - Xiaomi / Redmi / POCO: «Автозапуск» and «Контроль активности» can be
 *   set by hand only — the App opens the phone's screen for them;
 * - the speed step of «Пинг» in [FreedoomSpeedService], which goes on when
 *   the App is minimized or closed.
 */
class FreedoomBackground(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, CHANNEL)

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "unrestricted" -> result.success(unrestricted(context))
                    "askUnrestricted" -> result.success(askUnrestricted())
                    "xiaomi" -> result.success(xiaomi())
                    "openPhoneSettings" -> result.success(openPhoneSettings())
                    "speedPrepare" -> result.success(
                        FreedoomSpeedService.prepare(context),
                    )
                    "speedStart" -> result.success(
                        FreedoomSpeedService.start(context, call.arguments as String),
                    )
                    "speedNow" -> {
                        FreedoomSpeedService.now(context)
                        result.success(null)
                    }
                    "speedStop" -> {
                        FreedoomSpeedService.stop(context)
                        result.success(null)
                    }
                    "speedRead" -> result.success(FreedoomSpeedService.read(context))
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                XLog.w("FreedoomBackground: ${call.method} failed", error)
                result.success(null)
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
    }

    @SuppressLint("BatteryLife")
    private fun askUnrestricted(): Boolean {
        if (unrestricted(context)) return true
        return start(
            Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                .setData(Uri.parse("package:${context.packageName}")),
        ) || start(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
    }

    private fun xiaomi(): Boolean {
        val maker = "${Build.MANUFACTURER} ${Build.BRAND}".lowercase()
        return listOf("xiaomi", "redmi", "poco").any { maker.contains(it) }
    }

    private fun openPhoneSettings(): Boolean {
        if (xiaomi()) {
            // HyperOS / MIUI: the App's «Автозапуск» and «Контроль активности».
            val miui = listOf(
                Intent("miui.intent.action.APP_PERM_EDITOR")
                    .setClassName(
                        "com.miui.securitycenter",
                        "com.miui.permcenter.permissions.PermissionsEditorActivity",
                    )
                    .putExtra("extra_pkgname", context.packageName),
                Intent().setComponent(
                    ComponentName(
                        "com.miui.securitycenter",
                        "com.miui.permcenter.autostart.AutoStartManagementActivity",
                    ),
                ),
            )
            for (intent in miui) {
                if (start(intent)) return true
            }
        }
        return start(
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                .setData(Uri.parse("package:${context.packageName}")),
        )
    }

    private fun start(intent: Intent): Boolean = try {
        if (context !is android.app.Activity) {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(intent)
        true
    } catch (error: Exception) {
        XLog.w("FreedoomBackground: ${intent.action ?: intent.component} not opened", error)
        false
    }

    companion object {
        const val CHANNEL = "net.yuandev.onexray/freedoom_background"

        fun unrestricted(context: Context): Boolean {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
            val power = context.getSystemService(PowerManager::class.java) ?: return true
            return power.isIgnoringBatteryOptimizations(context.packageName)
        }

        fun file(context: Context, name: String) = File(context.filesDir, name)
    }
}
