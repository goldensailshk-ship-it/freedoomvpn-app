import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/ping_method.dart';
import 'package:onexray/core/freedoom/api_models.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/core/freedoom/node_history.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/pages/freedoom/code/page.dart';
import 'package:onexray/pages/freedoom/links/page.dart';
import 'package:onexray/pages/freedoom/result/page.dart';
import 'package:onexray/pages/freedoom/servers/page.dart';
import 'package:onexray/pages/freedoom/welcome/page.dart';
import 'package:onexray/pages/theme/theme.dart';
import 'package:onexray/service/freedoom/mode_service.dart';
import 'package:onexray/service/freedoom/servers_check_service.dart';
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

  const sample = FreedoomServersState(
    loaded: true,
    canTestSpeed: true,
    names: ['Москва', 'Берлин', 'Рига', 'Хельсинки', 'Осло'],
    choice: 'Рига',
    delays: {'Москва': 40, 'Берлин': 90, 'Рига': 500, 'Хельсинки': null},
    speeds: {
      'Москва': FreedoomProbeResult(
        firstByteMs: 50,
        bytes: 4096,
        durationMs: 3000,
        kbps: 10,
        complete: false,
        cutOff: true,
        stalled: true,
      ),
      'Берлин': FreedoomProbeResult(
        firstByteMs: 100,
        bytes: 393216,
        durationMs: 400,
        kbps: 31234,
        complete: true,
        cutOff: false,
      ),
    },
  );

  List<String?> titles(WidgetTester tester) => tester
      .widgetList<ListTile>(find.byType(ListTile))
      .map((tile) => (tile.title! as Text).data)
      .toList();

  testWidgets('manual «Умный»: grades, colours, the mark', (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final selected = <String>[];
    final automatic = <bool>[];
    await tester.pumpWidget(
      _app(
        _servers(
          sample.copyWith(sort: FreedoomServerSort.smart),
          onSelect: selected.add,
          onAutomatic: automatic.add,
        ),
      ),
    );
    expect(titles(tester), ['Берлин', 'Москва', 'Рига', 'Осло', 'Хельсинки']);
    expect(find.text('Быстрый · 3.9 МБ/с'), findsOneWidget);
    expect(find.text('Средний · по пингу'), findsOneWidget);
    expect(find.text('Ограничен по скорости · обрезается'), findsOneWidget);
    expect(find.text('Недоступен'), findsOneWidget);
    expect(find.text('90 мс'), findsOneWidget);
    for (final (name, tone) in [
      ('Берлин', 'best'),
      ('Рига', 'medium'),
      ('Осло', 'unknown'),
      ('Москва', 'na'),
      ('Хельсинки', 'na'),
    ]) {
      expect(
        find.byKey(ValueKey('freedoom-server-tone-$name-$tone')),
        findsOneWidget,
        reason: name,
      );
    }
    // Manual: one mark, on «Рига».
    expect(find.byIcon(LucideIcons.circleCheck), findsOneWidget);
    expect(find.byIcon(LucideIcons.circle), findsNWidgets(4));
    expect(find.text('Умный'), findsOneWidget);
    await tester.tap(find.text('Берлин'));
    await tester.tap(find.byKey(const ValueKey('freedoom-server-auto')));
    expect(selected, ['Берлин']);
    expect(automatic, [true]);
  });

  testWidgets('manual «По пингу» and «Как в сети»', (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sorts = <FreedoomServerSort>[];
    await tester.pumpWidget(_app(_servers(sample, onSort: sorts.add)));
    // A speed-limited node answered: it stays at its ping.
    expect(titles(tester), ['Москва', 'Берлин', 'Рига', 'Осло', 'Хельсинки']);
    await tester.pumpWidget(
      _app(
        _servers(
          sample.copyWith(delays: {...sample.delays, 'Осло': 30}, speeds: {}),
        ),
      ),
    );
    expect(titles(tester), ['Осло', 'Москва', 'Берлин', 'Рига', 'Хельсинки']);
    await tester.pumpWidget(
      _app(
        _servers(
          sample.copyWith(sort: FreedoomServerSort.panel),
          onSort: sorts.add,
        ),
      ),
    );
    expect(titles(tester), sample.names);
    await tester.tap(find.text('По пингу'));
    expect(sorts, [FreedoomServerSort.ping]);
  });

  testWidgets('«Автовыбор»: by score, the node in use marked at its place', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _servers(
          sample.copyWith(
            choice: () => null,
            active: () => 'Рига',
            connected: true,
          ),
        ),
      ),
    );
    // Score, then ping without speed, then unchecked, then n/a.
    expect(titles(tester), ['Берлин', 'Москва', 'Рига', 'Осло', 'Хельсинки']);
    expect(
      find.byKey(const ValueKey('freedoom-server-active-Рига')),
      findsOneWidget,
    );
    expect(find.byIcon(LucideIcons.circleCheck), findsNothing);
    expect(find.byIcon(LucideIcons.circle), findsNothing);
    expect(find.textContaining('Сейчас используется: Рига'), findsOneWidget);
    expect(find.text('По пингу'), findsNothing);
  });

  test('back in «Ручной выбор»: the last manual server or the top one', () {
    final auto = sample.copyWith(choice: () => null, manual: () => 'Осло');
    expect(auto.manualTarget, 'Осло');
    // The top of «По пингу»: a speed-limited node answered the ping first.
    expect(auto.copyWith(manual: () => 'Удалён').manualTarget, 'Москва');
    expect(auto.copyWith(manual: () => null).manualTarget, 'Москва');
  });

  testWidgets('the subscription button', (tester) async {
    var refreshed = 0;
    await tester.pumpWidget(
      _app(_servers(sample, onRefresh: () => refreshed++)),
    );
    await tester.tap(find.byKey(const ValueKey('freedoom-servers-refresh')));
    expect(refreshed, 1);
    await tester.pumpWidget(_app(_servers(sample.copyWith(refreshing: true))));
    expect(
      find.byKey(const ValueKey('freedoom-servers-refresh')),
      findsNothing,
    );
  });

  testWidgets('a «разведка» and a slow connection are shown', (tester) async {
    await tester.pumpWidget(_app(_servers(sample.copyWith(reconning: true))));
    expect(find.textContaining('скорость связи без VPN'), findsOneWidget);
    await tester.pumpWidget(_app(_servers(sample.copyWith(waiting: true))));
    expect(find.textContaining('Связь медленная'), findsOneWidget);
  });

  testWidgets('«Ручной выбор»: checks at the top, progress, the node in use', (
    tester,
  ) async {
    var pings = 0;
    var full = 0;
    FreedoomServersView view(FreedoomServersState state) => FreedoomServersView(
      state: state,
      onPing: () => pings++,
      onPingAndSpeed: () => full++,
      onAutomatic: (_) {},
      onSort: (_) {},
      onSelect: (_) {},
      onRefresh: _noop,
    );
    await tester.pumpWidget(
      _app(
        view(
          const FreedoomServersState(
            loaded: true,
            canTestSpeed: true,
            measuring: true,
            checkKind: FreedoomCheckKind.pingAndSpeed,
            names: ['A', 'B', 'C'],
            delays: {'A': 50, 'B': 70},
            speedNode: 'A',
            choice: 'B',
            active: 'B',
            connected: true,
          ),
        ),
      ),
    );
    expect(find.text('Замер скорости: A'), findsOneWidget);
    expect(find.textContaining('скорость…'), findsOneWidget);
    expect(find.textContaining('сейчас используется'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('freedoom-server-active-B')),
      findsOneWidget,
    );
    final buttons = tester.getTopLeft(
      find.byKey(const ValueKey('freedoom-servers-ping')),
    );
    final firstServer = tester.getTopLeft(
      find.byKey(const ValueKey('freedoom-server-A')),
    );
    expect(buttons.dy, lessThan(firstServer.dy));
    // The running check's button is green, the other one transparent.
    FilledButton button(String key) =>
        tester.widget<FilledButton>(find.byKey(ValueKey(key)));
    expect(
      button('freedoom-servers-ping-speed').style!.backgroundColor!.resolve({}),
      isNot(Colors.transparent),
    );
    expect(
      button('freedoom-servers-ping').style!.backgroundColor!.resolve({}),
      Colors.transparent,
    );
    // While a check runs both buttons stay pressable: the green one stops
    // it, the other one replaces it (owner, 21.12.2026).
    await tester.tap(find.byKey(const ValueKey('freedoom-servers-ping')));
    expect(pings, 1);

    await tester.pumpWidget(
      _app(
        view(
          const FreedoomServersState(
            loaded: true,
            canTestSpeed: true,
            measuring: true,
            pinging: true,
            names: ['A', 'B', 'C'],
            delays: {'A': 50},
            choice: 'A',
          ),
        ),
      ),
    );
    expect(find.text('Проверяем пинг: 1 из 3'), findsOneWidget);
    expect(find.text('пинг…'), findsNWidgets(2));

    await tester.pumpWidget(
      _app(
        view(
          const FreedoomServersState(
            loaded: true,
            canTestSpeed: true,
            names: ['A'],
            choice: 'A',
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('freedoom-servers-ping')));
    await tester.tap(find.byKey(const ValueKey('freedoom-servers-ping-speed')));
    expect((pings, full), (2, 1));
  });

  testWidgets('«Автовыбор»: no check buttons, «будет выбран» on top', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _servers(
          const FreedoomServersState(
            loaded: true,
            canTestSpeed: true,
            measuring: true,
            checkKind: FreedoomCheckKind.auto,
            names: ['A', 'B', 'C'],
            delays: {'A': 50, 'B': 70, 'C': null},
            speedNode: 'C',
            predicted: 'B',
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('freedoom-servers-ping')), findsNothing);
    expect(
      find.byKey(const ValueKey('freedoom-servers-ping-speed')),
      findsNothing,
    );
    expect(find.text('Замер скорости: C'), findsOneWidget);
    expect(find.textContaining('Будет выбран: B'), findsOneWidget);
    expect(find.textContaining('будет выбран'), findsNWidgets(1));
    expect(
      find.byKey(const ValueKey('freedoom-server-predicted-B')),
      findsOneWidget,
    );
    // By score (A answers faster); the prediction is marked at its place.
    expect(titles(tester).first, 'A');
    // Connected: the node in use replaces the prediction.
    await tester.pumpWidget(
      _app(
        _servers(
          const FreedoomServersState(
            loaded: true,
            names: ['A', 'B'],
            delays: {'A': 50, 'B': 70},
            predicted: 'B',
            active: 'A',
            connected: true,
          ),
        ),
      ),
    );
    expect(titles(tester).first, 'A');
    expect(find.textContaining('Сейчас используется: A'), findsOneWidget);
    expect(find.textContaining('будет выбран'), findsNothing);
    // Connected, the node not known yet: no other node's name (notes п. 28).
    await tester.pumpWidget(
      _app(
        _servers(
          const FreedoomServersState(
            loaded: true,
            names: ['A', 'B'],
            delays: {'A': 50, 'B': 70},
            predicted: 'B',
            connected: true,
          ),
        ),
      ),
    );
    expect(
      find.textContaining('Сейчас используется: определяется…'),
      findsOneWidget,
    );
    expect(find.textContaining('будет выбран'), findsNothing);
  });

  testWidgets('«Ручной выбор»: the ping method, «Ping Freedoom» first', (
    tester,
  ) async {
    final chosen = <FreedoomPingMethod>[];
    await tester.pumpWidget(
      _app(
        FreedoomServersView(
          state: const FreedoomServersState(
            loaded: true,
            names: ['A'],
            choice: 'A',
          ),
          onPing: _noop,
          onPingAndSpeed: _noop,
          onAutomatic: (_) {},
          onSort: (_) {},
          onSelect: (_) {},
          onRefresh: _noop,
          onPingMethod: chosen.add,
        ),
      ),
    );
    expect(find.text('Ping Freedoom'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('freedoom-servers-ping-method')),
    );
    await tester.pumpAndSettle();
    for (final name in ['TCP', 'GET', 'HEAD']) {
      expect(find.text(name), findsOneWidget);
    }
    await tester.tap(find.text('TCP'));
    await tester.pumpAndSettle();
    expect(chosen, [FreedoomPingMethod.tcp]);
    // «Автовыбор» measures its own way: no choice there.
    await tester.pumpWidget(
      _app(_servers(const FreedoomServersState(loaded: true, names: ['A']))),
    );
    expect(
      find.byKey(const ValueKey('freedoom-servers-ping-method')),
      findsNothing,
    );
  });

  test('speed is shown in bytes per second', () async {
    final l = await AppLocalizations.delegate.load(const Locale('ru'));
    expect(FreedoomServersView.speed(l, 4), '500 Б/с');
    expect(FreedoomServersView.speed(l, 3360), '420 КБ/с');
    expect(FreedoomServersView.speed(l, 31234), '3.9 МБ/с');
    expect(FreedoomServersView.speed(l, 9600000), '1.2 ГБ/с');
  });

  testWidgets('servers without a configuration explain why', (tester) async {
    await tester.pumpWidget(
      _app(
        FreedoomServersView(
          state: const FreedoomServersState(loaded: true),
          onPing: _noop,
          onPingAndSpeed: _noop,
          onAutomatic: (_) {},
          onSort: (_) {},
          onSelect: (_) {},
          onRefresh: _noop,
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey('freedoom-servers-empty')),
      findsOneWidget,
    );
  });

  testWidgets('nodes limited in this network sink until checked', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        FreedoomServersView(
          state: const FreedoomServersState(
            loaded: true,
            names: ['A', 'B', 'C'],
            records: {
              'A': FreedoomNodeRecord(score: 0.5, limited: true),
              'B': FreedoomNodeRecord(score: 0.7),
            },
          ),
          onPing: _noop,
          onPingAndSpeed: _noop,
          onAutomatic: (_) {},
          onSort: (_) {},
          onSelect: (_) {},
          onRefresh: _noop,
        ),
      ),
    );
    final titles = tester
        .widgetList<ListTile>(find.byType(ListTile))
        .map((tile) => (tile.title! as Text).data)
        .toList();
    expect(titles, ['B', 'C', 'A']);
    expect(find.text('Ограничен'), findsOneWidget);
  });

  testWidgets('Russian servers get their own section', (tester) async {
    await tester.pumpWidget(
      _app(
        FreedoomServersView(
          state: const FreedoomServersState(
            loaded: true,
            names: ['Москва', 'Берлин', 'Рига'],
            groups: {'Москва': 'ru', 'Берлин': 'foreign', 'Рига': 'foreign'},
          ),
          onPing: _noop,
          onPingAndSpeed: _noop,
          onAutomatic: (_) {},
          onSort: (_) {},
          onSelect: (_) {},
          onRefresh: _noop,
        ),
      ),
    );
    expect(find.text('Зарубежные'), findsOneWidget);
    expect(find.text('Россия'), findsOneWidget);
    final foreign = tester.getTopLeft(find.text('Зарубежные')).dy;
    final russia = tester.getTopLeft(find.text('Россия')).dy;
    expect(tester.getTopLeft(find.text('Берлин')).dy, greaterThan(foreign));
    expect(tester.getTopLeft(find.text('Рига')).dy, lessThan(russia));
    expect(tester.getTopLeft(find.text('Москва')).dy, greaterThan(russia));
  });

  testWidgets('without Russian servers there are no sections', (tester) async {
    await tester.pumpWidget(
      _app(
        FreedoomServersView(
          state: const FreedoomServersState(
            loaded: true,
            names: ['Берлин'],
            groups: {'Берлин': 'foreign'},
          ),
          onPing: _noop,
          onPingAndSpeed: _noop,
          onAutomatic: (_) {},
          onSort: (_) {},
          onSelect: (_) {},
          onRefresh: _noop,
        ),
      ),
    );
    expect(find.text('Зарубежные'), findsNothing);
    expect(find.text('Берлин'), findsOneWidget);
  });

  testWidgets('the test build offers only the panel link', (tester) async {
    var code = 0;
    await tester.pumpWidget(
      _app(
        FreedoomWelcomeView(
          state: const WelcomeState(),
          onTrial: () {},
          onTelegram: () {},
          onCode: () => code++,
          onEmail: () {},
          testBuild: true,
        ),
      ),
    );
    expect(find.byKey(const ValueKey('freedoom-trial')), findsNothing);
    expect(find.byKey(const ValueKey('freedoom-telegram')), findsNothing);
    await tester.tap(find.text('Вставить ссылку подписки'));
    expect(code, 1);
  });
}

FreedoomServersView _servers(
  FreedoomServersState state, {
  ValueChanged<String>? onSelect,
  ValueChanged<bool>? onAutomatic,
  ValueChanged<FreedoomServerSort>? onSort,
  VoidCallback? onRefresh,
}) => FreedoomServersView(
  state: state,
  onPing: _noop,
  onPingAndSpeed: _noop,
  onAutomatic: onAutomatic ?? (_) {},
  onSort: onSort ?? (_) {},
  onSelect: onSelect ?? (_) {},
  onRefresh: onRefresh ?? _noop,
);
