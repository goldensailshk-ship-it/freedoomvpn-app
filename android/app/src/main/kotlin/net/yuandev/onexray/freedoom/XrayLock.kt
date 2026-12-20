package net.yuandev.onexray.freedoom

import kotlinx.coroutines.sync.Mutex

/**
 * One lock for every temporary Xray core of the App process: libXray pings
 * (HostApi.invoke) and fcore probes (FreedoomCoreApi). Temporary cores
 * share process-global Xray state, so they never run at the same time.
 */
object XrayLock {
    val mutex = Mutex()
}
