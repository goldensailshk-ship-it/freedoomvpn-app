import 'dart:async';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/shared/widgets/setting_row.dart';
import 'package:onexray/service/freedoom/background_service.dart';
import 'package:onexray/service/freedoom/location_service.dart';

/// Before «Подключение», «Пинг», «Пинг и скорость» and «Автовыбор» (owner,
/// 23.12.2026, notes п. 37): Android's window «run in the background
/// without restrictions?» when it is time; else, on Xiaomi, one hint for
/// «Автозапуск» and «Контроль активности». Never blocks the press.
///
/// [location]: «Автовыбор» and «Подключение» first ask, once, for the
/// location permission (notes п. 44).
Future<void> freedoomAskBackground(
  BuildContext context, {
  FreedoomBackgroundService? service,
  bool location = false,
}) async {
  final background = service ?? FreedoomBackgroundService.instance;
  try {
    if (location && await freedoomAskLocation(context)) return;
    if (!background.supported || !context.mounted) return;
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

/// Once (owner, 27.12.2026): two sentences, then Android's window; when
/// not allowed «always», a second window. `true` when anything was shown.
Future<bool> freedoomAskLocation(
  BuildContext context, {
  FreedoomLocationService? service,
}) async {
  final location = service ?? FreedoomLocationService.instance;
  if (!await location.needsAsk() || !context.mounted) return false;
  await location.asked();
  if (!context.mounted) return false;
  final l = AppLocalizations.of(context)!;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: Text(l.fvLocationTitle),
      content: Text(l.fvLocationText),
      actions: [
        FilledButton(
          key: const ValueKey('freedoom-location-continue'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.fvLocationContinue),
        ),
      ],
    ),
  );
  final inUse = await location.requestInUse();
  if (!inUse || (await location.status()).always || !context.mounted) {
    return true;
  }
  final always = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(l.fvLocationPartialTitle),
      content: Text(l.fvLocationPartialText),
      actions: [
        TextButton(
          key: const ValueKey('freedoom-location-no'),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l.fvLocationNo),
        ),
        FilledButton(
          key: const ValueKey('freedoom-location-always'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l.fvLocationAlways),
        ),
      ],
    ),
  );
  if (always == true) await location.requestAlways();
  return true;
}

/// «Местоположение для Автовыбора» in settings: the permission now; a tap
/// asks for what is missing.
class FreedoomLocationRow extends StatefulWidget {
  const FreedoomLocationRow({super.key, this._service});

  final FreedoomLocationService? _service;

  @override
  State<FreedoomLocationRow> createState() => _FreedoomLocationRowState();
}

class _FreedoomLocationRowState extends State<FreedoomLocationRow>
    with WidgetsBindingObserver {
  late final service = widget._service ?? FreedoomLocationService.instance;
  ({bool inUse, bool always})? status;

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
    if (state == AppLifecycleState.resumed) unawaited(_read());
  }

  Future<void> _read() async {
    final value = await service.status();
    if (mounted) setState(() => status = value);
  }

  Future<void> _tap() async {
    final now = status;
    if (now == null || now.always) return;
    if (!now.inUse) {
      if (!await service.requestInUse()) return;
    }
    await service.requestAlways();
    await _read();
  }

  @override
  Widget build(BuildContext context) {
    final now = status;
    if (!service.supported || now == null) return const SizedBox.shrink();
    final l = AppLocalizations.of(context)!;
    return SettingRow(
      key: const ValueKey('freedoom-location'),
      title: l.fvLocationRow,
      subtitle: now.always
          ? l.fvLocationRowOn
          : now.inUse
          ? l.fvLocationRowPartial
          : l.fvLocationRowOff,
      leading: const Icon(LucideIcons.mapPin),
      onTap: () => unawaited(_tap()),
    );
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
