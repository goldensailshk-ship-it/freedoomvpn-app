import 'dart:async';

import 'package:onexray/core/freedoom/background.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/service/freedoom/test_log.dart';

/// Android's view of the App's network (outside the VPN, so the physical
/// one).
class FreedoomLinkInfo {
  const FreedoomLinkInfo({
    required this.kind,
    this.validated = false,
    this.roaming = false,
    this.suspended = false,
    this.metered = false,
    this.downKbps = 0,
    this.upKbps = 0,
    this.signal,
    this.lost = false,
  });

  factory FreedoomLinkInfo.fromMap(Map<String, Object?> map) {
    int number(String key) => (map[key] as num?)?.toInt() ?? 0;
    bool flag(String key) => map[key] == true;
    return FreedoomLinkInfo(
      kind: map['kind'] as String? ?? 'other',
      validated: flag('validated'),
      roaming: flag('roaming'),
      suspended: flag('suspended'),
      metered: flag('metered'),
      downKbps: number('downKbps'),
      upKbps: number('upKbps'),
      signal: (map['signal'] as num?)?.toInt(),
      lost: flag('lost') || map['kind'] == 'none',
    );
  }

  final String kind;

  /// Android checked that the internet opens.
  final bool validated;
  final bool roaming;
  final bool suspended;
  final bool metered;

  /// Android's estimate of the speed, kilobits per second.
  final int downKbps;
  final int upKbps;

  /// Signal strength, dBm (usually Wi-Fi only).
  final int? signal;
  final bool lost;

  /// No usable network.
  bool get none => lost || suspended;

  /// For the test build's journal, in words and numbers (owner, 25.12.2026:
  /// «не кодом, а на русском языке и цифрами»).
  String text() {
    if (lost) return 'Сеть Android: сети нет';
    final kindText = switch (kind) {
      'mobile' => 'Мобильная',
      'wifi' => 'Wi-Fi',
      'ethernet' => 'Кабель',
      _ => 'Другая сеть',
    };
    return [
      'Сеть Android: $kindText',
      if (validated) 'интернет проверен' else 'интернет не проверен',
      'оценка: загрузка ${speedText(downKbps)}, отдача ${speedText(upKbps)}',
      if (roaming) 'роуминг' else 'не роуминг',
      if (suspended) 'связь приостановлена',
      if (metered) 'с тарификацией' else 'безлимитная',
      if (signal != null) 'сигнал ${signal! < 0 ? '−${-signal!}' : signal} дБм',
    ].join(' · ');
  }

  /// «3,7 МБ/с», «420 КБ/с» from kilobits per second.
  static String speedText(int kbps) {
    final kilobytes = kbps / 8;
    if (kilobytes >= 1000) {
      return '${(kilobytes / 1000).toStringAsFixed(1).replaceAll('.', ',')} МБ/с';
    }
    return '${kilobytes.round()} КБ/с';
  }
}

/// What a message of Android means for the «разведка» (notes п. 41).
enum FreedoomLinkSignal {
  /// Its estimate grew at least twice since the last «разведка».
  better,

  /// Its estimate fell at least twice since the last «разведка».
  worse,

  /// The network is gone or has no internet.
  lost,
}

/// Android's messages about the App's network (owner, 25.12.2026, notes
/// п. 41): «стало лучше» / «стало хуже» are judged against Android's
/// estimate at the last «разведка» ([markReference]); every message goes to
/// the test build's journal in words.
class FreedoomLinkService {
  FreedoomLinkService({
    FreedoomBackgroundClient? client,
    DateTime Function()? now,
    this._log = true,
  }) : _client = client ?? const FreedoomBackgroundClient(),
       _now = now ?? DateTime.now;

  static final instance = FreedoomLinkService();

  /// «Стало лучше / хуже»: at least this many times the reference.
  static const factor = 2;

  final FreedoomBackgroundClient _client;
  final DateTime Function() _now;
  final bool _log;

  FreedoomLinkInfo? latest;
  int? _reference;
  DateTime? _worseAt;

  /// When Android last said «стало лучше».
  DateTime? betterAt;
  String? _lastText;
  StreamSubscription<Map<String, Object?>>? _subscription;
  final _signals = StreamController<FreedoomLinkSignal>.broadcast();

  bool get supported => _client.supported;

  Stream<FreedoomLinkSignal> get signals {
    start();
    return _signals.stream;
  }

  void start() {
    if (_subscription != null || !supported) return;
    _subscription = _client.links.listen(receive);
    unawaited(
      _client.link().then((map) {
        if (map != null && latest == null) receive(map);
      }),
    );
  }

  /// A «разведка» was made: later messages are compared with Android's
  /// estimate now.
  void markReference() {
    final down = latest?.downKbps;
    _reference = down != null && down > 0 ? down : null;
  }

  /// Android said «стало хуже» within [window].
  bool worseWithin(Duration window) {
    final at = _worseAt;
    return at != null && _now().difference(at) <= window;
  }

  void receive(Map<String, Object?> map) {
    final info = FreedoomLinkInfo.fromMap(map);
    final wasNone = latest?.none ?? false;
    latest = info;
    final text = info.text();
    if (_log && freedoomTestBuild && text != _lastText) {
      unawaited(FreedoomTestLog.instance.add('android', {'text': text}));
    }
    _lastText = text;
    if (info.none) {
      if (!wasNone) _signals.add(FreedoomLinkSignal.lost);
      return;
    }
    final reference = _reference;
    final down = info.downKbps;
    if (reference == null || down <= 0) {
      if (wasNone) _better();
      return;
    }
    if (down >= reference * factor || wasNone) {
      _reference = down;
      _better();
    } else if (down * factor <= reference) {
      _reference = down;
      _worseAt = _now();
      _signals.add(FreedoomLinkSignal.worse);
    }
  }

  void _better() {
    betterAt = _now();
    _signals.add(FreedoomLinkSignal.better);
  }

  void dispose() {
    unawaited(_subscription?.cancel());
    _subscription = null;
  }
}
