import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:onexray/core/freedoom/api_models.dart';
import 'package:onexray/core/freedoom/country_watch.dart';
import 'package:onexray/core/freedoom/probe_settings.dart';
import 'package:onexray/core/freedoom/config_payload.dart';
import 'package:onexray/core/freedoom/device_identity.dart';
import 'package:onexray/core/freedoom/endpoints.dart';
import 'package:onexray/core/freedoom/net_map.dart';
import 'package:onexray/core/freedoom/signed_payload.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/service/freedoom/api_client.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/test_panel.dart';

/// The link is not a FreedoomVPN subscription link.
class ForeignLinkException implements Exception {
  const ForeignLinkException();

  @override
  String toString() => 'ForeignLinkException';
}

/// A configuration was refused: bad signature, other device or expired.
class ConfigRejectedException implements Exception {
  const ConfigRejectedException(this.reason);

  final String reason;

  @override
  String toString() => 'ConfigRejectedException($reason)';
}

/// The login is no longer valid; the user has to log in again.
class SessionExpiredException implements Exception {
  const SessionExpiredException();

  @override
  String toString() => 'SessionExpiredException';
}

/// What the App knows about the current FreedoomVPN session.
class FreedoomSession {
  const FreedoomSession({
    this.tokens,
    this.linkNumber,
    this.trialExpiresAt,
    this.config,
  });

  final ApiTokens? tokens;

  /// Link chosen on this device (accounts with several links).
  final int? linkNumber;

  /// End of the device trial, if this device has one.
  final DateTime? trialExpiresAt;

  /// Last verified configuration, usable offline until it expires.
  final ConfigPayload? config;

  TokenScope? get scope => tokens?.scope;

  /// Logged in through Telegram or email, or with a family link.
  bool get isLoggedIn =>
      scope == TokenScope.account || scope == TokenScope.link;

  bool get isEmpty => tokens == null && config == null;
}

/// FreedoomVPN session: device trial, logins, links and signed configs.
///
/// Every configuration is checked before it is stored or used: signature
/// (built-in keys), device (HWID) and expiry. Tokens and the signed config
/// live in [FreedoomStore] (encrypted on the device).
class FreedoomSessionService {
  FreedoomSessionService({
    required this.api,
    required this.store,
    required this.device,
    required this.signingKeys,
    required this.endpoints,
    DateTime Function()? now,
    this._testPanel,
  }) : _now = now ?? DateTime.now;

  /// FreedoomVPN Test only: reads the panel (tests inject a fake).
  final Future<List<Map<String, dynamic>>> Function(String link)? _testPanel;

  final FreedoomApiClient api;
  final FreedoomStore store;
  final Future<DeviceIdentity> Function() device;
  final Map<String, Uint8List> Function() signingKeys;
  final FreedoomEndpoints Function() endpoints;
  final DateTime Function() _now;

  static const _tokensKey = 'tokens';
  static const _linkKey = 'link_n';
  static const _trialKey = 'trial_expires_at';
  static const _probeKey = 'probe_settings';
  static const _modeKey = 'mode_settings';
  static const netMapKey = 'net_map_settings';
  static const ticketKey = 'report_ticket';
  static const _configKey = 'config';

  /// Bumped when tokens or the stored configuration change (trial started,
  /// login, logout): screens that show the account state reload it.
  final changes = ValueNotifier<int>(0);

  /// The phone clock may run ahead of the backend by this much.
  static const clockMargin = Duration(minutes: 10);

  /// Reads the stored session; a stored config that no longer checks out
  /// (other device, expired, unknown key) is dropped.
  Future<FreedoomSession> load() async {
    final tokens = _decodeTokens(await store.read(_tokensKey));
    final link = int.tryParse(await store.read(_linkKey) ?? '');
    final trial = DateTime.tryParse(await store.read(_trialKey) ?? '');
    ConfigPayload? config;
    final raw = await store.read(_configKey);
    if (raw != null) {
      try {
        config = await _verify(jsonDecode(raw));
      } on ConfigRejectedException {
        await store.write(_configKey, null);
      } on FormatException {
        await store.write(_configKey, null);
      }
    }
    return FreedoomSession(
      tokens: tokens,
      linkNumber: link,
      trialExpiresAt: trial?.toUtc(),
      config: config,
    );
  }

