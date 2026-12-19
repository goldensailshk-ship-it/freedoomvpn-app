package net.yuandev.onexray.freedoom

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.UserManager

/**
 * Another VPN app set as «Постоянный VPN» (Always-on) in Android settings.
 *
 * Android does not let an App read which package is always-on. When one is,
 * the system closes the VPN consent dialog at once without asking the user
 * (AOSP ConfirmDialog: "Can't prepare new vpn app when another vpn is
 * always-on"). Without it, FreedoomVPN simply takes the tunnel over and the
 * system turns the other VPN app off.
 */
object AlwaysOnVpn {
    /** Message of the denied VPN permission; the Dart side shows its dialog. */
    const val MESSAGE = "freedoom:always_on_vpn"

    /** Faster than anyone can read and refuse the consent dialog. */
    private const val INSTANT_MS = 600L

    /** Quick refusal while another app's VPN network is up. */
    private const val QUICK_MS = 2000L

    /** Whether a refusal after [elapsedMs] came from another always-on VPN. */
    fun blocksAfterRefusal(context: Context, elapsedMs: Long): Boolean {
        if (elapsedMs > QUICK_MS) return false
        // A device policy that forbids VPN setup also closes the dialog.
        val users = context.getSystemService(UserManager::class.java)
        if (users?.hasUserRestriction(UserManager.DISALLOW_CONFIG_VPN) == true) return false
        // Consent may have been granted meanwhile (another prompt, settings).
        if (VpnService.prepare(context) == null) return false
        return elapsedMs < INSTANT_MS || otherVpnActive(context)
    }

    /** A VPN network is up; FreedoomVPN has none without permission. */
    @Suppress("DEPRECATION")
    private fun otherVpnActive(context: Context): Boolean {
        val connectivity = context.getSystemService(ConnectivityManager::class.java) ?: return false
        return try {
            connectivity.allNetworks.any { network ->
                connectivity.getNetworkCapabilities(network)
                    ?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
            }
        } catch (_: SecurityException) {
            false
        }
    }
}
