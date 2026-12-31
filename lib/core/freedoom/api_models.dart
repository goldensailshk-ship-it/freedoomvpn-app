/// Answers of the FreedoomVPN API used by the App (OpenAPI draft of
/// 09.12.2026 plus the notes of 12-13.12.2026). Parsers are lenient about
/// extra fields and strict about the ones the App relies on.
library;

/// What a set of tokens gives access to.
enum TokenScope {
  /// Device trial without login.
  device,

  /// Full account (Telegram or email login).
  account,

  /// One family link (access code or pasted subscription link).
  link,
}

class ApiTokens {
  const ApiTokens({
    required this.accessToken,
    required this.refreshToken,
    required this.scope,
  });

  final String accessToken;
  final String refreshToken;
  final TokenScope scope;

  factory ApiTokens.fromJson(Map<String, dynamic> json) {
    final access = json['access_token'];
    final refresh = json['refresh_token'];
    if (access is! String || access.isEmpty) {
      throw const FormatException('access_token');
    }
    if (refresh is! String || refresh.isEmpty) {
      throw const FormatException('refresh_token');
    }
    return ApiTokens(
      accessToken: access,
      refreshToken: refresh,
      scope: _scope(json['scope']),
    );
  }

  Map<String, dynamic> toJson() => {
    'access_token': accessToken,
    'refresh_token': refreshToken,
    'scope': scope.name,
  };

  static TokenScope _scope(Object? value) {
    for (final scope in TokenScope.values) {
      if (scope.name == value) {
        return scope;
      }
    }
    throw const FormatException('scope');
  }
}

/// How the device trial changed after a login (section 3 of the spec).
enum TrialTransferResult {
  /// The trial became personal and was extended.
  extended,

  /// This Telegram already used its trial: one more day on this device.
  used,

  /// The personal trial belongs to another device: one more day here.
  oneDevice,

  /// Nothing changed (no device trial, or a paid account).
  none,
}

class TrialTransfer {
  const TrialTransfer({
    required this.result,
    required this.daysAdded,
    required this.text,
  });

  final TrialTransferResult result;
  final int daysAdded;

  /// Message for the user, set by the owner in the bot's settings.
  final String text;

  static TrialTransfer? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final days = json['days_added'];
    final text = json['text'];
    return TrialTransfer(
      result: switch (json['result']) {
        'extended' => TrialTransferResult.extended,
        'used' => TrialTransferResult.used,
        'one_device' => TrialTransferResult.oneDevice,
        _ => TrialTransferResult.none,
      },
      daysAdded: days is int ? days : 0,
      text: text is String ? text : '',
    );
  }
}

enum TelegramLoginStatus { pending, confirmed, denied, expired }

class TelegramLoginStart {
  const TelegramLoginStart({
    required this.loginId,
    required this.deepLink,
    required this.expiresIn,
  });

  final String loginId;
  final Uri deepLink;
  final Duration expiresIn;

  factory TelegramLoginStart.fromJson(Map<String, dynamic> json) {
    final id = json['login_id'];
    final link = json['deep_link'];
    final uri = link is String ? Uri.tryParse(link) : null;
    if (id is! String || id.isEmpty || uri == null) {
      throw const FormatException('telegram start');
    }
    final seconds = json['expires_in'];
    return TelegramLoginStart(
      loginId: id,
      deepLink: uri,
      expiresIn: Duration(seconds: seconds is int ? seconds : 600),
    );
  }
}

class TelegramLoginState {
  const TelegramLoginState({required this.status, this.tokens, this.transfer});

  final TelegramLoginStatus status;
  final ApiTokens? tokens;
  final TrialTransfer? transfer;

  factory TelegramLoginState.fromJson(Map<String, dynamic> json) {
    final status = switch (json['status']) {
      'confirmed' => TelegramLoginStatus.confirmed,
      'denied' => TelegramLoginStatus.denied,
      'expired' => TelegramLoginStatus.expired,
      _ => TelegramLoginStatus.pending,
    };
    final tokens = json['tokens'];
    if (status == TelegramLoginStatus.confirmed &&
        tokens is! Map<String, dynamic>) {
      throw const FormatException('tokens');
    }
    return TelegramLoginState(
      status: status,
      tokens: tokens is Map<String, dynamic>
          ? ApiTokens.fromJson(tokens)
          : null,
      transfer: TrialTransfer.fromJson(json['trial_transfer']),
    );
  }
}

