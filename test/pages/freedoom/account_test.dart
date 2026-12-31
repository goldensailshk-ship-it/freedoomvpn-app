import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/api_models.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/account/account.dart';
import 'package:onexray/pages/theme/theme.dart';
import 'package:onexray/service/freedoom/session_service.dart';
import 'package:onexray/service/settings/language/locale.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

Widget _app(Widget child) => MaterialApp(
  theme: AppTheme.material(Brightness.dark, mobile: true),
  locale: const Locale('ru'),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalePolicy.localizationsDelegates,
  builder: (context, child) =>
      ShadTheme(data: AppTheme.shad(Brightness.dark), child: child!),
  home: Scaffold(body: child),
);

const _tokens = ApiTokens(
  accessToken: 'a',
  refreshToken: 'r',
  scope: TokenScope.device,
);

void main() {
  final now = DateTime.utc(2026, 12, 31, 12);

  test('a device trial is not a login; an account is', () {
    final trial = FreedoomAccountView.of(
      FreedoomSession(
        tokens: _tokens,
        trialExpiresAt: now.add(const Duration(days: 1, hours: 5)),
      ),
    );
    expect(trial.deviceTrial, isTrue);
    expect(trial.loggedIn, isFalse);
    expect(trial.trialOver(now), isFalse);
    expect(trial.trialOver(now.add(const Duration(days: 2))), isTrue);
    final account = FreedoomAccountView.of(
      const FreedoomSession(
        tokens: ApiTokens(
          accessToken: 'a',
          refreshToken: 'r',
          scope: TokenScope.account,
        ),
      ),
    );
    expect(account.deviceTrial, isFalse);
    expect(account.loggedIn, isTrue);
    expect(account.trialOver(now), isFalse);
  });

  testWidgets('the main screen offers the login during the trial', (
    tester,
  ) async {
    var telegram = 0;
    var other = 0;
    await tester.pumpWidget(
      _app(
        FreedoomTrialBanner(
          view: FreedoomAccountView(
            deviceTrial: true,
            loggedIn: false,
            trialEnds: now.add(const Duration(days: 1, hours: 5)),
          ),
          now: now,
          onTelegram: () => telegram++,
          onOther: () => other++,
        ),
      ),
    );
    expect(find.text('Пробный период: осталось 1 д 5 ч'), findsOneWidget);
    expect(
      find.text('Уже оплатили в боте? Войдите — подписка заработает сразу.'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('freedoom-banner-telegram')));
    await tester.tap(find.byKey(const ValueKey('freedoom-banner-other')));
    expect(telegram, 1);
    expect(other, 1);
  });

  testWidgets('no banner after a login or once the trial is over', (
    tester,
  ) async {
    for (final view in [
      const FreedoomAccountView(deviceTrial: false, loggedIn: true),
      FreedoomAccountView(
        deviceTrial: true,
        loggedIn: false,
        trialEnds: now.subtract(const Duration(minutes: 1)),
      ),
    ]) {
      await tester.pumpWidget(_app(FreedoomTrialBanner(view: view, now: now)));
      expect(find.byKey(const ValueKey('freedoom-trial-banner')), findsNothing);
    }
  });

  testWidgets('the login sheet has the three logins of the welcome', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showFreedoomLoginSheet(context),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Вход в аккаунт'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('freedoom-sheet-telegram')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('freedoom-sheet-code')), findsOneWidget);
    expect(find.byKey(const ValueKey('freedoom-sheet-email')), findsOneWidget);
  });

  test('time left: days and hours, hours, minutes', () async {
    final l = await AppLocalizations.delegate.load(const Locale('ru'));
    expect(
      freedoomTimeLeft(l, now.add(const Duration(days: 1, hours: 5)), now),
      '1 д 5 ч',
    );
    expect(freedoomTimeLeft(l, now.add(const Duration(hours: 3)), now), '3 ч');
    expect(
      freedoomTimeLeft(l, now.add(const Duration(minutes: 12)), now),
      '12 мин',
    );
  });
}
