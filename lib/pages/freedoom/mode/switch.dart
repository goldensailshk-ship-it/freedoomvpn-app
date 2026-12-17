import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/service/freedoom/mode_service.dart';

/// «Зарубежный интернет» / «Российские сервисы» on the main screen; hidden
/// when the configuration has no Russian nodes. Choosing by hand turns
/// automatic mode choice off and reconnects when connected.
class FreedoomModeSwitch extends StatefulWidget {
  const FreedoomModeSwitch({super.key, this._service});

  final FreedoomModeService? _service;

  @override
  State<FreedoomModeSwitch> createState() => _FreedoomModeSwitchState();
}

class _FreedoomModeSwitchState extends State<FreedoomModeSwitch> {
  late final service = widget._service ?? FreedoomModeService.instance;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(service.load().catchError((Object _) => service.state.value));
  }

  Future<void> _select(String mode) async {
    if (busy || mode == service.state.value.mode) return;
    setState(() => busy = true);
    try {
      await service.setMode(mode);
    } on Object {
      // The mode is saved before the reconnect; the screen shows the state.
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<FreedoomModeState>(
        valueListenable: service.state,
        builder: (context, state, _) {
          if (!state.available) return const SizedBox.shrink();
          final l = AppLocalizations.of(context)!;
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: SegmentedButton<String>(
              key: const ValueKey('freedoom-mode-switch'),
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: FreedoomServerGroup.foreign,
                  label: Text(l.fvModeForeign, textAlign: TextAlign.center),
                ),
                ButtonSegment(
                  value: FreedoomServerGroup.ru,
                  label: Text(l.fvModeRussian, textAlign: TextAlign.center),
                ),
              ],
              selected: {state.mode},
              onSelectionChanged: busy
                  ? null
                  : (selected) => unawaited(_select(selected.first)),
            ),
          );
        },
      );
}
