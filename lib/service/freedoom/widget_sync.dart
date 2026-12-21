import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';
import 'package:onexray/core/tools/platform.dart';
import 'package:onexray/service/freedoom/auto_switch_service.dart';
import 'package:onexray/service/freedoom/mode_service.dart';
import 'package:onexray/service/freedoom/servers_check_service.dart';

/// The home screen widget shows the mode, the server and its ping (owner,
/// trial run 21.12.2026). The widget lives in the VPN process; the App
/// writes these three values for it (android `TrafficWidgetProvider`).
class FreedoomWidgetSync {
  FreedoomWidgetSync._();

  static final instance = FreedoomWidgetSync._();

  static const _provider = 'net.yuandev.onexray.widget.TrafficWidgetProvider';

  bool _started = false;
  ({String mode, String server, String ping})? _last;

  void start() {
    if (_started || !AppPlatform.isAndroid) return;
    _started = true;
    Listenable.merge([
      FreedoomAutoSwitchService.instance.active,
      FreedoomModeService.instance.state,
      FreedoomServersCheckService.instance.predicted,
      FreedoomServersCheckService.instance.state,
    ]).addListener(() => unawaited(_publish()));
    unawaited(_publish());
  }

  Future<void> _publish() async {
    final manual = FreedoomModeService.instance.state.value.node;
    final server =
        FreedoomAutoSwitchService.instance.active.value ??
        (manual ?? FreedoomServersCheckService.instance.predicted.value) ??
        '';
    final delay =
        FreedoomServersCheckService.instance.state.value.delays[server];
    final next = (
      mode: manual == null ? 'auto' : 'manual',
      server: server,
      ping: delay?.toString() ?? '',
    );
    if (next == _last) return;
    _last = next;
    try {
      await HomeWidget.saveWidgetData<String>('fv_mode', next.mode);
      await HomeWidget.saveWidgetData<String>('fv_server', next.server);
      await HomeWidget.saveWidgetData<String>('fv_ping', next.ping);
      await HomeWidget.updateWidget(qualifiedAndroidName: _provider);
    } on Object {
      // The widget keeps its last values.
    }
  }
}