  /// `GET /app/config`; applies a newer signed endpoint list from it.
  /// With a token (device, account or link) the backend adds the daily
  /// report pass (OpenAPI 0.13: `report_ticket` in the `net_map` payload).
  Future<AppRemoteConfig> remoteConfig() async {
    Map<String, dynamic> json;
    if (_decodeTokens(await store.read(_tokensKey)) == null) {
      json = await api.send('GET', '/app/config');
    } else {
      try {
        json = await _authorized('GET', '/app/config');
      } on SessionExpiredException {
        json = await api.send('GET', '/app/config');
      }
    }
    final config = AppRemoteConfig.fromJson(json);
    api.applySignedEndpoints(config.endpointsEnvelope);
    final probe = api.openSigned(config.probeEnvelope);
    if (probe != null) {
      await store.write(_probeKey, jsonEncode(probe));
    }
    final mode = api.openSigned(config.modeEnvelope);
    _country = FreedoomModeSettings.countryOf(mode);
    if (mode != null) {
      await store.write(_modeKey, jsonEncode(mode));
    }
    final netMap = api.openSigned(config.netMapEnvelope);
    if (netMap != null) {
      await store.write(netMapKey, jsonEncode(netMap));
    }
    final inMap = netMap?['report_ticket'];
    final ticket =
        config.reportTicket ??
        (inMap is String && inMap.isNotEmpty ? inMap : null);
    if (ticket != null) {
      // Replaces the previous pass: only the current one is kept.
      await store.write(
        ticketKey,
        jsonEncode({'ticket': ticket, 'at': _now().toUtc().toIso8601String()}),
      );
    }
    return config;
  }

  String? _country;

  /// `country` (by IP) of the last signed `mode` object of this run;
  /// `null` when unknown or not fetched yet.
  String? get country => _country;

  /// Thresholds of automatic mode choice: the last signed `mode` object,
  /// else defaults.
  Future<FreedoomModeSettings> modeSettings() async {
    final raw = await store.read(_modeKey);
    if (raw == null) return const FreedoomModeSettings();
    try {
      return FreedoomModeSettings.fromJson(jsonDecode(raw));
    } on FormatException {
      return const FreedoomModeSettings();
    }
  }

  /// Thresholds of the map of working servers: the last signed `net_map`
  /// object, else defaults.
  Future<FreedoomNetMapSettings> netMapSettings() async {
    final raw = await store.read(netMapKey);
    if (raw == null) return const FreedoomNetMapSettings();
    try {
      return FreedoomNetMapSettings.fromJson(jsonDecode(raw));
    } on FormatException {
      return const FreedoomNetMapSettings();
    }
  }

