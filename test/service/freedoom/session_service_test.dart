import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/api_models.dart';
import 'package:onexray/core/freedoom/config_payload.dart';
import 'package:onexray/core/freedoom/device_identity.dart';
import 'package:onexray/core/freedoom/endpoints.dart';
import 'package:onexray/core/freedoom/signing_keys.dart';
import 'package:onexray/service/freedoom/api_client.dart';
import 'package:onexray/service/freedoom/session_service.dart';
import 'package:onexray/service/freedoom/store.dart';

// The fixture config is signed by the mock key for this HWID and is valid
// until 2026-12-20 (tools/mock_api/make_fixtures.py).
const _hwid = 'a1b2c3d4e5f60718293a4b5c6d7e8f90';
final _now = DateTime.utc(2026, 12, 15);

Object? _fixture(String name) =>
    jsonDecode(File('test/fixtures/freedoom/$name').readAsStringSync());

Map<String, dynamic> _tokens(String scope, [String id = '1']) => {
  'access_token': 'acc_$id',
  'refresh_token': 'ref_$id',
  'scope': scope,
};

/// Answers by "METHOD /path" with a status and a JSON body.
class _Api implements HttpClientAdapter {
  final routes = <String, (int, Object?)>{};
  final requests = <RequestOptions>[];

  /// Called with "METHOD /path" before answering.
  void Function(String route)? onRequest;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final path = options.uri.path.replaceFirst('/api/v1', '');
    onRequest?.call('${options.method} $path');
    final route = routes['${options.method} $path'];
    if (route == null) {
      return ResponseBody.fromString('{"ok":false}', 404);
    }
    return ResponseBody.fromString(jsonEncode(route.$2), route.$1);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _Api api;
  late MemoryFreedoomStore store;
  late FreedoomSessionService session;

  setUp(() {
    api = _Api();
    store = MemoryFreedoomStore();
    final keys = FreedoomSigningKeys.build(production: {}, includeMock: true);
    session = FreedoomSessionService(
      api: FreedoomApiClient(
        direct: Dio()..httpClientAdapter = api,
        book: EndpointBook(endpoints: FreedoomEndpoints.production),
        signingKeys: () => keys,
        headers: () async => {},
      ),
      store: store,
      device: () async => const DeviceIdentity(
        hwid: _hwid,
        platform: 'android',
        osVersion: '14',
        model: 'Test',
        installId: 'install-1',
      ),
      signingKeys: () => keys,
      endpoints: () => FreedoomEndpoints.production,
      now: () => _now,
    );
  });

  test('device trial stores a verified config and tokens', () async {
    api.routes['POST /app/trial'] = (
      200,
      {
        'config': _fixture('config_signed.json'),
        'trial_expires_at': '2026-12-17T00:00:00Z',
        'tokens': _tokens('device'),
      },
    );
    final config = await session.startDeviceTrial();
    expect(config.scope, ConfigScope.device);
    final body = api.requests.single.data as Map;
    expect(body['hwid'], _hwid);
    expect(body['install_id'], 'install-1');

    final loaded = await session.load();
    expect(loaded.scope, TokenScope.device);
    expect(loaded.isLoggedIn, isFalse);
    expect(loaded.trialExpiresAt, DateTime.utc(2026, 12, 17));
    expect(loaded.config?.hwid, _hwid);
  });

  test('a tampered config is refused and not stored', () async {
    api.routes['POST /app/trial'] = (
      200,
      {'config': _fixture('config_tampered.json')},
    );
    await expectLater(
      session.startDeviceTrial(),
      throwsA(isA<ConfigRejectedException>()),
    );
    expect(store.values.containsKey('config'), isFalse);
  });

  test('a config for another device is refused', () async {
    final other = FreedoomSessionService(
      api: session.api,
      store: store,
      device: () async => const DeviceIdentity(
        hwid: 'ffffffffffffffffffffffffffffffff',
        platform: 'android',
        osVersion: '14',
        model: 'Test',
        installId: 'install-2',
      ),
      signingKeys: session.signingKeys,
      endpoints: session.endpoints,
      now: () => _now,
    );
    api.routes['POST /app/trial'] = (
      200,
      {'config': _fixture('config_signed.json')},
    );
    await expectLater(
      other.startDeviceTrial(),
      throwsA(
        isA<ConfigRejectedException>().having(
          (e) => e.reason,
          'reason',
          startsWith('other device'),
        ),
      ),
    );
  });

