package net.yuandev.onexray.freedoom

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.telephony.TelephonyManager
import io.flutter.plugin.common.BinaryMessenger
import java.net.Inet6Address
import java.security.MessageDigest
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import net.yuandev.onexray.pigeon.FreedoomNetworkFlutterApi
import net.yuandev.onexray.pigeon.FreedoomNetworkHostApi
import net.yuandev.onexray.pigeon.FreedoomNetworkInfo

/**
 * The underlying network of the App process for per-network node history.
 * The physical network under the VPN (FreedoomPhysicalNetwork): a VPN
 * network is never read. Needs no permissions: no Wi-Fi name, location or phone state.
 * - Wi-Fi / Ethernet: hash of default gateway, DNS servers and the IPv6 /64
 *   prefix (LinkProperties).
 * - Mobile: operator MCC-MNC (TelephonyManager.getNetworkOperator).
 */
class FreedoomNetworkApi(
    private val context: Context,
    messenger: BinaryMessenger,
) : FreedoomNetworkHostApi {
    private val connectivity =
        context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val flutterApi = FreedoomNetworkFlutterApi(messenger)
    private val scope = CoroutineScope(Dispatchers.Main + SupervisorJob())
    private var lastKey: String? = null

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) =
            report()

        override fun onLinkPropertiesChanged(network: Network, link: LinkProperties) =
            report()

        override fun onLost(network: Network) = report()
    }

    fun start() {
        runCatching {
            connectivity.registerNetworkCallback(FreedoomPhysicalNetwork.request, callback)
        }
    }

    fun dispose() {
        runCatching { connectivity.unregisterNetworkCallback(callback) }
        scope.cancel()
    }

    override fun current(): FreedoomNetworkInfo = read()

    private fun report() {
        val info = read()
        if (info.key == lastKey) return
        lastKey = info.key
        scope.launch { runCatching { flutterApi.changed(info) } }
    }

    private fun read(): FreedoomNetworkInfo {
        val network = FreedoomPhysicalNetwork.current(connectivity)
            ?: return FreedoomNetworkInfo(kind = "none", key = "none")
        val caps = connectivity.getNetworkCapabilities(network)
        val link = connectivity.getLinkProperties(network)
        return when {
            caps == null -> FreedoomNetworkInfo(kind = "none", key = "none")
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> {
                val telephony =
                    context.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
                val operator = runCatching { telephony?.networkOperator }.getOrNull()
                val name = runCatching { telephony?.networkOperatorName }.getOrNull()
                FreedoomNetworkInfo(
                    kind = "mobile",
                    key = "mobile:" + (operator?.takeIf { it.isNotBlank() } ?: "unknown"),
                    operatorName = name?.takeIf { it.isNotBlank() },
                )
            }
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ->
                FreedoomNetworkInfo(kind = "wifi", key = "wifi:" + fingerprint(link))
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ->
                FreedoomNetworkInfo(kind = "ethernet", key = "ethernet:" + fingerprint(link))
            else -> FreedoomNetworkInfo(kind = "other", key = "other:" + fingerprint(link))
        }
    }

    private fun fingerprint(link: LinkProperties?): String {
        if (link == null) return "unknown"
        val gateways = link.routes
            .filter { it.isDefaultRoute }
            .mapNotNull { it.gateway?.hostAddress }
            .sorted()
        val dns = link.dnsServers.mapNotNull { it.hostAddress }.sorted()
        val prefixes = link.linkAddresses
            .map { it.address }
            .filterIsInstance<Inet6Address>()
            .filter { !it.isLinkLocalAddress && !it.isSiteLocalAddress }
            .map { address -> address.address.take(8).joinToString("") { "%02x".format(it) } }
            .sorted()
        val text = "${gateways.joinToString(",")}|${dns.joinToString(",")}|" +
            prefixes.distinct().joinToString(",")
        val digest = MessageDigest.getInstance("SHA-256").digest(text.toByteArray())
        return digest.take(8).joinToString("") { "%02x".format(it) }
    }
}
