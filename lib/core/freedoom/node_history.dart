import 'package:onexray/core/freedoom/node_quality.dart';
import 'package:onexray/core/freedoom/probe.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';

/// What the App remembers about one node in one network (plan п. 7.2).
class FreedoomNodeRecord {
  const FreedoomNodeRecord({
    this.score,
    this.limited = false,
    this.retryIndex = 0,
    this.nextRetryAt,
    this.checkedAt,
  });

  factory FreedoomNodeRecord.fromJson(Map<String, dynamic> json) =>
      FreedoomNodeRecord(
        // `s2`: the score by page time (notes п. 43); the older 0–1 scores
        // are on another scale and start afresh.
        score: (json['s2'] as num?)?.toDouble(),
        limited: json['limited'] == true,
        retryIndex: (json['retry'] as num?)?.toInt() ?? 0,
        nextRetryAt: _time(json['next']),
        checkedAt: _time(json['checked']),
      );

  /// Moving average of scores (weight of a new check: `history_weight`).
  final double? score;

  /// The last download through this node failed (cut-off, drop, stall...).
  /// Not excluded for good: retried on network change and by timer.
  final bool limited;
  final int retryIndex;
  final DateTime? nextRetryAt;
  final DateTime? checkedAt;

  Map<String, dynamic> toJson() => {
    's2': ?score,
    if (limited) 'limited': true,
    if (retryIndex != 0) 'retry': retryIndex,
    'next': ?nextRetryAt?.millisecondsSinceEpoch,
    'checked': ?checkedAt?.millisecondsSinceEpoch,
  };

  static DateTime? _time(Object? value) => value is int
      ? DateTime.fromMillisecondsSinceEpoch(value, isUtc: true)
      : null;
}

/// Node records per network (Wi-Fi fingerprint, mobile MCC-MNC), at most
/// [maxNetworks], the least recently used dropped first. Immutable.
class FreedoomNodeHistory {
  const FreedoomNodeHistory([this._networks = const {}]);

  factory FreedoomNodeHistory.fromJson(Object? json) {
    if (json is! Map || json['networks'] is! List) {
      return const FreedoomNodeHistory();
    }
    final networks = <String, _Network>{};
    for (final item in json['networks'] as List) {
      if (item is! Map || item['key'] is! String) continue;
      final nodes = <String, FreedoomNodeRecord>{};
      final raw = item['nodes'];
      if (raw is Map) {
        for (final entry in raw.entries) {
          if (entry.key is String && entry.value is Map) {
            nodes[entry.key as String] = FreedoomNodeRecord.fromJson(
              Map<String, dynamic>.from(entry.value as Map),
            );
          }
        }
      }
      networks[item['key'] as String] = _Network(
        DateTime.fromMillisecondsSinceEpoch(
          (item['used'] as num?)?.toInt() ?? 0,
          isUtc: true,
        ),
        nodes,
      );
    }
    return FreedoomNodeHistory(networks);
  }

  static const maxNetworks = 20;

  final Map<String, _Network> _networks;

  Map<String, dynamic> toJson() => {
    'networks': [
      for (final entry in _networks.entries)
        {
          'key': entry.key,
          'used': entry.value.used.millisecondsSinceEpoch,
          'nodes': {
            for (final node in entry.value.nodes.entries)
              node.key: node.value.toJson(),
          },
        },
    ],
  };

  Iterable<String> get networks => _networks.keys;

  Map<String, FreedoomNodeRecord> nodes(String network) =>
      Map.unmodifiable(_networks[network]?.nodes ?? const {});

  /// Limited nodes of [network] whose retry time has come.
  List<String> due(String network, DateTime now) => [
    for (final entry in nodes(network).entries)
      if (entry.value.limited &&
          (entry.value.nextRetryAt == null ||
              !entry.value.nextRetryAt!.isAfter(now)))
        entry.key,
  ];

