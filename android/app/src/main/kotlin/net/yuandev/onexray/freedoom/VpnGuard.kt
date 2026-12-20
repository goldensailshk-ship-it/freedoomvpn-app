package net.yuandev.onexray.freedoom

import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.ParcelFileDescriptor
import com.elvishew.xlog.XLog
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import net.yuandev.onexray.vpn.VpnController

/**
 * Another app's VPN (INCY and the like) carries the App's own traffic, so
 * server checks would measure that VPN. Android stops another app's VPN only
 * when this App takes the VPN slot. [clear] does that for a moment and gives
 * it back at once: no connection of ours, the connect button does not change
 * (owner, trial run 21.12.2026).
 */
class FreedoomVpnGuard(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, CHANNEL)
    private val scope = CoroutineScope(Dispatchers.Main + SupervisorJob())

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "vpnActive" -> result.success(vpnActive(context))
                "clearForeignVpn" -> scope.launch {
                    val cleared = try {
                        clear()
                    } catch (error: Exception) {
                        XLog.w("FreedoomVpnGuard: clear failed", error)
                        false
                    }
                    result.success(cleared)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        scope.cancel()
    }

    private suspend fun clear(): Boolean {
        if (!vpnActive(context)) return false
        // Consent must already be given: no dialog for a check.
        val dialog = withContext(Dispatchers.IO) { VpnService.prepare(context) }
        if (dialog != null) return false
        VpnController.rememberConsent(context)
        // Taking the VPN slot usually stops the other VPN at once.
        if (waitGone(1_500)) return true
        // Else a moment of our own tunnel, closed right away.
        context.startService(Intent(context, FreedoomVpnFlashService::class.java))
        delay(FreedoomVpnFlashService.HOLD_MS + 600)
        return waitGone(2_000)
    }

    private suspend fun waitGone(timeoutMs: Long): Boolean {
        var waited = 0L
        while (waited < timeoutMs) {
            if (!vpnActive(context)) return true
            delay(100)
            waited += 100
        }
        return !vpnActive(context)
    }

    companion object {
        const val CHANNEL = "net.yuandev.onexray/freedoom_vpn_guard"

        /** A VPN network serves this process (ours or another app's). */
        @Suppress("DEPRECATION")
        fun vpnActive(context: Context): Boolean {
            val connectivity =
                context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            return connectivity.allNetworks.any { network ->
                connectivity.getNetworkCapabilities(network)
                    ?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
            }
        }
    }
}

/** A tunnel with no routes, held for [HOLD_MS] and closed: see [FreedoomVpnGuard]. */
class FreedoomVpnFlashService : VpnService() {
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        Thread {
            var tun: ParcelFileDescriptor? = null
            try {
                tun = Builder()
                    .setSession("FreedoomVPN")
                    .addAddress("10.111.222.1", 32)
                    .establish()
                Thread.sleep(HOLD_MS)
            } catch (error: Exception) {
                XLog.w("FreedoomVpnFlashService: flash failed", error)
            } finally {
                try {
                    tun?.close()
                } catch (_: Exception) {
                }
                stopSelf(startId)
            }
        }.start()
        return START_NOT_STICKY
    }

    companion object {
        const val HOLD_MS = 600L
    }
}
