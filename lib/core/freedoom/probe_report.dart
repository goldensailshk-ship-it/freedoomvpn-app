/// One anonymous node check result for `POST /app/probe-report` (plan
/// п. 7.4): node, its server group, operator, connection type, protocol, speed, latency,
/// cut-off, time to 10 minutes. No tower, coordinates, IP, HWID or account.
class FreedoomProbeRecord {
  const FreedoomProbeRecord({
    required this.node,
    required this.connection,
    required this.at,
    this.group = 'foreign',
    this.operatorCode,
    this.operatorName,
    this.protocol,
    this.delayMs,
    this.kbps,
    this.cutOff = false,
    this.limited = false,
    this.net,
    this.mccMnc,
    this.zone,
    this.ttfbMs,
    this.status,
  });

  factory FreedoomProbeRecord.fromJson(Map<String, dynamic> json) =>
      FreedoomProbeRecord(
        node: json['node'] as String,
        group: json['group'] as String? ?? 'foreign',
        connection: json['connection'] as String? ?? 'other',
        at: DateTime.parse(json['at'] as String),
        operatorCode: json['operator_code'] as String?,
        operatorName: json['operator_name'] as String?,
        protocol: json['protocol'] as String?,
        delayMs: (json['delay_ms'] as num?)?.toInt(),
        kbps: (json['kbps'] as num?)?.toInt(),
        cutOff: json['cut_off'] == true,
        limited: json['limited'] == true,
        net: json['net'] as String?,
        mccMnc: json['mcc_mnc'] as String?,
        zone: json['zone'] as String?,
        ttfbMs: (json['ttfb_ms'] as num?)?.toInt(),
        status: json['status'] as String?,
      );

  /// Host name from the panel.
  final String node;

  /// `ru` or `foreign` (FreedoomServerGroup), from the configuration.
  final String group;

  /// mobile / wifi / other (5G/LTE is not read: it needs a permission).
  final String connection;

  /// Check time rounded down to 10 minutes (UTC).
  final DateTime at;
  final String? operatorCode;
  final String? operatorName;

  /// For example "vless/xhttp/reality" or "hysteria".
  final String? protocol;
  final int? delayMs;
  final int? kbps;
  final bool cutOff;
  final bool limited;

  /// Map of working servers (27.12.2026): `mobile` or `wifi` (the backend
  /// finds the Wi-Fi provider by the request IP).
  final String? net;
  final String? mccMnc;

  /// Cell zone (TAC/LAC digits), only with the location permission.
  final String? zone;

  /// Time to the first byte of the download.
  final int? ttfbMs;

  /// `ok`, `limited` or `na`; none for ping-only results.
  final String? status;

  static DateTime roundTime(DateTime time) {
    final utc = time.toUtc();
    return DateTime.utc(
      utc.year,
      utc.month,
      utc.day,
      utc.hour,
      utc.minute - utc.minute % 10,
    );
  }

  Map<String, dynamic> toJson() => {
    'node': node,
    'group': group,
    'connection': connection,
    'at': at.toUtc().toIso8601String(),
    'operator_code': ?operatorCode,
    'operator_name': ?operatorName,
    'protocol': ?protocol,
    'delay_ms': ?delayMs,
    'kbps': ?kbps,
    'cut_off': cutOff,
    'limited': limited,
    'net': ?net,
    'mcc_mnc': ?mccMnc,
    'zone': ?zone,
    'ttfb_ms': ?ttfbMs,
    'status': ?status,
  };
}

/// "vless/xhttp/reality" from a node's outbound; `null` when unknown.
String? describeProtocol(Map<String, dynamic>? outbound) {
  final protocol = outbound?['protocol'];
  if (protocol is! String) return null;
  final stream = outbound!['streamSettings'];
  if (stream is! Map) return protocol;
  final network = stream['network'];
  final security = stream['security'];
  return [
    protocol,
    if (network is String && network.isNotEmpty) network,
    if (security is String && security.isNotEmpty && security != 'none')
      security,
  ].join('/');
}

/// Bytes spent on node checks today and this month (shown in settings).
class FreedoomProbeTraffic {
  const FreedoomProbeTraffic({
    this.day = '',
    this.dayBytes = 0,
    this.month = '',
    this.monthBytes = 0,
  });

  factory FreedoomProbeTraffic.fromJson(Object? json) => json is Map
      ? FreedoomProbeTraffic(
          day: json['day'] as String? ?? '',
          dayBytes: (json['day_bytes'] as num?)?.toInt() ?? 0,
          month: json['month'] as String? ?? '',
          monthBytes: (json['month_bytes'] as num?)?.toInt() ?? 0,
        )
      : const FreedoomProbeTraffic();

  final String day;
  final int dayBytes;
  final String month;
  final int monthBytes;

  static String _day(DateTime t) => t.toIso8601String().substring(0, 10);
  static String _month(DateTime t) => t.toIso8601String().substring(0, 7);

  /// Totals as of [now] (a new day or month starts from zero).
  FreedoomProbeTraffic at(DateTime now) => FreedoomProbeTraffic(
    day: _day(now),
    dayBytes: day == _day(now) ? dayBytes : 0,
    month: _month(now),
    monthBytes: month == _month(now) ? monthBytes : 0,
  );

  FreedoomProbeTraffic add(int bytes, DateTime now) {
    final current = at(now);
    return FreedoomProbeTraffic(
      day: current.day,
      dayBytes: current.dayBytes + bytes,
      month: current.month,
      monthBytes: current.monthBytes + bytes,
    );
  }

  Map<String, dynamic> toJson() => {
    'day': day,
    'day_bytes': dayBytes,
    'month': month,
    'month_bytes': monthBytes,
  };
}
