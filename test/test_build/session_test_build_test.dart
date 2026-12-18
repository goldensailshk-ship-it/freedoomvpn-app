// FreedoomVPN Test only. CI runs this directory with
// `flutter test --dart-define=FREEDOOM_TEST=true test/test_build`; in the
// usual run the tests are skipped.
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/device_identity.dart';
import 'package:onexray/core/freedoom/endpoints.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/service/freedoom/api_client.dart';
import 'package:onexray/service/freedoom/session_service.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/test_panel.dart';

const _link = 'https://panel.freedoomnetwork.org/api/sub/AbCdEf123456';

void main() {
  const skip = freedoomTestBuild ? false : 'needs FREEDOOM_TEST=true';
  late MemoryFreedoomStore store;
  late List<String> fetched;
  late FreedoomSessionService session;
  var now = DateTime.utc(2026, 12, 18);

  setUp(() {
    store = MemoryFreedoomStore();
    fetched = [];
    now = DateTime.utc(2026, 12, 18);
    session = FreedoomSessionService(
      api: FreedoomApiClient(
        direct: Dio(),
        book: EndpointBook(endpoints: FreedoomEndpoints.production),
        signingKeys: () => {},
        headers: () async => {},
      ),
      store: store,
      device: () async => const DeviceIdentity(
        hwid: 'hw1',
        platform: 'android',
        osVersion: '14',
        model: 'Test',
        installId: 'i1',
      ),
      signingKeys: () => {},
      endpoints: () => FreedoomEndpoints.production,
      now: () => now,
      testPanel: (link) async {
        fetched.add(link);
        return [
          {'remarks': '🇩🇪 Germ', 'outbounds': <Object>[]},
          {'remarks': '🇷🇺 Москва', 'outbounds': <Object>[]},
        ];
      },
    );
  });

  test('the panel link works without the backend', () async {
    final config = await session.loginWithSubscriptionLink(_link);
    expect(fetched, [_link]);
    expect(config.xray.map((n) => n['group']), ['foreign', 'ru']);
    // Stored unsigned and accepted again on the next start.
    final loaded = (await session.load()).config;
    expect(loaded?.xray, hasLength(2));
    expect(await store.read(FreedoomTestBuild.panelLinkKey), _link);
  }, skip: skip);

  test('refresh reads the panel again with the manual marks', () async {
    await session.loginWithSubscriptionLink(_link);
    await store.write(
      FreedoomTestBuild.marksKey,
      jsonEncode({'🇩🇪 Germ': true}),
    );
    final config = await session.refreshConfig();
    expect(fetched, hasLength(2));
    expect(config.xray.map((n) => n['group']), ['ru', 'ru']);
  }, skip: skip);

  test('an expired test configuration is dropped', () async {
    await session.loginWithSubscriptionLink(_link);
    now = now.add(const Duration(days: 8));
    expect((await session.load()).config, isNull);
  }, skip: skip);

  test('the panel must answer Xray JSON', () {
    expect(
      () => FreedoomTestPanel.parse('dmxlc3M6Ly8uLi4='),
      throwsFormatException,
    );
    expect(() => FreedoomTestPanel.parse('[]'), throwsFormatException);
    expect(FreedoomTestPanel.parse('[{"remarks":"A"}]'), hasLength(1));
  });
}
