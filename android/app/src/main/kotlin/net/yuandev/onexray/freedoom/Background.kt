package net.yuandev.onexray.freedoom

import android.annotation.SuppressLint
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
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
 *   the App is minimized or closed;
 * - Android's messages about the physical network under the VPN
 *   ([FreedoomPhysicalNetwork], never the VPN's own): its estimate of the speed, «internet
 *   checked», roaming, suspended, lost — sent to the App as `link` (notes
 *   п. 41: «стало лучше / хуже» for the «разведка»).
 */
class FreedoomBackground(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, CHANNEL)
    private val main = Handler(Looper.getMainLooper())
    private val connectivity =
        context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

    // Physical networks only (FreedoomPhysicalNetwork): the restart of our
    // VPN is not «сети нет», its link is not the Wi-Fi's.
    private val linkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) =
            send(physicalLink())

        override fun onLost(network: Network) = send(physicalLink())
    }

    private fun physicalLink(): Map<String, Any?> =
        FreedoomPhysicalNetwork.current(connectivity)
            ?.let { connectivity.getNetworkCapabilities(it) }
            ?.let { describe(it) }
            ?: mapOf("kind" to "none", "lost" to true)

    init {
        runCatching {
            connectivity.registerNetworkCallback(FreedoomPhysicalNetwork.request, linkCallback)
        }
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
                    "speedStop" -> {
                        FreedoomSpeedService.stop(context)
                        result.success(null)
                    }
                    "zone" -> result.success(zone())
                    "link" -> result.success(physicalLink())
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                XLog.w("FreedoomBackground: ${call.method} failed", error)
                result.success(null)
            }
        }
    }

    /**
     * The zone (TAC / LAC) of the registered cell: a group of neighbouring
     * cells. Android gives it only with the location permission.
     */
    @SuppressLint("MissingPermission")
    private fun zone(): String? = runCatching {
        val telephony = context.getSystemService(Context.TELEPHONY_SERVICE)
            as? android.telephony.TelephonyManager ?: return null
        val cell = telephony.allCellInfo?.firstOrNull { it.isRegistered } ?: return null
        when (cell) {
            is android.telephony.CellInfoLte ->
                cell.cellIdentity.tac.takeIf { it in 0..65535 }?.let { "tac$it" }
            is android.telephony.CellInfoWcdma ->
                cell.cellIdentity.lac.takeIf { it in 0..65535 }?.let { "lac$it" }
            is android.telephony.CellInfoGsm ->
                cell.cellIdentity.lac.takeIf { it in 0..65535 }?.let { "lac$it" }
            else -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                cell is android.telephony.CellInfoNr
            ) {
                (cell.cellIdentity as? android.telephony.CellIdentityNr)
                    ?.tac?.takeIf { it in 0..16777215 }?.let { "tac$it" }
            } else {
                null
            }
        }
    }.getOrNull()

    fun dispose() {
        runCatching { connectivity.unregisterNetworkCallback(linkCallback) }
        channel.setMethodCallHandler(null)
    }

    private var lastLink: Map<String, Any?>? = null

    private fun send(link: Map<String, Any?>) {
        main.post {
            // Events of another physical network (mobile under Wi-Fi) repeat
            // the same picture: send it once.
            if (link == lastLink) return@post
            lastLink = link
            runCatching { channel.invokeMethod("link", link) }
        }
    }

    private fun describe(caps: NetworkCapabilities): Map<String, Any?> = mapOf(
        "kind" to when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "mobile"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            else -> "other"
        },
        "validated" to caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED),
        "roaming" to !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_ROAMING),
        "suspended" to (
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_SUSPENDED)
            ),
        "metered" to !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED),
        "downKbps" to caps.linkDownstreamBandwidthKbps,
        "upKbps" to caps.linkUpstreamBandwidthKbps,
        "signal" to (
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                caps.signalStrength.takeIf { it != NetworkCapabilities.SIGNAL_STRENGTH_UNSPECIFIED }
            } else {
                null
            }
            ),
        "lost" to false,
    )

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
