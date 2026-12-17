package net.yuandev.onexray.freedoom

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File
import net.yuandev.onexray.pigeon.FreedoomUpdateHostApi

/**
 * Starts the system installer for an update APK that the Dart side has
 * downloaded into cacheDir/updates and checked against the SHA-256 from
 * GET /app/version. Android itself refuses an APK signed with another key.
 */
class FreedoomUpdateApi(private val context: Context) : FreedoomUpdateHostApi {
    override fun install(apkPath: String): String {
        val updates = File(context.cacheDir, "updates").canonicalFile
        val apk = File(apkPath).canonicalFile
        if (apk.parentFile != updates || !apk.isFile || !apk.name.endsWith(".apk")) {
            return "failed"
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !context.packageManager.canRequestPackageInstalls()
        ) {
            val settings = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:${context.packageName}"),
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            return try {
                context.startActivity(settings)
                "permission"
            } catch (_: ActivityNotFoundException) {
                "failed"
            }
        }
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.updates", apk)
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            context.startActivity(intent)
            "started"
        } catch (_: ActivityNotFoundException) {
            "failed"
        }
    }
}
