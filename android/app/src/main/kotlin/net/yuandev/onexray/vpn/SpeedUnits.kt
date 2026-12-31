package net.yuandev.onexray.vpn

import android.content.Context
import net.yuandev.onexray.R
import java.util.Locale

/** Sizes as FreedoomVPN shows them: steps of 1000 (B, KB, MB, GB). */
object SpeedUnits {
    fun unitOf(bytes: Long): Int {
        var unit = 0
        var value = bytes.toDouble()
        while (value >= 1000 && unit < 3) {
            value /= 1000
            unit++
        }
        return unit
    }

    fun number(bytes: Long, unit: Int): String {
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

    fun unitName(context: Context, unit: Int): String = context.getString(when (unit) {
        0 -> R.string.traffic_unit_b
        1 -> R.string.traffic_unit_kb
        2 -> R.string.traffic_unit_mb
        else -> R.string.traffic_unit_gb
    })

    /** «1.2» with one decimal at most, for the small status bar icon. */
    fun shortNumber(bytes: Long, unit: Int): String {
        if (unit == 0) return bytes.toString()
        var value = bytes.toDouble()
        repeat(unit) { value /= 1000 }
        val digits = if (value >= 10) 0 else 1
        return String.format(Locale.getDefault(), "%.${digits}f", value)
    }
}
