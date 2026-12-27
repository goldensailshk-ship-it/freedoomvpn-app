import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/db/database/enum.dart';
import 'package:onexray/core/freedoom/config_payload.dart';
import 'package:onexray/core/freedoom/constants.dart';
import 'package:onexray/core/freedoom/route_groups.dart';
import 'package:onexray/core/network/client.dart';
import 'package:onexray/service/connect/runtime.dart';
import 'package:onexray/service/connect/settings.dart';
import 'package:onexray/service/freedoom/api_client.dart';
import 'package:onexray/service/freedoom/subscription_source.dart';
import 'package:onexray/service/servers/subscription/model.dart';
import 'package:onexray/service/servers/subscription/reader.dart';
import 'package:onexray/service/servers/subscription/service.dart';
import 'package:onexray/service/shared/event_bus/service.dart';

Map<String, dynamic> _node(String name, String address, {String? ruRoute}) => {
  'remarks': name,
  'dns': {
    'servers': ['1.1.1.1'],
  },
  'inbounds': [
    {'tag': 'socks', 'protocol': 'socks', 'port': 10808},
  ],
  'outbounds': [
    {
      'tag': 'proxy',
      'protocol': 'vless',
      'settings': {
        'vnext': [
          {'address': address, 'port': 443},
        ],
      },
    },
    {'tag': 'direct', 'protocol': 'freedom'},
  ],
  'routing': {
    'rules': [
      {
        'type': 'field',
        'domain': ['geosite:category-ru'],
        'outboundTag': ruRoute ?? 'proxy',
      },
    ],
  },
};