  /// After a network change every limited node is retried at once.
  FreedoomNodeHistory networkChanged(String network, DateTime now) =>
      _update(network, now, (nodes) {
        for (final entry in nodes.entries.toList()) {
          if (entry.value.limited) {
            nodes[entry.key] = FreedoomNodeRecord(
              score: entry.value.score,
              limited: true,
              retryIndex: entry.value.retryIndex,
              nextRetryAt: now,
              checkedAt: entry.value.checkedAt,
            );
          }
        }
      });

  /// Adds a full check (step 1, maybe step 2) of [network].
  FreedoomNodeHistory record(
    String network,
    Map<String, FreedoomNodeQuality> results,
    FreedoomProbeSettings settings,
    DateTime now,
  ) => _update(network, now, (nodes) {
    for (final entry in results.entries) {
      final quality = entry.value;
      if (!quality.measured) continue;
      final old = nodes[entry.key];
      // Answered the ping, speed not measured: the score stays (it is by
      // the page time, notes п. 43). No answer: a zero.
      final fresh = quality.delayMs != null && quality.download == null
          ? null
          : quality.score(settings);
      final score = fresh == null
          ? old?.score
          : old?.score == null
          ? fresh
          : old!.score! * (1 - settings.historyWeight) +
                fresh * settings.historyWeight;
      nodes[entry.key] = _withDownload(
        FreedoomNodeRecord(
          score: score,
          limited: old?.limited ?? false,
          retryIndex: old?.retryIndex ?? 0,
          nextRetryAt: old?.nextRetryAt,
          checkedAt: now,
        ),
        quality.download,
        settings,
        now,
      );
    }
  });

  /// Adds retry downloads (64 KB) of limited nodes: a working one is no
  /// longer limited, a failed one waits for the next interval.
  FreedoomNodeHistory recordRetries(
    String network,
    Map<String, FreedoomProbeResult> downloads,
    FreedoomProbeSettings settings,
    DateTime now,
  ) => _update(network, now, (nodes) {
    for (final entry in downloads.entries) {
      final old = nodes[entry.key] ?? const FreedoomNodeRecord();
      nodes[entry.key] = _withDownload(old, entry.value, settings, now);
    }
  });

  /// Real traffic proved [node] works (plan п. 7.3: a manually chosen
  /// «limited» node passed 2 MB in 2 minutes without stalls).
  FreedoomNodeHistory confirmed(String network, String node, DateTime now) {
    final old = nodes(network)[node];
    if (old == null || !old.limited) return this;
    return _update(network, now, (nodes) {
      nodes[node] = FreedoomNodeRecord(score: old.score, checkedAt: now);
    });
  }

  static FreedoomNodeRecord _withDownload(
    FreedoomNodeRecord record,
    FreedoomProbeResult? download,
    FreedoomProbeSettings settings,
    DateTime now,
  ) {
    if (download == null) return record;
    if (download.works) {
      return FreedoomNodeRecord(score: record.score, checkedAt: now);
    }
    // First failure: the first interval; each failed retry: the next one,
    // then the last interval again and again.
    final index = record.limited
        ? (record.retryIndex + 1).clamp(0, settings.retryMinutes.length - 1)
        : 0;
    return FreedoomNodeRecord(
      score: record.score,
      limited: true,
      retryIndex: index,
      nextRetryAt: now.add(Duration(minutes: settings.retryMinutes[index])),
      checkedAt: now,
    );
  }

  FreedoomNodeHistory _update(
    String network,
    DateTime now,
    void Function(Map<String, FreedoomNodeRecord> nodes) change,
  ) {
    final networks = {
      for (final entry in _networks.entries)
        entry.key: _Network(entry.value.used, {...entry.value.nodes}),
    };
    final current = networks.remove(network) ?? _Network(now, {});
    change(current.nodes);
    networks[network] = _Network(now, current.nodes);
    while (networks.length > maxNetworks) {
      final oldest = networks.entries.reduce(
        (a, b) => a.value.used.isBefore(b.value.used) ? a : b,
      );
      networks.remove(oldest.key);
    }
    return FreedoomNodeHistory(networks);
  }
}

class _Network {
  _Network(this.used, this.nodes);

  final DateTime used;
  final Map<String, FreedoomNodeRecord> nodes;
}
