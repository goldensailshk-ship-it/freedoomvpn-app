import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/endpoints.dart';
import 'package:onexray/core/freedoom/signing_keys.dart';
import 'package:onexray/service/freedoom/api_client.dart';

/// Answers by host: `down` fails to connect, a number answers with that
/// status, anything else is a JSON body with status 200.
class _Hosts implements HttpClientAdapter {
  _Hosts(this.behavior);

  final Map<String, Object> behavior;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final value = behavior[options.uri.host] ?? 'down';
    if (value == 'down') {
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'unreachable',
      );
    }
    if (value is int) {
      const error = '{"ok":false,"error":{"code":"trial_used","message":"x"}}';
      return ResponseBody.fromString(error, value);
    }
    if (value is String && value.startsWith('html:')) {
      return ResponseBody.fromString(
        value.substring(5),
        200,
        headers: {
          Headers.contentTypeHeader: ['text/html'],
        },
      );
    }
    // Real API answers are application/json: Dio's default transformer
    // then decodes the large ones itself.
    return ResponseBody.fromString(
      value as String,
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
        Headers.contentLengthHeader: ['${utf8.encode(value).length}'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Dio _dio(_Hosts hosts) => Dio()..httpClientAdapter = hosts;

String _read(String name) =>
    File('test/fixtures/freedoom/$name').readAsStringSync();

FreedoomEndpoints _endpoints(List<String> api) => FreedoomEndpoints(
  api: api.map(Uri.parse).toList(),
  subscription: [Uri.parse('https://s.example/sub/')],
  site: [Uri.parse('https://site.example')],
);

void main() {
  final a = Uri.parse('https://a.example');
  final b = Uri.parse('https://b.example');
  final keys = FreedoomSigningKeys.build(production: {}, includeMock: true);

  FreedoomApiClient client(
    _Hosts direct, {
    _Hosts? vpn,
    bool vpnOn = false,
    Uri? lastWorking,
  }) => FreedoomApiClient(
    direct: _dio(direct),
    viaVpn: vpn == null ? null : _dio(vpn),
    vpnAvailable: () => vpnOn,
    book: EndpointBook(
      endpoints: _endpoints(['https://a.example', 'https://b.example']),
      lastWorking: lastWorking,
    ),
    signingKeys: () => keys,
    headers: () async => {
      'X-HWID': 'h1',
      'X-Install-Id': 'i1',
      'User-Agent': 'FreedoomVPN/1.0',
    },
  );

  test('route order: last working, the others, then through the VPN', () {
    final withVpn = ApiRouteOrder.build(
      api: [a, b],
      lastWorking: b,
      vpnAvailable: true,
    );
    expect(withVpn, [
      ApiRoute(b, viaVpn: false),
      ApiRoute(a, viaVpn: false),
      ApiRoute(b, viaVpn: true),
      ApiRoute(a, viaVpn: true),
    ]);
    final direct = ApiRouteOrder.build(
      api: [a, b],
      lastWorking: null,
      vpnAvailable: false,
    );
    expect(direct, [ApiRoute(a, viaVpn: false), ApiRoute(b, viaVpn: false)]);
  });

  test('a large 2xx JSON answer is decoded whole', () async {
    final body = '{"config":${_read('config_large_signed.json')},"text":"ок"}';
    final direct = _Hosts({'a.example': body});
    final answer = await client(direct).send('POST', '/app/trial');
    expect(answer.keys, ['config', 'text']);
  });

  test('a 2xx answer that is not JSON says what came', () async {
    final direct = _Hosts({'a.example': 'html:<html>oops</html>'});
    await expectLater(
      client(direct).send('POST', '/app/trial'),
      throwsA(
        isA<FreedoomBadAnswerException>().having(
          (e) => e.details,
          'details',
          allOf(contains('String 17'), contains('start "<html>oops</html>"')),
        ),
      ),
    );
  });

  test('falls back to the second address and remembers it', () async {
    final direct = _Hosts({'b.example': '{"ok":true}'});
    final api = client(direct);
    final answer = await api.send('GET', '/app/config');
    expect(answer['ok'], isTrue);
    expect(api.book.lastWorking, b);
    expect(direct.requests.map((r) => r.uri.toString()), [
      'https://a.example/api/v1/app/config',
      'https://b.example/api/v1/app/config',
    ]);
    expect(direct.requests.last.headers['X-HWID'], 'h1');
  });

  test('anonymous requests carry no device headers or token', () async {
    final direct = _Hosts({'a.example': '{"ok":true}'});
    await client(direct).send(
      'POST',
      '/app/probe-report',
      body: {'reports': <Object>[]},
      accessToken: 'secret',
      anonymous: true,
    );
    final headers = direct.requests.single.headers;
    expect(headers['User-Agent'], 'FreedoomVPN/1.0');
    expect(headers.containsKey('X-HWID'), isFalse);
    expect(headers.containsKey('X-Install-Id'), isFalse);
    expect(headers.containsKey('Authorization'), isFalse);
  });

  test('uses the VPN only when every direct address is down', () async {
    final direct = _Hosts({});
    final vpn = _Hosts({'a.example': '{"via":"vpn"}'});
    final api = client(direct, vpn: vpn, vpnOn: true);
    final answer = await api.send('POST', '/app/trial', body: {'hwid': 'h1'});
    expect(answer['via'], 'vpn');
    expect(vpn.requests.single.data, {'hwid': 'h1'});
  });

  test('an API error is not retried on other addresses', () async {
    final direct = _Hosts({'a.example': 409, 'b.example': '{}'});
    final api = client(direct);
    await expectLater(
      api.send('POST', '/app/trial'),
      throwsA(
        isA<FreedoomApiException>()
            .having((e) => e.statusCode, 'status', 409)
            .having((e) => e.code, 'code', 'trial_used'),
      ),
    );
    expect(direct.requests, hasLength(1));
  });

  test('a gateway error moves on to the next address', () async {
    final direct = _Hosts({'a.example': 502, 'b.example': '{"ok":true}'});
    final answer = await client(direct).send('GET', '/app/config');
    expect(answer['ok'], isTrue);
  });

  test('all down: takes the signed list from GitHub, retries', () async {
    final direct = _Hosts({
      'raw.githubusercontent.com': _read('endpoints_signed.json'),
      'api2.freedoomnetwork.org': '{"ok":true}',
    });
    final api = client(direct);
    final answer = await api.send('GET', '/app/config');
    expect(answer['ok'], isTrue);
    expect(api.book.endpoints.api.last.host, 'api2.freedoomnetwork.org');
    expect(api.book.lastWorking?.host, 'api2.freedoomnetwork.org');
  });

  test('nothing reachable gives FreedoomUnreachableException', () async {
    await expectLater(
      client(_Hosts({})).send('GET', '/app/config'),
      throwsA(isA<FreedoomUnreachableException>()),
    );
  });

  test('an unsigned list is ignored', () {
    final api = client(_Hosts({}));
    final unsigned = {
      'v': 1,
      'kid': 'mock',
      'payload': base64Url.encode(utf8.encode('{}')),
      'sig': base64Url.encode(List.filled(64, 0)),
    };
    expect(api.applySignedEndpoints(unsigned), isFalse);
    expect(api.book.endpoints.api, [a, b]);
  });
}