/// One subscription link of the account.
class SubscriptionLink {
  const SubscriptionLink({required this.number, this.label});

  /// 1 is the main link.
  final int number;

  /// Label set by the payer, e.g. "Мама".
  final String? label;
}

class SubscriptionInfo {
  const SubscriptionInfo({
    required this.status,
    required this.expiresAt,
    required this.trial,
    required this.links,
    this.tariffName,
  });

  /// `none`, `active`, `disabled`, `deleted`, `paused` or `blocked`.
  final String status;
  final DateTime? expiresAt;
  final bool trial;
  final String? tariffName;
  final List<SubscriptionLink> links;

  factory SubscriptionInfo.fromJson(Map<String, dynamic> json) {
    final status = json['status'];
    if (status is! String) {
      throw const FormatException('status');
    }
    final expires = json['expires_at'];
    final tariff = json['tariff_name'];
    final links = <SubscriptionLink>[];
    final rawLinks = json['links'];
    if (rawLinks is List) {
      for (final item in rawLinks) {
        final number = item is Map ? item['n'] : null;
        if (number is int) {
          final label = item['label'];
          links.add(
            SubscriptionLink(
              number: number,
              label: label is String && label.isNotEmpty ? label : null,
            ),
          );
        }
      }
    }
    return SubscriptionInfo(
      status: status,
      expiresAt: expires is String ? DateTime.tryParse(expires)?.toUtc() : null,
      trial: json['trial'] == true,
      tariffName: tariff is String ? tariff : null,
      links: List.unmodifiable(links),
    );
  }
}

/// `GET /app/config`.
class AppRemoteConfig {
  const AppRemoteConfig({
    required this.paymentsEnabled,
    required this.whitelistEnabled,
    required this.trialDays,
    required this.minVersion,
    required this.botUsername,
    this.endpointsEnvelope,
    this.probeEnvelope,
    this.modeEnvelope,
    this.reportTicket,
    this.netMapEnvelope,
  });

  final bool paymentsEnabled;
  final bool whitelistEnabled;

  /// Device trial length set by the owner; `null` if the API did not say.
  final int? trialDays;
  final String? minVersion;
  final String? botUsername;

  /// Signed endpoint list (`api_endpoints`), checked by the API client.
  final Object? endpointsEnvelope;

  /// Signed node check settings (`probe`), see FreedoomProbeSettings.
  final Object? probeEnvelope;

  /// Signed `mode` object: thresholds of automatic mode choice and the
  /// `country` by IP, see FreedoomModeSettings.
  final Object? modeEnvelope;

  /// Daily anonymous pass for `X-Report-Ticket` (27.12.2026): bound to
  /// nothing, renewed with every config, the old one is not kept.
  final String? reportTicket;

  /// Signed `net_map` thresholds, see FreedoomNetMapSettings.
  final Object? netMapEnvelope;

  factory AppRemoteConfig.fromJson(Map<String, dynamic> json) {
    final days = json['trial_days'];
    final min = json['min_version'];
    final bot = json['bot_username'];
    final ticket = json['report_ticket'];
    return AppRemoteConfig(
      paymentsEnabled: json['payments_enabled'] == true,
      whitelistEnabled: json['whitelist_enabled'] == true,
      trialDays: days is int ? days : null,
      minVersion: min is String ? min : null,
      botUsername: bot is String && bot.isNotEmpty ? bot : null,
      endpointsEnvelope: json['api_endpoints'],
      probeEnvelope: json['probe'],
      modeEnvelope: json['mode'],
      reportTicket: ticket is String && ticket.isNotEmpty ? ticket : null,
      netMapEnvelope: json['net_map'],
    );
  }
}
