import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/constants.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/settings/about/page.dart';
import 'package:onexray/pages/theme/theme.dart';
import 'package:onexray/service/settings/language/locale.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

void main() {
  testWidgets('About names OneXray with its link and our source', (
    tester,
  ) async {
    final opened = <Uri>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.material(Brightness.light, mobile: true),
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalePolicy.localizationsDelegates,
        builder: (context, child) =>
            ShadTheme(data: AppTheme.shad(Brightness.light), child: child!),
        home: FreedoomAboutView(
          appVersion: '1.0.0',
          xrayVersion: '26.11.9',
          site: Uri.parse('https://freedoomvpn.org/'),
          bot: 'freedoomvpn_bot',
          onOpen: opened.add,
        ),
      ),
    );
    expect(find.text('О FreedoomVPN'), findsOneWidget);
    expect(find.text('Основано на OneXray'), findsOneWidget);
    for (final key in [
      'freedoom-about-onexray',
      'freedoom-about-source',
      'freedoom-about-site',
      'freedoom-about-support',
    ]) {
      await tester.ensureVisible(find.byKey(ValueKey(key)));
      await tester.tap(find.byKey(ValueKey(key)));
    }
    expect(opened.map((u) => u.toString()), [
      FreedoomConstants.oneXrayUrl,
      FreedoomConstants.sourceUrl,
      'https://freedoomvpn.org/',
      'https://t.me/freedoomvpn_bot',
    ]);
    expect(find.textContaining('GPL-3.0'), findsOneWidget);
  });
}
