import 'package:onexray/core/constants/preferences.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/launch/app_startup.dart';
import 'package:onexray/service/shared/event_bus/service.dart';

/// `freedoom`: FreedoomVPN welcome (device trial or login) — the App has no
/// FreedoomVPN session yet.
enum LaunchDestination { setup, freedoom, connect }

class LaunchBootstrapService {
  LaunchBootstrapService({Future<bool> Function()? hasFreedoomSession})
    : _hasFreedoomSession =
          hasFreedoomSession ?? LaunchBootstrapService.hasFreedoomSession;

  final Future<bool> Function() _hasFreedoomSession;

  /// Whether the App has a FreedoomVPN session (trial, account or link).
  static Future<bool> hasFreedoomSession() async {
    try {
      return !(await FreedoomServices.instance.session.load()).isEmpty;
    } on Object {
      // Unreadable storage must not block the App; login stays available.
      return true;
    }
  }

  Future<LaunchDestination> resolveDestination() async {
    await _initTheme();
    final privacyAccepted = await PreferencesKey().readPrivacyAccepted();
    if (!privacyAccepted || await PreferencesKey().readFirstRun()) {
      final appStartup = AppStartupService();
      appStartup.suppressConnectOnAppLaunch();
      await appStartup.showMainWindow();
      return LaunchDestination.setup;
    }
    if (!await _hasFreedoomSession()) {
      return LaunchDestination.freedoom;
    }
    return LaunchDestination.connect;
  }

  Future<void> _initTheme() async {
    await AppEventBus.instance.asyncInitTheme();
  }
}
