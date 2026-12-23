package net.yuandev.onexray

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import androidx.core.splashscreen.SplashScreen.Companion.installSplashScreen
import com.elvishew.xlog.XLog
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import net.yuandev.onexray.pigeon.AppFlutterApi
import net.yuandev.onexray.pigeon.AppHostApi
import net.yuandev.onexray.pigeon.BridgeHostApi
import net.yuandev.onexray.pigeon.BackupHostApi
import net.yuandev.onexray.pigeon.BackupApi
import net.yuandev.onexray.pigeon.FileExportHostApi
import net.yuandev.onexray.pigeon.FileExportApi
import net.yuandev.onexray.vpn.OneVpnService
import net.yuandev.onexray.automation.AutomationApi
import net.yuandev.onexray.pigeon.AndroidAutomationHostApi
import net.yuandev.onexray.pigeon.FreedoomCoreHostApi
import net.yuandev.onexray.pigeon.FreedoomDeviceHostApi
import net.yuandev.onexray.freedoom.FreedoomBackground
import net.yuandev.onexray.freedoom.FreedoomCoreApi
import net.yuandev.onexray.freedoom.FreedoomSpeedService
import net.yuandev.onexray.freedoom.FreedoomDeviceApi
import net.yuandev.onexray.freedoom.FreedoomNetworkApi
import net.yuandev.onexray.freedoom.FreedoomUpdateApi
import net.yuandev.onexray.freedoom.FreedoomVpnGuard
import net.yuandev.onexray.pigeon.FreedoomUpdateHostApi
import net.yuandev.onexray.pigeon.FreedoomNetworkHostApi

class MainActivity : FlutterFragmentActivity() {

    private val hostApi = AppHostApi(this)
    private val backupApi = BackupApi(this)
    private val fileExportApi = FileExportApi(this)
    private var vpnStatusReceiver: BroadcastReceiver? = null
    private var networkApi: FreedoomNetworkApi? = null
    private var vpnGuard: FreedoomVpnGuard? = null
    private var background: FreedoomBackground? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        installSplashScreen()
        super.onCreate(savedInstanceState)
        registerVpnStatusReceiver()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val flutterApi = AppFlutterApi(flutterEngine.dartExecutor)
        BridgeHostApi.setUp(flutterEngine.dartExecutor, hostApi)
        BackupHostApi.setUp(flutterEngine.dartExecutor, backupApi)
        FileExportHostApi.setUp(flutterEngine.dartExecutor, fileExportApi)
        AndroidAutomationHostApi.setUp(flutterEngine.dartExecutor, AutomationApi(this))
        FreedoomDeviceHostApi.setUp(flutterEngine.dartExecutor, FreedoomDeviceApi(this))
        FreedoomCoreHostApi.setUp(flutterEngine.dartExecutor, FreedoomCoreApi())
        FreedoomUpdateHostApi.setUp(flutterEngine.dartExecutor, FreedoomUpdateApi(this))
        networkApi?.dispose()
        networkApi = FreedoomNetworkApi(this, flutterEngine.dartExecutor).also {
            FreedoomNetworkHostApi.setUp(flutterEngine.dartExecutor, it)
            it.start()
        }

        vpnGuard?.dispose()
        vpnGuard = FreedoomVpnGuard(this, flutterEngine.dartExecutor)
        background?.dispose()
        background = FreedoomBackground(this, flutterEngine.dartExecutor)

        hostApi.onInit(flutterApi)
    }

    // 接收器在 onCreate 中注册、onDestroy 中注销，避免在 onPause（系统弹窗导致 Activity 暂停）
    // 期间错过 OneVpnService 发出的 VPN 状态广播，否则 Dart 侧会因收不到 CONNECTED 而超时断开。
    @SuppressLint("UnspecifiedRegisterReceiverFlag")
    private fun registerVpnStatusReceiver() {
        if (vpnStatusReceiver != null) {
            return
        }
        vpnStatusReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action == OneVpnService.ACTION_VPN_STATUS) {
                    val running = intent.getBooleanExtra(OneVpnService.EXTRA_RUNNING, false)
                    val starting = intent.getBooleanExtra(OneVpnService.EXTRA_STARTING, false)
                    val startRequestId = intent.getLongExtra(OneVpnService.EXTRA_START_REQUEST_ID, 0L)
                    XLog.d("MainActivity: received VPN status changed: $running starting=$starting request=$startRequestId")
                    // 将状态交给现有 hostApi（可触发 Flutter 通知或内部状态更新）
                    hostApi.onVpnStatusChanged(
                        running,
                        intent.getStringExtra(OneVpnService.EXTRA_ERROR),
                        startRequestId,
                        starting,
                    )
                }
            }
        }
        val filter = IntentFilter(OneVpnService.ACTION_VPN_STATUS).apply {
            priority = IntentFilter.SYSTEM_HIGH_PRIORITY
        }
        vpnStatusReceiver?.let {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(it, filter, RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(it, filter)
            }
        }
    }

    override fun onDestroy() {
        // The App is closed: a waiting speed job of «Пинг» starts now and
        // finishes in its service (notes п. 37).
        if (isFinishing) FreedoomSpeedService.now(this)
        background?.dispose()
        background = null
        vpnGuard?.dispose()
        vpnGuard = null
        networkApi?.dispose()
        networkApi = null
        backupApi.dispose()
        fileExportApi.dispose()
        hostApi.onDestroy()
        // 防御式注销
        vpnStatusReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (_: Exception) {
            }
        }
        vpnStatusReceiver = null
        super.onDestroy()
    }
}
