/// Who a signed configuration was issued to.
enum ConfigScope {
  /// Device trial without login (`POST /app/trial`).
  device,

  /// Account logged in through Telegram or email.
  account,

  /// One link of a family subscription (code, QR or pasted link).
  link,
}

/// Subscription state carried in the signed configuration.
enum SubscriptionState {
  active,

  /// The payer blocked the Telegram bot; lifted by /start in the bot.
  paused,
  expired,
}

/// Payload of a signed configuration (agreed format, 12.12.2026).
///
/// `xray` is the array of Xray JSON configurations exactly as Remnawave
/// returned it to the backend, one per node (host).
class ConfigPayload {
  const ConfigPayload({
    required this.hwid,
    required this.scope,
    required this.linkNumber,
    required this.issuedAt,
    required this.expiresAt,
    required this.state,
    required this.xray,
  });

  final String hwid;
  final ConfigScope scope;
  final int? linkNumber;
  final DateTime issuedAt;
  final DateTime expiresAt;
  final SubscriptionState state;
  final List<Map<String, dynamic>> xray;

  /// Parses a verified payload. Throws [FormatException] on missing or wrong
  /// fields, so a half-understood configuration is never used.
  factory ConfigPayload.fromJson(Map<String, dynamic> json) {
    final hwid = json['hwid'];
    final xray = json['xray'];
    if (hwid is! String || hwid.isEmpty) {
      throw const FormatException('hwid');
    }
    if (xray is! List || xray.isEmpty) {
      throw const FormatException('xray');
    }
    final configs = <Map<String, dynamic>>[];
    for (final item in xray) {
      if (item is! Map<String, dynamic>) {
        throw const FormatException('xray item');
      }
      configs.add(item);
    }
    final linkNumber = json['link_n'];
    if (linkNumber != null && linkNumber is! int) {
      throw const FormatException('link_n');
    }
    return ConfigPayload(
      hwid: hwid,
      scope: _enum(ConfigScope.values, json['scope'], 'scope'),
      linkNumber: linkNumber as int?,
      issuedAt: _time(json['issued_at'], 'issued_at'),
      expiresAt: _time(json['expires_at'], 'expires_at'),
      state: _enum(SubscriptionState.values, json['sub_status'], 'sub_status'),
      xray: List.unmodifiable(configs),
    );
  }

  /// Whether this configuration may be used on the device with [deviceHwid]
  /// at [now]: issued for this device and not past `expires_at`.
  bool isUsableOn(String deviceHwid, DateTime now) =>
      hwid == deviceHwid && now.isBefore(expiresAt);

  static T _enum<T extends Enum>(List<T> values, Object? value, String field) {
    for (final item in values) {
      if (item.name == value) {
        return item;
      }
    }
    throw FormatException(field);
  }

  static DateTime _time(Object? value, String field) {
    final parsed = value is String ? DateTime.tryParse(value) : null;
    if (parsed == null) {
      throw FormatException(field);
    }
    return parsed.toUtc();
  }
}
