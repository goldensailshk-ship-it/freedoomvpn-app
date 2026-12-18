import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onexray/core/freedoom/country_watch.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/freedoom/debug/page.dart';
import 'package:onexray/service/freedoom/test_debug_service.dart';

void main() {
  testWidgets('debug screen: marks, IP country, export', (tester) async {
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? marked;
    bool? value = false;
    String? country = 'x';
    var shared = 0;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: FreedoomTestDebugView(
          state: FreedoomTestDebugPageState(
            data: FreedoomTestDebugState(
              network: 'mobile:25001',
              operatorName: 'MTS',
              watch: const FreedoomCountryWatch(
                confirmed: FreedoomLocation.russia,
              ),
              nodes: const [
                FreedoomTestNode(
                  name: '🇷🇺 Москва',
                  russian: true,
                  automatic: true,
                ),
              ],
              log: const [
                {'at': '2026-12-18T05:00:00Z', 'kind': 'switch', 'to_tag': 't'},
              ],
              probes: 7,
            ),
          ),
          onReload: () {},
          onMark: (node, v) {
            marked = node;
            value = v;
          },
          onIpCountry: (c) => country = c,
          onShare: () => shared++,
          onClearLog: () {},
        ),
      ),
    );
    expect(find.text('Сеть: mobile:25001'), findsOneWidget);
    expect(find.textContaining('Страна подтверждена: Россия'), findsOneWidget);
    expect(find.textContaining('switch {"to_tag":"t"}'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('freedoom-test-share')));
    expect(shared, 1);
    await tester.tap(find.text('Другая'));
    expect(country, 'DE');
    await tester.tap(find.text('Авто (Россия)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Не Россия').last);
    await tester.pumpAndSettle();
    expect(marked, '🇷🇺 Москва');
    expect(value, isFalse);
  });
}
