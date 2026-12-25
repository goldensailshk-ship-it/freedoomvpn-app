import 'dart:async';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/shared/widgets/setting_row.dart';
import 'package:onexray/service/freedoom/background_service.dart';

/// Before «Подключение», «Пинг», «Пинг и скорость» and «Автовыбор» (owner,
/// 23.12.2026, notes п. 37): Android's window «run in the background
/// without restrictions?» when it is time; else, on Xiaomi, one hint for
/// «Автозапуск» and «Контроль активности». Never blocks the press.
Future<void> freedoomAskBackground(
  BuildContext context, {
  FreedoomBackgroundService? service,
}) async {
  final background = service ?? FreedoomBackgroundService.instance;
  try {
    if (!background.supported) return;
    if (await background.askIfNeeded()) return;
    if (!await background.needsPhoneHint() || !context.mounted) return;
    await background.hintShown();
    if (!context.mounted) return;
    final l = AppLocalizations.of(context)!;
    final open = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.fvBackgroundXiaomiTitle),
        content: Text(l.fvBackgroundXiaomi),
        actions: [
          TextButton(
            key: const ValueKey('freedoom-background-later'),
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l.fvBackgroundLater),
          ),
          FilledButton(
            key: const ValueKey('freedoom-background-open'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l.fvBackgroundOpen),
          ),
        ],
      ),
    );
    if (open == true) await background.openPhoneSettings();
  } on Object {
    // The press goes on whatever happens here.
  }
}

/// «Работа в фоне» in settings: whether the phone restricts the App; a tap
/// asks for the exemption, or opens the phone's settings for the App.
class FreedoomBackgroundRow extends StatefulWidget {
  const FreedoomBackgroundRow({super.key, this._service});

  final FreedoomBackgroundService? _service;

  @override
  State<FreedoomBackgroundRow> createState() => _FreedoomBackgroundRowState();
}

class _FreedoomBackgroundRowState extends State<FreedoomBackgroundRow>
    with WidgetsBindingObserver {
  late final service = widget._service ?? FreedoomBackgroundService.instance;
  bool? unrestricted;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_read());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from the system window or the phone's settings.
    if (state == AppLifecycleState.resumed) unawaited(_read());
  }

  Future<void> _read() async {
    final value = await service.unrestricted();
    if (mounted) setState(() => unrestricted = value);
  }

  @override
  Widget build(BuildContext context) {
    if (!service.supported || unrestricted == null) {
      return const SizedBox.shrink();
    }
    final l = AppLocalizations.of(context)!;
    return SettingRow(
      key: const ValueKey('freedoom-background'),
      title: l.fvBackgroundTitle,
      subtitle: unrestricted! ? l.fvBackgroundOn : l.fvBackgroundOff,
      leading: const Icon(LucideIcons.batteryCharging),
      onTap: () => unawaited(service.openSettings()),
    );
  }
}
