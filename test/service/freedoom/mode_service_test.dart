import 'package:flutter_test/flutter_test.dart';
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
  'routing': {'rules': <Object>[]},
};

class _Harness {
  _Harness({bool russian = true}) {
    service = FreedoomModeService(
      store: store,
      nodes: () => FreedoomNodesService(
        xray: () async => [_node('Berlin'), if (russian) _node('Moscow', 'ru')],
        store: store,
      ),
      rebuild: ({bool reconnect = false}) async => rebuilds.add(reconnect),
      choose: (node) => store.write(FreedoomSubscriptionSource.choiceKey, node),
    );
  }

  final store = MemoryFreedoomStore();
  final rebuilds = <bool>[];
  late final FreedoomModeService service;

  Future<String?> read(String key) => store.read(key);
}

void main() {
  test('the switch shows only with Russian nodes', () async {
    expect((await _Harness().service.load()).available, isTrue);
    final none = await _Harness(russian: false).service.load();
    expect(none.available, isFalse);
    expect(none.mode, 'foreign');
    expect(none.automatic, isTrue);
  });

  test('switching by hand turns automatic choice off and reconnects', () async {
    final h = _Harness();
    await h.store.write(FreedoomSubscriptionSource.choiceKey, 'Berlin');
    await h.service.setMode('ru');
    expect(await h.read(FreedoomSubscriptionSource.modeKey), 'ru');
    expect(await h.read(FreedoomModeService.automaticKey), 'off');
    // A manual server of the other group is dropped.
    expect(await h.read(FreedoomSubscriptionSource.choiceKey), isNull);
    expect(h.rebuilds, [true]);
    expect(h.service.state.value.mode, 'ru');
    expect(h.service.state.value.automatic, isFalse);
  });

  test('an automatic switch keeps automatic choice on', () async {
    final h = _Harness();
    await h.service.setMode('ru', manual: false);
    expect(await h.read(FreedoomModeService.automaticKey), isNull);
  });

  test('a manual server of the other group switches the mode', () async {
    final h = _Harness();
    await h.service.chooseNode('Moscow');
    expect(await h.read(FreedoomSubscriptionSource.modeKey), 'ru');
    expect(await h.read(FreedoomModeService.automaticKey), 'off');
    expect(await h.read(FreedoomSubscriptionSource.choiceKey), 'Moscow');

    final same = _Harness();
    await same.service.chooseNode('Berlin');
    expect(await same.read(FreedoomSubscriptionSource.modeKey), isNull);
    expect(await same.read(FreedoomModeService.automaticKey), isNull);
  });

  test('automatic choice can be turned back on', () async {
    final h = _Harness();
    await h.service.setMode('ru');
    await h.service.setAutomatic(true);
    expect(h.service.state.value.automatic, isTrue);
  });

  test('the last manual server outlives «Автовыбор»', () async {
    final h = _Harness();
    await h.service.chooseNode('Berlin');
    await h.service.chooseNode(null);
    expect(await h.read(FreedoomSubscriptionSource.choiceKey), isNull);
    expect(await h.service.lastManual(), 'Berlin');
  });

  test('the list order is kept, «По пингу» by default', () async {
    final h = _Harness();
    expect(await h.service.sort(), FreedoomServerSort.ping);
    await h.service.setSort(FreedoomServerSort.smart);
    expect(await h.service.sort(), FreedoomServerSort.smart);
    expect(FreedoomServerSort.of('nonsense'), FreedoomServerSort.ping);
  });

  test(
    '«Ручной выбор» is restored when its server vanished from the store',
    () async {
      final h = _Harness();
      await h.service.chooseNode('Berlin');
      // Something cleared the stored server; the mode chosen last stays manual.
      await h.store.write(FreedoomSubscriptionSource.choiceKey, null);
      expect(await h.service.ensureChoice(), 'Berlin');
      expect(await h.read(FreedoomSubscriptionSource.choiceKey), 'Berlin');
      await h.service.chooseNode(null);
      expect(await h.service.ensureChoice(), isNull);
    },
  );
}
