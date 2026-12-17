import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/app_release.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/update/dialog.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/update_service.dart';
import 'package:onexray/service/settings/language/locale.dart';

FreedoomUpdate _update({bool required = false}) => FreedoomUpdate(
  FreedoomAppRelease.fromJson({
    'version': '1.2.0',
    'min_version': '1.0.0',
    'url': 'https://api.freedoomnetwork.org/app.apk',
    'sha256': 'a' * 64,
    'changelog_ru': 'Исправления ошибок',
  })!,
  required: required,
);

Future<void> _open(
  WidgetTester tester,
  FreedoomUpdate update,
  FreedoomUpdateService service,
) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ru'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalePolicy.localizationsDelegates,
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showFreedoomUpdate(context, update, service: service),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('"Later" remembers the version', (tester) async {
    final store = MemoryFreedoomStore();
    final service = FreedoomUpdateService(store: store, enabled: true);
    await _open(tester, _update(), service);
    expect(find.text('Доступна версия 1.2.0'), findsOneWidget);
    expect(find.text('Исправления ошибок'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('freedoom-update-later')));
    await tester.pumpAndSettle();
    expect(await store.read(FreedoomUpdateService.dismissedKey), '1.2.0');
  });

  testWidgets('a required update has no "Later"; a failed download says so', (
    tester,
  ) async {
    final service = FreedoomUpdateService(
      store: MemoryFreedoomStore(),
      enabled: true,
      cacheDir: () async => Directory.systemTemp.createTempSync('fv-dialog'),
      download: (_, _, _) async => throw const SocketException('down'),
    );
    await _open(tester, _update(required: true), service);
    expect(find.byKey(const ValueKey('freedoom-update-later')), findsNothing);
    expect(find.textContaining('больше не поддерживается'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('freedoom-update-now')));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    expect(
      find.text('Не удалось скачать обновление. Попробуйте позже.'),
      findsOneWidget,
    );
  });
}
