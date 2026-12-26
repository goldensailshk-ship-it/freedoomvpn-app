import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/net_map.dart';
import 'package:onexray/core/freedoom/signed_payload.dart';
import 'package:onexray/core/freedoom/signing_keys.dart';
import 'package:onexray/service/freedoom/api_client.dart';
import 'package:onexray/service/freedoom/net_map_service.dart';

Map<String, dynamic> _fixture(String name) =>
    jsonDecode(File('test/fixtures/freedoom/$name').readAsStringSync())
        as Map<String, dynamic>;

void main() {
  final keys = FreedoomSigningKeys.build(production: {}, includeMock: true);
  Map<String, dynamic>? open(Object? envelope) {
    try {
      return SignedPayload.open(envelope, keys);
    } on SignedPayloadException {
      return null;
    }
  }

  late List<(Map<String, String>, String)> calls;
  late Map<String, dynamic> answer;
  late String? ticket;
  late DateTime now;
  Object? failure;

  FreedoomNetMapService service() => FreedoomNetMapService(
    fetch: (query, pass) async {
      calls.add((query, pass));
      if (failure != null) throw failure!;
      return answer;
    },
    open: open,
    ticket: () async => ticket,
    now: () => now,
  );

  setUp(() {
    calls = [];
    answer = _fixture('net_map_answer.json');
    ticket = 'rt_day1';
    now = DateTime.utc(2026, 12, 27, 10);
    failure = null;
  });

  test('the signed map is fetched with the pass and kept for ttl', () async {
    final maps = service();
    final map = await maps.forNetwork('mobile:25001:tac12345');
    expect(map!.scope, 'mobile:25001:12345');
    expect(map.stateOf('UK_REALITY'), FreedoomNetMapState.ok);
    expect(map.stateOf('NL_XHTTP'), FreedoomNetMapState.blocked);
    expect(map.nodes.first.lastOkAt, DateTime.utc(2026, 12, 27, 9, 58));
    expect(calls.single.$1, {
      'net': 'mobile',
      'mcc_mnc': '25001',
      'zone': '12345',
    });
    expect(calls.single.$2, 'rt_day1');

    now = now.add(const Duration(seconds: 299));
    await maps.forNetwork('mobile:25001:tac12345');
    expect(calls, hasLength(1));
    // Another zone is its own map.
    await maps.forNetwork('mobile:25001:tac1');
    expect(calls, hasLength(2));
    now = now.add(const Duration(seconds: 2));
    await maps.forNetwork('mobile:25001:tac12345');
    expect(calls, hasLength(3));
  });

  test('no map without a pass, for other networks or a foreign key', () async {
    expect(await service().forNetwork('default'), isNull);
    ticket = null;
    expect(await service().forNetwork('wifi:x'), isNull);
    expect(calls, isEmpty);
    ticket = 'rt_day1';
    answer = _fixture('net_map_other_key.json');
    expect(await service().forNetwork('wifi:x'), isNull);
    expect(calls.single.$1, {'net': 'wifi'});
  });

  test('API errors give no map', () async {
    failure = const FreedoomUnreachableException();
    expect(await service().forNetwork('wifi:x'), isNull);
    failure = const FreedoomApiException(
      statusCode: 401,
      code: 'bad_ticket',
      message: 'pass',
    );
    expect(await service().forNetwork('wifi:x'), isNull);
  });
}
