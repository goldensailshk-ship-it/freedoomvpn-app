import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';
import 'package:onexray/core/tools/platform.dart';
import 'package:onexray/service/freedoom/auto_switch_service.dart';
import 'package:onexray/service/freedoom/mode_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/servers_check_service.dart';

/// The home screen widget (owner, trial run 21.12.2026, notes п. 17 and 30)
/// shows the mode, the server and its ping; speed and traffic come from the
/// VPN service itself. The widget lives in the VPN process; the App writes
/// these values for it (android `TrafficWidgetProvider`), and switches the
/// mode when the widget's «Автовыбор» / «Ручной выбор» opens it.
class FreedoomWidgetSync {
  FreedoomWidgetSync._();

  static final instance = FreedoomWidgetSync._();

  static const _provider = 'net.yuandev.onexray.widget.TrafficWidgetProvider';

  bool _started = false;
  ({String mode, String server, String ping, String vpn})? _last;

  /// The link the widget's mode buttons open the App with.
  static bool isModeUri(Uri uri) =>
      uri.scheme == 'freedoomvpn' && uri.host == 'mode';

  void start() {
    if (_started || !AppPlatform.isAndroid) return;
    _started = true;
    Listenable.merge([
      FreedoomAutoSwitchService.instance.active,
      FreedoomAutoSwitchService.instance.connected,
      FreedoomModeService.instance.state,
      FreedoomServersCheckService.instance.predicted,
      FreedoomServersCheckService.instance.state,
    ]).addListener(() => unawaited(_publish()));
    unawaited(_publish());
    HomeWidget.widgetClicked.listen((uri) => unawaited(_onClick(uri)));
    unawaited(
      HomeWidget.initiallyLaunchedFromHomeWidget()
          .then(_onClick)
          .catchError((Object _) {}),
    );
  }

  /// «Автовыбор» / «Ручной выбор» pressed on the widget: as on «Серверы».
  Future<void> _onClick(Uri? uri) async {
    if (uri == null || !isModeUri(uri)) return;
    final auto = uri.queryParameters['set'] == 'auto';
    final modes = FreedoomModeService.instance;
    final check = FreedoomServersCheckService.instance;
    final current = modes.state.value.node;
    try {
      if (auto) {
        // Any press of «Автовыбор» checks again (owner, 22.12.2026).
        check.stop();
        unawaited(check.autoCheck(first: true));
        if (current != null) await modes.chooseNode(null);
        return;
      }
      if (current != null) return;
      final names = await FreedoomNodesService().names();
      final last = await modes.lastManual();
      final target = last != null && names.contains(last)
          ? last
          : (names.isEmpty ? null : names.first);
      if (target == null) return;
      check.stop();
      await modes.chooseNode(target);
    } on Object {
      // A restart cut short by another one; the screens show the mode.
    }
  }

  Future<void> _publish() async {
    final auto = FreedoomAutoSwitchService.instance;
    final manual = FreedoomModeService.instance.state.value.node;
    final connected = auto.connected.value;
    // «Автовыбор»: the node in use (VPN on) or the one it would choose;
    // «Ручной выбор»: the person's server. Empty while not known yet.
    final server =
        manual ??
        (connected
            ? auto.active.value
            : FreedoomServersCheckService.instance.predicted.value) ??
        '';
    final delay =
        FreedoomServersCheckService.instance.state.value.delays[server];
    final next = (
      mode: manual == null ? 'auto' : 'manual',
      server: server,
      ping: delay?.toString() ?? '',
      vpn: connected ? 'on' : 'off',
    );
    if (next == _last) return;
    _last = next;
    try {
      await HomeWidget.saveWidgetData<String>('fv_mode', next.mode);
      await HomeWidget.saveWidgetData<String>('fv_server', next.server);
      await HomeWidget.saveWidgetData<String>('fv_ping', next.ping);
      await HomeWidget.saveWidgetData<String>('fv_vpn', next.vpn);
      await HomeWidget.updateWidget(qualifiedAndroidName: _provider);
    } on Object {
      // The widget keeps its last values.
    }
  }
}
