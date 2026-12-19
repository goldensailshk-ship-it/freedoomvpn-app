package net.yuandev.onexray.freedoom

import android.annotation.SuppressLint
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import net.yuandev.onexray.pigeon.FreedoomDeviceHostApi
import net.yuandev.onexray.pigeon.FreedoomDeviceInfo

/**
 * Raw device data for FreedoomVPN. ANDROID_ID is stable across reinstalls of the
 * same signed App (Android 8+: per signing key and user; Android 7.x: per device)
 * and changes after a factory reset, which matches the "one device trial" rule.
 * The Dart side hashes it; the raw value never leaves the device.
 */
class FreedoomDeviceApi(private val context: Context) : FreedoomDeviceHostApi {
    @SuppressLint("HardwareIds")
    override fun read(): FreedoomDeviceInfo {
        val androidId = Settings.Secure.getString(
            context.contentResolver,
            Settings.Secure.ANDROID_ID,
        ).orEmpty()
        val model = listOf(Build.MANUFACTURER, Build.MODEL)
            .filter { it.isNotBlank() }
            .distinct()
            .joinToString(" ")
        return FreedoomDeviceInfo(
            deviceId = androidId,
            model = model,
            osVersion = Build.VERSION.RELEASE.orEmpty(),
            abi = Build.SUPPORTED_ABIS.firstOrNull(),
        )
    }

    override fun openVpnSettings(): Boolean = try {
        context.startActivity(
            Intent(Settings.ACTION_VPN_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        )
        true
    } catch (_: ActivityNotFoundException) {
        false
    }
}
