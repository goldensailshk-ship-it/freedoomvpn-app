import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/mode/question.dart';
import 'package:onexray/pages/freedoom/mode/setting_row.dart';
import 'package:onexray/pages/freedoom/mode/switch.dart';
import 'package:onexray/service/freedoom/country_service.dart';
import 'package:onexray/service/freedoom/mode_service.dart';
import 'package:onexray/service/freedoom/nodes_service.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';

Map<String, dynamic> _node(String name, [String? group]) => {
  'remarks': name,
  'group': ?group,
  'outbounds': [
    {
      'tag': 'proxy',
      'protocol': 'vless',
      'settings': {
        'vnext': [
          {'address': '$name.example.org', 'port': 443},
        ],
      },
    },
  ],
};

void main() {
  Future<MemoryFreedoomStore> pump(
    WidgetTester tester, {
    required bool russian,
  }) async {
    final store = MemoryFreedoomStore();
    final service = FreedoomModeService(
      store: store,
      nodes: () => FreedoomNodesService(
        xray: () async => [_node('Berlin'), if (russian) _node('Moscow', 'ru')],
        store: store,
      ),
      rebuild: ({bool reconnect = false}) async {},
      choose: (_) async {},
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: FreedoomModeSwitch(service: service)),
      ),
    );
    await tester.pumpAndSettle();
    return store;
  }

  testWidgets('switches the mode by hand', (tester) async {
    final store = await pump(tester, russian: true);
    expect(find.text('Зарубежный интернет'), findsOneWidget);
    await tester.tap(find.text('Российские сервисы'));
    await tester.pumpAndSettle();
    expect(await store.read(FreedoomSubscriptionSource.modeKey), 'ru');
    expect(await store.read(FreedoomModeService.automaticKey), 'off');
  });

  testWidgets('is hidden without Russian servers', (tester) async {
    await pump(tester, russian: false);
    expect(find.byKey(const ValueKey('freedoom-mode-switch')), findsNothing);
  });

  testWidgets('the question returns the answer', (tester) async {
    FreedoomModeAnswer? answer;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                answer = await showFreedoomModeQuestion(context),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Вы за пределами России'), findsOneWidget);
    await tester.tap(find.text('Больше не спрашивать'));
    await tester.pumpAndSettle();
    expect(answer, FreedoomModeAnswer.never);
  });

  testWidgets('the setting turns automatic choice back on', (tester) async {
    final store = MemoryFreedoomStore();
    await store.write(FreedoomModeService.automaticKey, 'off');
    final service = FreedoomModeService(
      store: store,
      nodes: () => FreedoomNodesService(
        xray: () async => [_node('Berlin'), _node('Moscow', 'ru')],
        store: store,
      ),
      rebuild: ({bool reconnect = false}) async {},
      choose: (_) async {},
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: FreedoomAutoModeRow(service: service)),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(await store.read(FreedoomModeService.automaticKey), isNull);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
  });
}
