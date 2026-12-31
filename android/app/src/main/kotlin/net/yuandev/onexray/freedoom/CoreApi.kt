package net.yuandev.onexray.freedoom

import fcore.Fcore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.withLock
import net.yuandev.onexray.pigeon.FreedoomCoreHostApi

/**
 * FreedoomVPN fcore in the App process. Probes run here, not in the VPN
 * process, so their sockets stay outside the tunnel (the App is excluded
 * from the VPN). Calls block for the probe time, so they run on IO threads;
 * downloads one at a time with the libXray pings (XrayLock), pings in parallel.
 */
class FreedoomCoreApi : FreedoomCoreHostApi {
    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())

    override fun invoke(request: String, callback: (Result<String>) -> Unit) {
        scope.launch {
            // Pings run side by side (a sliding window, notes п. 41): each
            // has its own Xray instance, as fcore already runs several at
            // once. Downloads stay one at a time: they share the connection.
            if (request.contains("\"method\":\"probePing\"")) {
                callback(runCatching { Fcore.invoke(request) })
                return@launch
            }
            XrayLock.mutex.withLock {
                callback(runCatching { Fcore.invoke(request) })
            }
        }
    }
}