  test('a trial answer without config names the fields that came', () async {
    api.routes['POST /app/trial'] = (200, {'text': 'x', 'tokens': null});
    await expectLater(
      session.startDeviceTrial(),
      throwsA(
        isA<ConfigRejectedException>().having(
          (e) => e.reason,
          'reason',
          'no config, answer fields: text, tokens',
        ),
      ),
    );
  });

  test('a used device trial is an API error with its code', () async {
    api.routes['POST /app/trial'] = (
      409,
      {
        'ok': false,
        'error': {'code': 'trial_device_used', 'message': 'Закончился'},
      },
    );
    await expectLater(
      session.startDeviceTrial(),
      throwsA(
        isA<FreedoomApiException>().having(
          (e) => e.code,
          'code',
          'trial_device_used',
        ),
      ),
    );
  });

  test('telegram login: pending, then confirmed with a transfer', () async {
    api.routes['POST /auth/telegram/start'] = (
      200,
      {
        'login_id': 'lg_1',
        'deep_link': 'https://t.me/bot?start=login_lg_1',
        'expires_in': 600,
      },
    );
    final start = await session.startTelegramLogin();
    expect(start.deepLink.host, 't.me');

    api.routes['GET /auth/telegram/status'] = (200, {'status': 'pending'});
    final pending = await session.pollTelegramLogin(start.loginId);
    expect(pending.status, TelegramLoginStatus.pending);
    expect((await session.load()).isLoggedIn, isFalse);

    api.routes['GET /auth/telegram/status'] = (
      200,
      {
        'status': 'confirmed',
        'tokens': _tokens('account'),
        'trial_transfer': {
          'result': 'one_device',
          'days_added': 0,
          'text': 'Пробный период предоставляется только для одного устройства',
        },
      },
    );
    final done = await session.pollTelegramLogin(start.loginId);
    expect(done.transfer?.result, TrialTransferResult.oneDevice);
    expect(done.transfer?.text, contains('одного устройства'));
    expect(api.requests.last.uri.queryParameters['login_id'], 'lg_1');
    expect((await session.load()).scope, TokenScope.account);
  });

  test('only FreedoomVPN subscription links are sent', () async {
    await expectLater(
      session.loginWithSubscriptionLink('vless://x@host:443'),
      throwsA(isA<ForeignLinkException>()),
    );
    expect(api.requests, isEmpty);

    api.routes['POST /app/link'] = (
      200,
      {'config': _fixture('config_signed.json'), 'tokens': _tokens('link')},
    );
    await session.loginWithSubscriptionLink(
      'https://panel.freedoomnetwork.org/api/sub/AbCd1234',
    );
    expect((await session.load()).scope, TokenScope.link);
  });

  test('an expired access token is refreshed once', () async {
    await store.write('tokens', jsonEncode(_tokens('account', 'old')));
    api.routes['GET /subscription'] = (401, {'ok': false});
    api.routes['POST /auth/refresh'] = (200, _tokens('account', 'new'));
    var refreshes = 0;
    api.onRequest = (route) {
      if (route == 'POST /auth/refresh') {
        refreshes++;
        api.routes['GET /subscription'] = (
          200,
          {
            'status': 'active',
            'trial': false,
            'links': [
              {'n': 1, 'label': null},
              {'n': 2, 'label': 'Мама'},
            ],
          },
        );
      }
    };
    final info = await session.subscription();
    expect(refreshes, 1);
    expect(info.links.map((link) => link.label), [null, 'Мама']);
    final stored = jsonDecode(store.values['tokens']!) as Map;
    expect(stored['access_token'], 'acc_new');
    expect(api.requests.last.headers['Authorization'], 'Bearer acc_new');
  });

  test('a refused refresh ends the session', () async {
    await store.write('tokens', jsonEncode(_tokens('account')));
    api.routes['GET /subscription'] = (401, {'ok': false});
    api.routes['POST /auth/refresh'] = (401, {'ok': false});
    await expectLater(
      session.subscription(),
      throwsA(isA<SessionExpiredException>()),
    );
    expect(store.values.containsKey('tokens'), isFalse);
  });

  test('logout forgets the account but keeps the trial end', () async {
    await store.write('tokens', jsonEncode(_tokens('account')));
    await store.write('trial_expires_at', '2026-12-17T00:00:00Z');
    await store.write('link_n', '2');
    api.routes['POST /auth/logout'] = (200, {'ok': true});
    await session.logout();
    final loaded = await session.load();
    expect(loaded.tokens, isNull);
    expect(loaded.linkNumber, isNull);
    expect(loaded.trialExpiresAt, DateTime.utc(2026, 12, 17));
  });

