import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/country_watch.dart';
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

class _Harness {
  _Harness() {
    final modes = FreedoomModeService(
      store: store,
      nodes: () => FreedoomNodesService(
        xray: () async => [_node('Berlin'), _node('Moscow', 'ru')],
        store: store,
      ),
      rebuild: ({bool reconnect = false}) async => rebuilds++,
      choose: (_) async {},
    );
    service =
        FreedoomCountryService(
            store: store,
            modes: modes,
            country: () async {
              if (offline) throw Exception('offline');
              return country;
            },
            networkKey: () async => network,
            networkChanges: const Stream.empty(),
            settings: () async => const FreedoomModeSettings(),
            now: () => now,
          )
          ..onAsk = () async {
            asked++;
            return answer;
          };
  }

  final store = MemoryFreedoomStore();
  late final FreedoomCountryService service;
  var now = DateTime.utc(2026, 12, 18, 10);
  String? country = 'RU';
  String network = 'mobile:25001';
  bool offline = false;
  FreedoomModeAnswer? answer = FreedoomModeAnswer.no;
  var asked = 0;
  var rebuilds = 0;

  Future<void> after(int minutes) async {
    now = now.add(Duration(minutes: minutes));
    await service.check();
  }

  Future<String?> mode() => store.read(FreedoomSubscriptionSource.modeKey);
}

void main() {
  test('abroad for 30 minutes asks; «Да» picks Russian servers', () async {
    final h = _Harness()
      ..country = 'DE'
      ..network = 'mobile:26201'
      ..answer = FreedoomModeAnswer.yes;
    await h.after(0);
    await h.after(20);
    expect(h.asked, 0);
    await h.after(10);
    expect(h.asked, 1);
    expect(await h.mode(), 'ru');
    // Automatic choice stays on after «Да».
    expect(await h.store.read(FreedoomModeService.automaticKey), isNull);
  });

  test('«Нет» asks again only after a day', () async {
    final h = _Harness()
      ..country = 'TR'
      ..network = 'wifi:home';
    await h.after(0);
    await h.after(30);
    expect(h.asked, 1);
    await h.after(60);
    await h.after(22 * 60);
    expect(h.asked, 1);
    await h.after(60);
    expect(h.asked, 2);
    expect(await h.mode(), isNull);
  });

  test('«Больше не спрашивать» turns automatic choice off', () async {
    final h = _Harness()
      ..country = 'TR'
      ..answer = FreedoomModeAnswer.never
      ..network = 'wifi:home';
    await h.after(0);
    await h.after(30);
    expect(await h.store.read(FreedoomModeService.automaticKey), 'off');
    await h.after(25 * 60);
    expect(h.asked, 1);
  });

  test('back in Russia: foreign internet without a question', () async {
    final h = _Harness();
    await h.store.write(FreedoomSubscriptionSource.modeKey, 'ru');
    await h.after(0);
    await h.after(30);
    expect(h.asked, 0);
    expect(await h.mode(), 'foreign');
    expect(h.rebuilds, 1);
  });

  test('a 5-minute foreign tower asks nothing', () async {
    final h = _Harness();
    await h.after(0);
    await h.after(30);
    // A border tower of another country for 5 minutes, then home again.
    h.network = 'mobile:24801';
    await h.after(5);
    h.network = 'mobile:25001';
    await h.after(5);
    await h.after(60);
    expect(h.asked, 0);
  });

  test('roaming: a Russian SIM abroad with a Russian IP is asked', () async {
    // The visited network's MCC; the IP comes from the home operator.
    final h = _Harness()
      ..country = 'RU'
      ..network = 'mobile:29340';
    await h.after(0);
    await h.after(30);
    expect(h.asked, 1);
  });

  test('a local SIM abroad is asked the same way', () async {
    final h = _Harness()
      ..country = 'TH'
      ..network = 'mobile:52001';
    await h.after(0);
    await h.after(30);
    expect(h.asked, 1);
  });

  test('mobile networks do not depend on the API', () async {
    final h = _Harness()
      ..offline = true
      ..network = 'mobile:26201';
    await h.after(0);
    await h.after(30);
    expect(h.asked, 1);
  });

  test('Wi-Fi without the API gives no answer', () async {
    final h = _Harness()
      ..offline = true
      ..network = 'wifi:hotel';
    await h.after(0);
    await h.after(60);
    expect(h.asked, 0);
  });

  test('nothing is asked without the main screen', () async {
    final h = _Harness()
      ..country = 'DE'
      ..network = 'wifi:x';
    h.service.onAsk = null;
    await h.after(0);
    await h.after(30);
    expect(await h.store.read(FreedoomCountryService.askedKey), isNull);
  });
}
