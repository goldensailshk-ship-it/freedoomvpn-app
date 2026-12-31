package net.yuandev.onexray.freedoom

import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest

/**
 * The physical network (Wi-Fi, mobile, Ethernet) under the VPN.
 *
 * Trial run 27.12.2026 (notes п. 45): for the App, Android's default network
 * was the VPN while it ran. A VPN network reports the transport of the
 * network under it (Wi-Fi) but its own link (tun address, DNS, metered), so
 * every restart of our VPN looked like another Wi-Fi and «сети нет» — checks
 * paused and the saved results of the network were not found. Everything
 * here skips VPN networks.
 */
object FreedoomPhysicalNetwork {
    /** Events of physical networks only. */
    val request: NetworkRequest = NetworkRequest.Builder()
        .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
        .build()

    /**
     * The default network when it is not a VPN; otherwise the physical one
     * Android would use: checked internet first, then Wi-Fi / Ethernet
     * before mobile.
     */
    fun current(connectivity: ConnectivityManager): Network? {
        val active = connectivity.activeNetwork
        val activeCaps = active?.let { connectivity.getNetworkCapabilities(it) }
        if (active != null && activeCaps != null &&
            !activeCaps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
        ) {
            return active
        }
        @Suppress("DEPRECATION")
        val candidates = connectivity.allNetworks.mapNotNull { network ->
            connectivity.getNetworkCapabilities(network)
                ?.takeIf {
                    !it.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                        it.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                }
                ?.let { network to it }
        }
        return candidates.maxByOrNull { (_, caps) -> rank(caps) }?.first
    }

    private fun rank(caps: NetworkCapabilities): Int {
        var score = 0
        if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) score += 4
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
        ) {
            score += 2
        }
        return score
    }
}
