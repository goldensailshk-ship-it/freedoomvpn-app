import 'package:material_ui/material_ui.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/service/freedoom/country_service.dart';

/// «Вы за пределами России. Переключиться на российские серверы…?» with
/// «Да», «Нет» and «Больше не спрашивать». Closing it counts as «Нет».
Future<FreedoomModeAnswer?> showFreedoomModeQuestion(BuildContext context) {
  final l = AppLocalizations.of(context)!;
  return showDialog<FreedoomModeAnswer>(
    context: context,
    builder: (context) => AlertDialog(
      key: const ValueKey('freedoom-mode-question'),
      content: Text(l.fvModeQuestion),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, FreedoomModeAnswer.never),
          child: Text(l.fvModeNever),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, FreedoomModeAnswer.no),
          child: Text(l.fvModeNo),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, FreedoomModeAnswer.yes),
          child: Text(l.fvModeYes),
        ),
      ],
    ),
  );
}
