import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/api_models.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/core/db/database/constants.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/pages/freedoom/code/page.dart';
import 'package:onexray/pages/freedoom/links/page.dart';
import 'package:onexray/pages/freedoom/result/page.dart';
import 'package:onexray/pages/freedoom/servers/page.dart';
import 'package:onexray/pages/freedoom/welcome/page.dart';
import 'package:onexray/pages/theme/theme.dart';
import 'package:onexray/service/freedoom/session_service.dart';
import 'package:onexray/service/settings/language/locale.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

Widget _app(Widget child, {Locale locale = const Locale('ru')}) => MaterialApp(
  theme: AppTheme.material(Brightness.light, mobile: true),
  locale: locale,
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalePolicy.localizationsDelegates,
  builder: (context, child) =>
      ShadTheme(data: AppTheme.shad(Brightness.light), child: child!),
  home: child,
);

void _noop() {}

AppRemoteConfig _config({bool payments = false}) => AppRemoteConfig.fromJson({
  'payments_enabled': payments,
  'trial_days': 2,
  'bot_username': 'freedoomvpn_bot',
});

void main() {
  testWidgets('welcome shows the trial length from the API', (tester) async {
    var trials = 0;
    await tester.pumpWidget(
      _app(
        FreedoomWelcomeView(
          state: const WelcomeState(trialDays: 2),
          onTrial: () => trials++,
          onTelegram: _noop,
          onCode: _noop,
          onEmail: _noop,
        ),
      ),
    );
    expect(find.text('Подключиться бесплатно на 2 дня'), findsOneWidget);
    expect(find.text('Войти через Telegram'), findsOneWidget);
    expect(find.text('У меня есть код или ссылка'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('freedoom-trial')));
    expect(trials, 1);
  });

  testWidgets('welcome without the length and after the trial', (tester) async {
    await tester.pumpWidget(
      _app(
        FreedoomWelcomeView(
          state: const WelcomeState(),
          onTrial: _noop,
          onTelegram: _noop,
          onCode: _noop,
          onEmail: _noop,
        ),
      ),
    );
    expect(find.text('Подключиться бесплатно'), findsOneWidget);

    await tester.pumpWidget(
      _app(
        FreedoomWelcomeView(
          state: const WelcomeState(trialEnded: true),
          onTrial: _noop,
          onTelegram: _noop,
          onCode: _noop,
          onEmail: _noop,
        ),
      ),
    );
    expect(find.byKey(const ValueKey('freedoom-trial')), findsNothing);
    expect(
      find.text('Пробный период на этом устройстве закончился'),
      findsOneWidget,
    );
  });

  testWidgets('a short trial shows the payment hint and the bot', (
    tester,
  ) async {
    final opened = <Uri>[];
    await tester.pumpWidget(
      _app(
        FreedoomResultView(
          state: ResultState(config: _config()),
          transfer: const TrialTransfer(
            result: TrialTransferResult.oneDevice,
            daysAdded: 0,
            text: 'Пробный период предоставляется только для одного устройства',
          ),
          onContinue: _noop,
          onOpen: opened.add,
        ),
      ),
    );
    expect(
      find.text('Пробный период предоставляется только для одного устройства'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('freedoom-pay-hint')), findsOneWidget);
    expect(find.byKey(const ValueKey('freedoom-pay-bot')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('freedoom-open-bot')));
    expect(opened.single.toString(), 'https://t.me/freedoomvpn_bot');
  });

  testWidgets('payment buttons appear only with payments_enabled', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        FreedoomResultView(
          state: ResultState(config: _config(payments: true)),
          transfer: const TrialTransfer(
            result: TrialTransferResult.used,
            daysAdded: 0,
            text: '',
          ),
          onContinue: _noop,
          onOpen: (_) {},
        ),
      ),
    );
    expect(find.byKey(const ValueKey('freedoom-pay-bot')), findsOneWidget);
    expect(find.byKey(const ValueKey('freedoom-pay-hint')), findsNothing);
  });

  testWidgets('an extended trial shows no payment block', (tester) async {
    await tester.pumpWidget(
      _app(
        FreedoomResultView(
          state: ResultState(config: _config()),
          transfer: const TrialTransfer(
            result: TrialTransferResult.extended,
            daysAdded: 3,
            text: 'Пробный период продлён на 3 дн.',
          ),
          onContinue: _noop,
          onOpen: (_) {},
        ),
      ),
    );
    expect(find.text('Пробный период продлён на 3 дн.'), findsOneWidget);
    expect(find.byKey(const ValueKey('freedoom-pay-hint')), findsNothing);
  });

  testWidgets('the code screen shows the foreign link message', (tester) async {
    final text = TextEditingController(text: 'vless://x@y:443');
    addTearDown(text.dispose);
    await tester.pumpWidget(
      _app(
        FreedoomCodeView(
          state: const CodeState(error: ForeignLinkException()),
          text: text,
          canScan: false,
          onPaste: _noop,
          onScan: _noop,
          onSubmit: _noop,
        ),
      ),
    );
    expect(
      find.text('Приложение работает только с подпиской FreedoomVPN.'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('freedoom-code-scan')), findsNothing);
  });

  testWidgets('links use the payer labels', (tester) async {
    final chosen = <int>[];
    await tester.pumpWidget(
      _app(
        FreedoomLinksView(
          links: const [
            SubscriptionLink(number: 1),
            SubscriptionLink(number: 2, label: 'Мама'),
          ],
          state: const LinksState(),
          onChoose: chosen.add,
        ),
      ),
    );
    expect(find.text('Ссылка 1'), findsOneWidget);
    expect(find.text('Мама'), findsOneWidget);
    await tester.tap(find.text('Мама'));
    expect(chosen, [2]);
  });

  testWidgets('servers sort by latency and mark the choice', (tester) async {
    final selected = <String?>[];
    await tester.pumpWidget(
      _app(
        FreedoomServersView(
          state: const FreedoomServersState(
            loaded: true,
            names: ['Москва', 'Берлин', 'Рига', 'Хельсинки'],
            choice: 'Рига',
            delays: {
              'Москва': 300,
              'Берлин': 80,
              'Хельсинки': PingDelayConstants.error,
            },
          ),
          onRefresh: _noop,
          onSelect: selected.add,
        ),
      ),
    );
    final titles = tester
        .widgetList<ListTile>(find.byType(ListTile))
        .map((tile) => (tile.title! as Text).data)
        .toList();
    expect(titles, ['Автоматически', 'Берлин', 'Москва', 'Рига', 'Хельсинки']);
    expect(find.text('80 мс'), findsOneWidget);
    expect(find.text('нет ответа'), findsOneWidget);
    await tester.tap(find.text('Берлин'));
    await tester.tap(find.byKey(const ValueKey('freedoom-server-auto')));
    expect(selected, ['Берлин', null]);
  });

  testWidgets('servers without a configuration explain why', (tester) async {
    await tester.pumpWidget(
      _app(
        FreedoomServersView(
          state: const FreedoomServersState(loaded: true),
          onRefresh: _noop,
          onSelect: (_) {},
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey('freedoom-servers-empty')),
      findsOneWidget,
    );
  });

  testWidgets('working downloads lead and throttled nodes sink', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        FreedoomServersView(
          state: const FreedoomServersState(
            loaded: true,
            canTestSpeed: true,
            names: ['Москва', 'Берлин', 'Рига'],
            delays: {'Москва': 40, 'Берлин': 90, 'Рига': 60},
            speeds: {
              'Москва': FreedoomProbeResult(
                firstByteMs: 50,
                bytes: 4096,
                durationMs: 3000,
                kbps: 10,
                complete: false,
                cutOff: true,
              ),
              'Берлин': FreedoomProbeResult(
                firstByteMs: 100,
                bytes: 524288,
                durationMs: 400,
                kbps: 31234,
                complete: true,
                cutOff: false,
              ),
            },
          ),
          onRefresh: _noop,
          onSelect: (_) {},
        ),
      ),
    );
    final titles = tester
        .widgetList<ListTile>(find.byType(ListTile))
        .map((tile) => (tile.title! as Text).data)
        .toList();
    expect(titles, ['Автоматически', 'Берлин', 'Рига', 'Москва']);
    expect(find.text('90 мс · 31.2 Мбит/с'), findsOneWidget);
    expect(find.text('40 мс · обрезается'), findsOneWidget);
  });
}
