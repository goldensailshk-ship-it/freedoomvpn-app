import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/service/freedoom/update_service.dart';

/// Offers [update]; "Later" only when it is not required. Downloads,
/// verifies and hands the APK to the system installer.
Future<void> showFreedoomUpdate(
  BuildContext context,
  FreedoomUpdate update, {
  FreedoomUpdateService? service,
}) async {
  final updates = service ?? FreedoomUpdateService.instance;
  final l = AppLocalizations.of(context)!;
  final language = Localizations.localeOf(context).languageCode;
  final notes = update.release.changelog(language);
  final accepted = await showDialog<bool>(
    context: context,
    barrierDismissible: !update.required,
    builder: (context) => PopScope(
      canPop: !update.required,
      child: AlertDialog(
        title: Text(l.fvUpdateTitle('${update.release.version}')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (update.required) ...[
                Text(l.fvUpdateRequired),
                const SizedBox(height: 12),
              ],
              if (notes.isNotEmpty) Text(notes),
            ],
          ),
        ),
        actions: [
          if (!update.required)
            TextButton(
              key: const ValueKey('freedoom-update-later'),
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l.fvUpdateLater),
            ),
          FilledButton(
            key: const ValueKey('freedoom-update-now'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l.fvUpdateNow),
          ),
        ],
      ),
    ),
  );
  if (!context.mounted) return;
  if (accepted != true) {
    await updates.dismiss(update.release);
    return;
  }

  final progress = ValueNotifier<double?>(null);
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: ValueListenableBuilder<double?>(
            valueListenable: progress,
            builder: (context, value, _) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(l.fvUpdateDownloading),
                const SizedBox(height: 16),
                LinearProgressIndicator(value: value),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  String? message;
  try {
    final path = await updates.download(
      update.release,
      onProgress: (value) => progress.value = value,
    );
    final result = await updates.install(path);
    message = switch (result) {
      FreedoomInstallResult.started => null,
      FreedoomInstallResult.permission => l.fvUpdatePermission,
      FreedoomInstallResult.failed => l.fvUpdateFailed,
    };
  } on FreedoomUpdateException catch (error) {
    message = error.reason == 'checksum' ? l.fvUpdateDamaged : l.fvUpdateFailed;
  } on Object {
    message = l.fvUpdateFailed;
  } finally {
    progress.dispose();
  }
  if (!context.mounted) return;
  Navigator.of(context, rootNavigator: true).pop();
  if (message != null) {
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }
}