  test('a stored config that expired is dropped on load', () async {
    await store.write('config', jsonEncode(_fixture('config_signed.json')));
    final late = FreedoomSessionService(
      api: session.api,
      store: store,
      device: session.device,
      signingKeys: session.signingKeys,
      endpoints: session.endpoints,
      now: () => DateTime.utc(2026, 12, 21),
    );
    expect((await late.load()).config, isNull);
    expect(store.values.containsKey('config'), isFalse);
  });

  test('signed probe settings are kept, unsigned ones ignored', () async {
    expect((await session.probeSettings()).downloadBytes, 262144);

    api.routes['GET /app/config'] = (
      200,
      {'payments_enabled': false, 'probe': _fixture('probe_other_key.json')},
    );
    await session.remoteConfig();
    expect((await session.probeSettings()).topN, 3);

    api.routes['GET /app/config'] = (
      200,
      {'payments_enabled': false, 'probe': _fixture('probe_signed.json')},
    );
    await session.remoteConfig();
    final settings = await session.probeSettings();
    expect(settings.downloadBytes, 262144);
    expect(settings.topN, 2);
    expect(settings.stallMs, 2500);
  });

  test('report ticket and net_map thresholds come from /app/config', () async {
    expect(await session.reportTicket(), isNull);
    expect((await session.netMapSettings()).minDevices, 1);

    api.routes['GET /app/config'] = (
      200,
      {
        'payments_enabled': false,
        'report_ticket': 'rt_day1',
        'net_map': _fixture('net_map_other_key.json'),
      },
    );
    await session.remoteConfig();
    expect(await session.reportTicket(), 'rt_day1');
    // Not signed by a trusted key: defaults stay.
    expect((await session.netMapSettings()).minDevices, 1);

    api.routes['GET /app/config'] = (
      200,
      {
        'payments_enabled': false,
        'report_ticket': 'rt_day2',
        'net_map': _fixture('net_map_settings_signed.json'),
      },
    );
    await session.remoteConfig();
    // The new pass replaces the old one.
    expect(await session.reportTicket(), 'rt_day2');
    expect(store.values.values.join(), isNot(contains('rt_day1')));
    final thresholds = await session.netMapSettings();
    expect(thresholds.okMinutes, 15);
    expect(thresholds.failMinutes, 30);
    expect(thresholds.staleMinutes, 60);
    expect(thresholds.minDevices, 2);
  });

  test('the report ticket expires after a day', () async {
    var now = _now;
    final timed = FreedoomSessionService(
      api: session.api,
      store: store,
      device: session.device,
      signingKeys: session.signingKeys,
      endpoints: session.endpoints,
      now: () => now,
    );
    api.routes['GET /app/config'] = (
      200,
      {'payments_enabled': false, 'report_ticket': 'rt_day1'},
    );
    await timed.remoteConfig();
    now = now.add(const Duration(hours: 23));
    expect(await timed.reportTicket(), 'rt_day1');
    now = now.add(const Duration(hours: 2));
    expect(await timed.reportTicket(), isNull);
  });

  test('extra headers go with anonymous requests', () async {
    api.routes['GET /app/net-map'] = (200, {'ok': true});
    await session.api.send(
      'GET',
      '/app/net-map',
      query: {'net': 'wifi'},
      anonymous: true,
      headers: {'X-Report-Ticket': 'rt_x'},
    );
    final request = api.requests.last;
    expect(request.headers['X-Report-Ticket'], 'rt_x');
    expect(request.uri.queryParameters, {'net': 'wifi'});
    expect(
      request.headers.keys.map((k) => k.toLowerCase()),
      isNot(contains('x-hwid')),
    );
  });

  test('/app/config with a token: the daily pass inside net_map '
      '(OpenAPI 0.13)', () async {
    await store.write('tokens', jsonEncode(_tokens('device', 'dev')));
    api.routes['GET /app/config'] = (
      200,
      {
        'payments_enabled': false,
        'net_map': _fixture('net_map_with_ticket_signed.json'),
      },
    );
    await session.remoteConfig();
    expect(api.requests.last.headers['Authorization'], startsWith('Bearer '));
    expect(await session.reportTicket(), 'rt_in_map');
  });

  test('/app/config without a token goes anonymous', () async {
    api.routes['GET /app/config'] = (200, {'payments_enabled': false});
    await session.remoteConfig();
    expect(api.requests.last.headers.containsKey('Authorization'), isFalse);
  });
}
