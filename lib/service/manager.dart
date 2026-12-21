import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:onexray/core/freedoom/features.dart';
import 'package:onexray/core/network/client.dart';
import 'package:onexray/core/pigeon/host_api.dart';
import 'package:onexray/core/tools/logger.dart';
import 'package:onexray/core/proxy/host.dart';
import 'package:onexray/service/advanced/platform_policy.dart';
import 'package:onexray/service/launch/app_startup.dart';
import 'package:onexray/service/advanced/xray/data_update/scheduler.dart';
import 'package:onexray/service/connect/coordinator.dart';
import 'package:onexray/service/connect/platform_requirements.dart';
import 'package:onexray/service/advanced/xray/geodata/service.dart';
import 'package:onexray/service/advanced/local_api/service.dart';
import 'package:onexray/service/launch/storage_preparation.dart';
import 'package:onexray/service/shared/menu/short_cut/service.dart';
import 'package:onexray/service/shared/menu/tray/service.dart';
import 'package:onexray/service/shared/menu/window/service.dart';
import 'package:onexray/service/shared/notification/service.dart';
import 'package:onexray/service/freedoom/auto_switch_service.dart';
import 'package:onexray/service/freedoom/country_service.dart';
import 'package:onexray/service/freedoom/node_watch_service.dart';
import 'package:onexray/service/freedoom/node_history_service.dart';
import 'package:onexray/service/freedoom/notifications_service.dart';
import 'package:onexray/service/freedoom/mode_service.dart';
import 'package:onexray/service/freedoom/servers_check_service.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';
import 'package:onexray/service/freedoom/telemetry_service.dart';
import 'package:onexray/service/freedoom/widget_sync.dart';
import 'package:onexray/service/shared/ping/service.dart';
import 'package:onexray/service/shared/share/service.dart';
import 'package:onexray/service/shared/apple_widget/service.dart';
import 'package:onexray/service/advanced/tunnel/android/automation/service.dart';

abstract final class ServiceManager {
  static Future<void>? _initFuture;
  static var _initialized = false;

  static Future<void> serviceInit(BuildContext context) {
    if (_initialized) {
      return Future.value();
    }
    final initFuture = _initFuture;
    if (initFuture != null) {
      return initFuture;
    }

    final nextInitFuture = _serviceInitWithFailureRecovery(context);
    _initFuture = nextInitFuture;
    return nextInitFuture;
  }

  static Future<void> _serviceInitWithFailureRecovery(
    BuildContext context,
  ) async {
    try {
      await _serviceInit(context);
    } catch (error, stackTrace) {
      _initFuture = null;
      try {
        await AppStartupService().showMainWindow();
      } catch (windowError, windowStackTrace) {
        ygLogger(
          "show window after startup failure error: "
          "$windowError\n$windowStackTrace",
        );
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  static Future<void> _serviceInit(BuildContext context) async {
    await AppleWidgetService().initialize();
    final databaseWasMissing = await StoragePreparation.ensureReady();
    await _runInit("NetClient", () => NetClient().asyncInit());
    await GeoDataService().ensureInstalled(
      resetOrphanedFiles: databaseWasMissing,
    );
    final configuration = await ConnectionCoordinator.instance.configuration;
    final proxyMode = configuration.policy.usesProxy(connectionPlatform);
    await DesktopProxyHost().recover();
    await ConnectionPlatformRequirements().ensureRuntime(proxyMode: proxyMode);
    // Recovery must succeed before external commands or automatic connection
    // are enabled. The legacy Profile runtime must not initialize alongside it.
    await ConnectionCoordinator.instance.initialize(
      requestPermission: proxyMode
          ? null
          : AppHostApi().requestPlatformPermission,
    );
    // Recover only the admission marker after storage and runtime are ready.
    await AndroidAutomationService().setStartBlocked(false);
    await _runInit(
      "NotificationService",
      () => NotificationService().asyncInit(),
    );
    await _runInit("TrayService", () => TrayService().init());
    await _runInit("WindowService", () => WindowService().asyncInit());
    await _runInit("ShareService", () => ShareService().init());
    await _runInit(
      "AppStartupService",
      () => AppStartupService().handleServicesReady(),
    );
    BackgroundTaskService().init(
      vpnConnected:
          ConnectionCoordinator.instance.state.value.phase ==
          ConnectionPhase.connected,
    );
    _initialized = true;
    // FreedoomVPN: no local HTTP API and no OneXray update check; the App
    // has its own updater (GET /app/version).
    // FreedoomVPN: OneXray pings every subscription row in the background
    // through the same Xray lock as the servers screen; our own checks
    // cover the nodes, so it runs only with the hidden OneXray functions.
    if (freedoomOneXrayExtras) PingService().startAutomatic();
    // FreedoomVPN: retries limited nodes on network change and by timer.
    FreedoomNodeHistoryService.instance.start();
    // FreedoomVPN: switches nodes while the VPN runs (automatic mode).
    FreedoomAutoSwitchService.instance.start();
    // FreedoomVPN: watches the traffic of the running node.
    FreedoomNodeWatchService.instance.start();
    // FreedoomVPN: automatic server mode by country.
    FreedoomCountryService.instance.start();
    // FreedoomVPN: anonymous node check reports every 10 minutes.
    FreedoomTelemetryService.instance.start();
    // FreedoomVPN: heartbeat and service messages.
    FreedoomNotificationsService.instance.start();
    FreedoomWidgetSync.instance.start();
    // FreedoomVPN: the subscription is loaded again on every start.
    unawaited(() async {
      await FreedoomSubscriptionSource.refreshOnStart();
      // The last mode stays; then the servers are measured as it says.
      try {
        await FreedoomModeService.instance.ensureChoice();
      } on Object {
        // Measured with what is stored.
      }
      await FreedoomServersCheckService.instance.startupCheck();
    }());
  }

  static Future<void> _runInit(
    String name,
    FutureOr<void> Function() init,
  ) async {
    try {
      await init();
    } catch (e, stackTrace) {
      ygLogger("$name init error: $e\n$stackTrace");
    }
  }

  static void serviceDispose() {
    unawaited(LocalApiService.instance.stop());
    PingService().stopAutomatic();
    _initFuture = null;
    _initialized = false;
    TrayService().dispose();
    ShareService().dispose();
    AppleWidgetService().dispose();
    ShortCutService().detach();
    WindowService().dispose();
    BackgroundTaskService().dispose();
  }
}