  /// The daily report pass, `null` when none or older than a day.
  Future<String?> reportTicket() async {
    final raw = await store.read(ticketKey);
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return null;
      final ticket = json['ticket'];
      final at = DateTime.tryParse(json['at'] as String? ?? '');
      if (ticket is! String || at == null) return null;
      return _now().difference(at) < const Duration(days: 1) ? ticket : null;
    } on FormatException {
      return null;
    }
  }

  /// Node check settings: the last signed `probe` object, else defaults.
  Future<FreedoomProbeSettings> probeSettings() async {
    final raw = await store.read(_probeKey);
    if (raw == null) return const FreedoomProbeSettings();
    try {
      return FreedoomProbeSettings.fromJson(jsonDecode(raw));
    } on FormatException {
      return const FreedoomProbeSettings();
    }
  }

  /// Device trial without login (`POST /app/trial`). On a reinstall the
  /// backend continues the same trial; a used-up trial is a
  /// [FreedoomApiException] with code `trial_device_used`.
  Future<ConfigPayload> startDeviceTrial() async {
    final json = await api.send(
      'POST',
      '/app/trial',
      body: await _deviceBody(),
    );
    final config = await _acceptConfig(json['config'], answer: json);
    await _saveTokens(json['tokens']);
    final expires = json['trial_expires_at'];
    if (expires is String && DateTime.tryParse(expires) != null) {
      await store.write(_trialKey, expires);
      changes.value++;
    }
    return config;
  }

  /// Starts a Telegram login; the App opens [TelegramLoginStart.deepLink].
  Future<TelegramLoginStart> startTelegramLogin() async {
    final json = await api.send(
      'POST',
      '/auth/telegram/start',
      body: await _deviceBody(),
    );
    return TelegramLoginStart.fromJson(json);
  }

  /// Polls a Telegram login; on confirmation stores the account tokens.
  Future<TelegramLoginState> pollTelegramLogin(String loginId) async {
    final json = await api.send(
      'GET',
      '/auth/telegram/status',
      query: {'login_id': loginId},
    );
    final state = TelegramLoginState.fromJson(json);
    final tokens = state.tokens;
    if (state.status == TelegramLoginStatus.confirmed && tokens != null) {
      await _startAccount(tokens);
    }
    return state;
  }

  /// Family member: access code from the payer (`POST /auth/access-code`).
  Future<TrialTransfer?> loginWithAccessCode(String code) async {
    final json = await api.send(
      'POST',
      '/auth/access-code',
      body: {...await _deviceBody(), 'code': code.trim()},
    );
    await _startAccount(ApiTokens.fromJson(json));
    return TrialTransfer.fromJson(json['trial_transfer']);
  }

  /// Family member: subscription link forwarded by the payer. Only
  /// FreedoomVPN links are accepted (`POST /app/link`).
  Future<ConfigPayload> loginWithSubscriptionLink(String link) async {
    if (!endpoints().isOurSubscriptionLink(link)) {
      throw const ForeignLinkException();
    }
    if (freedoomTestBuild) {
      // FreedoomVPN Test: straight from the panel, no backend.
      await store.write(FreedoomTestBuild.panelLinkKey, link.trim());
      return _fromTestPanel(link.trim());
    }
    final json = await api.send(
      'POST',
      '/app/link',
      body: {...await _deviceBody(), 'url': link.trim()},
    );
    final config = await _acceptConfig(json['config'], answer: json);
    await _saveTokens(json['tokens']);
    return config;
  }

  /// Fallback login for accounts with a linked email: sends a code.
  Future<void> requestEmailCode(String email) async {
    await api.send(
      'POST',
      '/auth/email/request',
      body: {'email': email.trim()},
    );
  }

  Future<TrialTransfer?> verifyEmailCode(String email, String code) async {
    final json = await api.send(
      'POST',
      '/auth/email/verify',
      body: {...await _deviceBody(), 'email': email.trim(), 'code': code},
    );
    await _startAccount(ApiTokens.fromJson(json));
    return TrialTransfer.fromJson(json['trial_transfer']);
  }

  /// Status and links of the logged-in account.
  Future<SubscriptionInfo> subscription() async =>
      SubscriptionInfo.fromJson(await _authorized('GET', '/subscription'));

  /// Remembers which link this device uses.
  Future<void> chooseLink(int number) =>
      store.write(_linkKey, number.toString());

  /// Fresh signed configuration for the current session.
  Future<ConfigPayload> refreshConfig() async {
    if (freedoomTestBuild) {
      final link = await store.read(FreedoomTestBuild.panelLinkKey);
      if (link != null) return _fromTestPanel(link);
    }
    final session = await load();
    if (session.scope == null || session.scope == TokenScope.device) {
      return startDeviceTrial();
    }
    final link = session.linkNumber;
    final json = await _authorized(
      'GET',
      '/app/subscription-config',
      query: {'link': ?link},
    );
    return _acceptConfig(json['config'], answer: json);
  }

  /// Logs out on the server (best effort) and forgets the account. The
  /// device trial end is kept: the backend still knows it by HWID.
  Future<void> logout() async {
    final tokens = _decodeTokens(await store.read(_tokensKey));
    if (tokens != null) {
      try {
        await api.send(
          'POST',
          '/auth/logout',
          body: {'refresh_token': tokens.refreshToken},
          accessToken: tokens.accessToken,
        );
      } on Exception {
        // Logging out locally must work without the network.
      }
    }
    for (final key in [_tokensKey, _linkKey, _configKey]) {
      await store.write(key, null);
    }
    changes.value++;
  }

  // ---- internals

  Future<Map<String, dynamic>> _deviceBody() async {
    final identity = await device();
    return {
      'hwid': identity.hwid,
      'install_id': identity.installId,
      'platform': identity.platform,
    };
  }

  Future<void> _startAccount(ApiTokens tokens) async {
    await store.write(_tokensKey, jsonEncode(tokens.toJson()));
    await store.write(_linkKey, null);
    await store.write(_configKey, null);
    changes.value++;
  }

  Future<void> _saveTokens(Object? json) async {
    if (json is Map<String, dynamic>) {
      final tokens = ApiTokens.fromJson(json);
      await store.write(_tokensKey, jsonEncode(tokens.toJson()));
      changes.value++;
    }
  }

  Future<ConfigPayload> _acceptConfig(
    Object? envelope, {
    Map<String, dynamic>? answer,
  }) async {
    if (envelope == null && answer != null) {
      throw ConfigRejectedException(
        'no config, answer fields: ${answer.keys.join(', ')}',
      );
    }
    final config = await _verify(envelope);
    await store.write(_configKey, jsonEncode(envelope));
    changes.value++;
    return config;
  }

  /// FreedoomVPN Test only: the panel's Xray JSON as an unsigned
  /// configuration, nodes marked `ru` / `foreign` as the backend will.
  Future<ConfigPayload> _fromTestPanel(String link) async {
    final identity = await device();
    final fetch =
        _testPanel ??
        (String link) async =>
            FreedoomTestPanel.fetch(link, await api.headers());
    final marks = <String, bool>{};
    try {
      final raw = jsonDecode(
        await store.read(FreedoomTestBuild.marksKey) ?? '{}',
      );
      if (raw is Map) {
        for (final entry in raw.entries) {
          if (entry.key is String && entry.value is bool) {
            marks[entry.key as String] = entry.value as bool;
          }
        }
      }
    } on FormatException {
      // No marks: automatic ones only.
    }
    return _acceptConfig(
      FreedoomTestBuild.envelope(
        xray: await fetch(link),
        hwid: identity.hwid,
        now: _now(),
        marks: marks,
      ),
    );
  }

  Future<ConfigPayload> _verify(Object? envelope) async {
    final ConfigPayload config;
    if (freedoomTestBuild && FreedoomTestBuild.isEnvelope(envelope)) {
      // FreedoomVPN Test: unsigned, from the panel; device and expiry are
      // still checked below.
      try {
        // Through JSON, as when read from the store.
        final payload = jsonDecode(jsonEncode((envelope as Map)['payload']));
        config = ConfigPayload.fromJson(payload as Map<String, dynamic>);
      } on FormatException catch (error) {
        throw ConfigRejectedException('format: ${error.message}');
      }
      return _checkDeviceAndExpiry(config);
    }
    try {
      final payload = SignedPayload.open(envelope, signingKeys());
      config = ConfigPayload.fromJson(payload);
    } on SignedPayloadException catch (error) {
      throw ConfigRejectedException(
        '${error.error.name} ${_describeEnvelope(envelope)}',
      );
    } on FormatException catch (error) {
      throw ConfigRejectedException('format: ${error.message}');
    }
    return _checkDeviceAndExpiry(config);
  }

  Future<ConfigPayload> _checkDeviceAndExpiry(ConfigPayload config) async {
    final identity = await device();
    if (config.hwid != identity.hwid) {
      throw ConfigRejectedException(
        'other device: config ${_short(config.hwid)}, '
        'device ${_short(identity.hwid)}',
      );
    }
    final now = _now();
    // A phone clock a little ahead does not end the configuration early
    // (proposal of 31.12.2026: a margin of [clockMargin]).
    if (!now.isBefore(config.expiresAt.add(clockMargin))) {
      throw ConfigRejectedException(
        'expired: expires_at ${config.expiresAt.toIso8601String()}, '
        'phone ${now.toUtc().toIso8601String()}',
      );
    }
    return config;
  }

  static String _short(String hwid) =>
      hwid.length > 6 ? '${hwid.substring(0, 6)}…' : hwid;

  /// Shape of a refused envelope for the error text (no secrets in it:
  /// the payload is the configuration the device asked for).
  static String _describeEnvelope(Object? envelope) {
    if (envelope is! Map) return '(${envelope.runtimeType})';
    String length(Object? value) =>
        value is String ? '${value.length}' : '${value.runtimeType}';
    return '(v ${envelope['v']}, kid ${envelope['kid']}, '
        'payload ${length(envelope['payload'])}, '
        'sig ${length(envelope['sig'])})';
  }

  /// Calls the API with the access token; refreshes it once on 401.
  /// An API call with the session's access token (refreshed once on 401).
  Future<Map<String, dynamic>> call(
    String method,
    String path, {
    Map<String, dynamic>? query,
    Map<String, dynamic>? body,
  }) => _authorized(method, path, query: query, body: body);

  Future<Map<String, dynamic>> _authorized(
    String method,
    String path, {
    Map<String, dynamic>? query,
    Map<String, dynamic>? body,
  }) async {
    final tokens = _decodeTokens(await store.read(_tokensKey));
    if (tokens == null) {
      throw const SessionExpiredException();
    }
    try {
      return await api.send(
        method,
        path,
        query: query,
        body: body,
        accessToken: tokens.accessToken,
      );
    } on FreedoomApiException catch (error) {
      if (error.statusCode != 401) {
        rethrow;
      }
    }
    final refreshed = await _refresh(tokens);
    return api.send(
      method,
      path,
      query: query,
      body: body,
      accessToken: refreshed.accessToken,
    );
  }

  Future<ApiTokens> _refresh(ApiTokens tokens) async {
    try {
      final json = await api.send(
        'POST',
        '/auth/refresh',
        body: {'refresh_token': tokens.refreshToken},
      );
      final refreshed = ApiTokens.fromJson(json);
      await store.write(_tokensKey, jsonEncode(refreshed.toJson()));
      return refreshed;
    } on FreedoomApiException catch (error) {
      if (error.statusCode == 400 || error.statusCode == 401) {
        await store.write(_tokensKey, null);
        throw const SessionExpiredException();
      }
      rethrow;
    }
  }

  static ApiTokens? _decodeTokens(String? raw) {
    if (raw == null) {
      return null;
    }
    try {
      final json = jsonDecode(raw);
      return json is Map<String, dynamic> ? ApiTokens.fromJson(json) : null;
    } on FormatException {
      return null;
    }
  }
}
