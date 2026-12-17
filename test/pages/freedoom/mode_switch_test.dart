import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/mode/switch.dart';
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
}
