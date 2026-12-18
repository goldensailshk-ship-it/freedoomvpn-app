import 'dart:async';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/shared/widgets/setting_row.dart';
import 'package:onexray/service/freedoom/mode_service.dart';

/// «Выбирать режим автоматически» in settings; shown only when the
/// configuration has Russian servers.
class FreedoomAutoModeRow extends StatefulWidget {
  const FreedoomAutoModeRow({super.key, this._service});

  final FreedoomModeService? _service;

  @override
  State<FreedoomAutoModeRow> createState() => _FreedoomAutoModeRowState();
}

class _FreedoomAutoModeRowState extends State<FreedoomAutoModeRow> {
  late final service = widget._service ?? FreedoomModeService.instance;

  @override
  void initState() {
    super.initState();
    unawaited(service.load().catchError((Object _) => service.state.value));
  }

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<FreedoomModeState>(
        valueListenable: service.state,
        builder: (context, state, _) {
          if (!state.available) return const SizedBox.shrink();
          final l = AppLocalizations.of(context)!;
          void toggle() => unawaited(
            service.setAutomatic(!state.automatic).catchError((Object _) {}),
          );
          return SettingRow(
            key: const ValueKey('freedoom-auto-mode'),
            title: l.fvModeAutomatic,
            subtitle: l.fvModeAutomaticHint,
            leading: const Icon(LucideIcons.globe),
            trailing: Switch(
              value: state.automatic,
              onChanged: (_) => toggle(),
            ),
            onTap: toggle,
          );
        },
      );
}