ConfigPayload _payload(List<Map<String, dynamic>> nodes) => ConfigPayload(
  hwid: 'h',
  scope: ConfigScope.account,
  linkNumber: null,
  issuedAt: DateTime.utc(2026, 12, 13),
  expiresAt: DateTime.utc(2027, 1, 13),
  state: SubscriptionState.active,
  xray: nodes,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the source becomes the automatic selection once', () {
    final stored = ConnectionConfiguration(
      connection: ConnectionSettings.fromJson({
        'expert': true,
        'selection': const ServerSelection.server(7).toJson(),
      }),
    );
    final next = freedoomSelection(stored, 3)!;
    expect(next.connection.expert, isFalse);
    expect(next.connection.selection.kind, SelectionKind.source);
    expect(next.connection.selection.id, 3);
    expect(next.policy.toJson(), stored.policy.toJson());
    expect(freedoomSelection(next, 3), isNull);
  });

  test('one route group is named after the brand', () {
    final content = FreedoomSubscriptionSource.content(
      _payload([
        _node('🇷🇺 Moscow', 'n1.example.org'),
        _node('🇩🇪 Berlin', 'n2.example.org'),
      ]),
    );
    final configs = jsonDecode(content.text) as List;
    expect(configs, hasLength(1));
    expect(configs.single['remarks'], FreedoomConstants.appName);
    expect(
      (configs.single['routing'] as Map)['balancers'][0]['tag'],
      FreedoomRouteGroups.balancerTag,
    );
    expect(
      content.userInfo.expireTimestamp,
      DateTime.utc(2027, 1, 13).millisecondsSinceEpoch ~/ 1000,
    );
  });

  test('a pinned node becomes the only profile, named after it', () {
    final content = FreedoomSubscriptionSource.content(
      _payload([_node('A', 'n1.example.org'), _node('B', 'n2.example.org')]),
      pinned: 'B',
      probeUrl: 'https://probe.example.org/',
    );
    final configs = jsonDecode(content.text) as List;
    expect(configs.single['remarks'], 'B');
    expect(configs.single.containsKey('burstObservatory'), isFalse);

    final automatic = jsonDecode(
      FreedoomSubscriptionSource.content(
        _payload([_node('A', 'n1.example.org'), _node('B', 'n2.example.org')]),
        pinned: 'gone',
        probeUrl: 'https://probe.example.org/',
      ).text,
    ) as List;
    expect(automatic.single['remarks'], FreedoomConstants.appName);
    expect(
      automatic.single['burstObservatory']['pingConfig']['destination'],
      'https://probe.example.org/',
    );
  });

  test('several route groups are named after their nodes', () {
    final content = FreedoomSubscriptionSource.content(
      _payload([
        _node('A', 'n1.example.org'),
        _node('B', 'n2.example.org', ruRoute: 'direct'),
        _node('C', 'n3.example.org'),
      ]),
    );
    final configs = jsonDecode(content.text) as List;
    expect(configs.map((c) => c['remarks']), ['A, C', 'B']);
  });

  test('the running group comes first, so the App connects through it', () {
    final payload = _payload([
      _node('A', 'n1.example.org'),
      _node('B', 'n2.example.org', ruRoute: 'direct'),
      _node('C', 'n3.example.org'),
    ]);
    List<Object?> remarks(String? group) => (jsonDecode(
      FreedoomSubscriptionSource.content(payload, group: group).text,
    ) as List).map((c) => c['remarks']).toList();
    expect(remarks('B'), ['B', 'A, C']);
    expect(remarks('C'), ['A, C', 'B']);
    expect(remarks('gone'), ['A, C', 'B']);
    expect(remarks(null), ['A, C', 'B']);
  });

  test('the mode picks its server group first', () {
    final payload = _payload([
      _node('A', 'n1.example.org'),
      {..._node('M', 'n2.example.org'), 'group': 'ru'},
      _node('C', 'n3.example.org'),
    ]);
    List<Object?> remarks({String? group, String mode = 'foreign'}) =>
        (jsonDecode(
          FreedoomSubscriptionSource.content(
            payload,
            group: group,
            mode: mode,
          ).text,
        ) as List).map((c) => c['remarks']).toList();
    // Same rules, different server groups: never one balancer.
    expect(remarks(), ['A, C', 'M']);
    expect(remarks(mode: 'ru'), ['M', 'A, C']);
    // A remembered group of the other mode is ignored.
    expect(remarks(group: 'M'), ['A, C', 'M']);
    expect(FreedoomSubscriptionSource.modeOf('ru'), 'ru');
    expect(FreedoomSubscriptionSource.modeOf('other'), 'foreign');
  });

  group('stored source', () {
    late AppDatabase database;
    late SubscriptionService service;
    late Future<FreedoomSourceContent> Function() load;
    late List<String> downloads;
    late List<int> selected;

    setUp(() {
      final bus = AppEventBus();
      addTearDown(bus.close);
      database = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(database.close);
      downloads = [];
      selected = [];
      final client = Dio()..httpClientAdapter = _NoDownload(downloads);
      addTearDown(client.close);
      service = SubscriptionService.forTesting(
        database: database,
        client: NetClient.forTesting(client),
        configurationReader: SubscriptionConfigurationReader(
          decode: (text, {ageSecretKey}) async => text,
          validate: (_) async => '',
          readNodes: (_) async => throw StateError('ordinary parser'),
          withFiles: (action) => action(),
        ),
        schedulePing: (_) {},
        readReferences: () => const SubscriptionNodeReferences(),
        loadFreedoom: () => load(),
      );
    });

    test('sync creates and refreshes provider profiles from the API', () async {
      load = () async => FreedoomSubscriptionSource.content(
        _payload([_node('A', 'n1.example.org'), _node('B', 'n2.example.org')]),
      );
      await FreedoomSubscriptionSource.sync(
        service,
        (id) async => selected.add(id),
      );

      final source = (await service.findByUrl(
        FreedoomConstants.subscriptionSourceUrl,
      ))!;
      expect(source.name, FreedoomConstants.appName);
      expect(source.mode, SubscriptionMode.providerManaged.name);
      expect(
        source.expireTimestamp,
        DateTime.utc(2027, 1, 13).millisecondsSinceEpoch ~/ 1000,
      );
      var rows = await database.coreConfigDao.allActiveServerRows();
      expect(
        rows
            .where((row) => row.type == CoreConfigType.Remnawave.name)
            .map((r) => r.name),
        [FreedoomConstants.appName],
      );

      load = () async => FreedoomSubscriptionSource.content(
        _payload([
          _node('A', 'n1.example.org'),
          _node('B', 'n2.example.org', ruRoute: 'direct'),
        ]),
      );
      await FreedoomSubscriptionSource.sync(
        service,
        (id) async => selected.add(id),
      );
      rows = await database.coreConfigDao.allActiveServerRows();
      expect(
        rows
            .where((row) => row.type == CoreConfigType.Remnawave.name)
            .map((r) => r.name)
            .toSet(),
        {'A', 'B'},
      );
      expect(await database.subscriptionDao.allRows, hasLength(1));
      expect(downloads, isEmpty);
      expect(selected, [source.id, source.id]);
    });

    test(
      'a new choice replaces the running profile (IP never changed)',
      () async {
        load = () async => FreedoomSubscriptionSource.content(
          _payload([
            _node('A', 'n1.example.org'),
            _node('B', 'n2.example.org'),
          ]),
          pinned: 'A',
        );
        await FreedoomSubscriptionSource.sync(service, (_) async {});
        Future<List<String>> names() async => [
          for (final row in await database.coreConfigDao.allActiveServerRows())
            if (row.type == CoreConfigType.Remnawave.name) row.name,
        ];
        expect(await names(), ['A']);
        final running =
            (await database.coreConfigDao.allActiveServerRows()).single.id;

        // OneXray protects the profiles of the running VPN on refresh.
        final reader = service.referenceReader;
        service.referenceReader = () async =>
            SubscriptionNodeReferences(runningIds: {running});
        load = () async => FreedoomSubscriptionSource.content(
          _payload([
            _node('A', 'n1.example.org'),
            _node('B', 'n2.example.org'),
          ]),
          pinned: 'B',
        );
        await FreedoomSubscriptionSource.sync(service, (_) async {});
        // Only the new choice is left, so the restarted VPN cannot take A.
        expect(await names(), ['B']);
        expect((await service.referenceReader()).runningIds, {
          running,
        }, reason: 'the protection comes back after the refresh');
        service.referenceReader = reader;
      },
    );

    test('API errors reach the screens unchanged', () async {
      const error = FreedoomApiException(
        statusCode: 403,
        code: 'trial_device_used',
        message: '',
      );
      load = () async => throw error;
      await expectLater(
        FreedoomSubscriptionSource.sync(
          service,
          (id) async => selected.add(id),
        ),
        throwsA(same(error)),
      );
      expect(await database.subscriptionDao.allRows, isEmpty);
      expect(selected, isEmpty);
    });
  });
}

/// The FreedoomVPN source must never be downloaded as a plain URL.
class _NoDownload implements HttpClientAdapter {
  _NoDownload(this.downloads);

  final List<String> downloads;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    downloads.add(options.uri.toString());
    return ResponseBody.fromString('', 404);
  }

  @override
  void close({bool force = false}) {}
}
