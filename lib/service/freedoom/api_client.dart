import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:onexray/core/freedoom/endpoints.dart';
import 'package:onexray/core/freedoom/signed_payload.dart';
import 'package:onexray/core/freedoom/stage_build.dart';

/// One way to reach an API address: directly or through the running VPN.
class ApiRoute {
  const ApiRoute(this.base, {required this.viaVpn});

  final Uri base;
  final bool viaVpn;

  @override
  bool operator ==(Object other) =>
      other is ApiRoute && other.base == base && other.viaVpn == viaVpn;

  @override
  int get hashCode => Object.hash(base, viaVpn);

  @override
  String toString() => '${viaVpn ? 'vpn' : 'direct'} $base';
}

/// Order of attempts for every API request (decision of 13.12.2026): the last
/// address that worked, directly; the other addresses, directly; then the same
/// addresses through the VPN, if it is on. Node checks never use this path.
class ApiRouteOrder {
  ApiRouteOrder._();

  static List<ApiRoute> build({
    required List<Uri> api,
    required Uri? lastWorking,
    required bool vpnAvailable,
  }) {
    final ordered = <Uri>[
      if (lastWorking != null && api.contains(lastWorking)) lastWorking,
      ...api.where((uri) => uri != lastWorking),
    ];
    return [
      for (final uri in ordered) ApiRoute(uri, viaVpn: false),
      if (vpnAvailable)
        for (final uri in ordered) ApiRoute(uri, viaVpn: true),
    ];
  }
}

/// The API answered with an error (`{"ok": false, "error": {...}}`).
class FreedoomApiException implements Exception {
  const FreedoomApiException({
    required this.statusCode,
    required this.code,
    required this.message,
  });

  final int statusCode;

  /// Error key, e.g. `trial_used`; empty if the answer had none.
  final String code;

  /// Text for the user in the account language; may be empty.
  final String message;

  @override
  String toString() => 'FreedoomApiException($statusCode, $code)';
}

/// No API address answered on any route, the GitHub list included.
class FreedoomUnreachableException implements Exception {
  const FreedoomUnreachableException();

  @override
  String toString() => 'FreedoomUnreachableException';
}

/// The API answered 2xx, but the body is not a JSON object. [details] says
/// what came (type, length, headers, start of the text) for test reports.
class FreedoomBadAnswerException implements Exception {
  const FreedoomBadAnswerException(this.details);

  final String details;

  @override
  String toString() => 'FreedoomBadAnswerException($details)';
}

/// Endpoint list in use and the address that answered last.
class EndpointBook {
  EndpointBook({required this._endpoints, this._lastWorking});

  FreedoomEndpoints _endpoints;
  Uri? _lastWorking;

  /// Called after the list or the last working address changed, to persist
  /// them (the store is wired by the caller).
  void Function()? onChanged;

  FreedoomEndpoints get endpoints => _endpoints;
  Uri? get lastWorking => _lastWorking;

  void markWorking(Uri base) {
    if (_lastWorking == base) {
      return;
    }
    _lastWorking = base;
    onChanged?.call();
  }

  /// Replaces the list if [candidate] is newer. Returns whether it did.
  bool offer(FreedoomEndpoints candidate) {
    if (!candidate.isNewerThan(_endpoints)) {
      return false;
    }
    _endpoints = candidate;
    if (_lastWorking != null && !candidate.api.contains(_lastWorking)) {
      _lastWorking = null;
    }
    onChanged?.call();
    return true;
  }
}

/// Client of the FreedoomVPN API (`/api/v1`) that walks [ApiRouteOrder] and,
/// when nothing answers, refreshes the endpoint list from GitHub once.
class FreedoomApiClient {
  FreedoomApiClient({
    required this._direct,
    required this.book,
    required this.signingKeys,
    required this.headers,
    this._viaVpn,
    this.vpnAvailable = _never,
  });

  static const apiPrefix = '/api/v1';

  final Dio _direct;
  final Dio? _viaVpn;
  final EndpointBook book;
  final Map<String, Uint8List> Function() signingKeys;

  /// Device headers (HWID, OS, User-Agent...) for every request.
  final Future<Map<String, String>> Function() headers;

  /// Whether the VPN runs, so requests may go through it.
  final bool Function() vpnAvailable;

  static bool _never() => false;

  /// Sends `method` to `/api/v1` + [path] and returns the JSON object.
  /// Throws [FreedoomApiException] for an API error and
  /// [FreedoomUnreachableException] when no address answers.
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Map<String, dynamic>? query,
    String? accessToken,
    bool anonymous = false,
    Map<String, String>? headers,
  }) async {
    final request = _Request(
      method,
      '$apiPrefix$path',
      body,
      query,
      anonymous,
      headers,
    );
    final first = await _tryRoutes(request, accessToken);
    if (first != null) {
      return first;
    }
    if (await refreshFromGithub()) {
      final second = await _tryRoutes(request, accessToken);
      if (second != null) {
        return second;
      }
    }
    throw const FreedoomUnreachableException();
  }

  /// The payload of a signed envelope from the API, or `null` when it is
  /// missing or not signed by a trusted key.
  Map<String, dynamic>? openSigned(Object? envelope) {
    if (envelope == null) return null;
    try {
      return SignedPayload.open(envelope, signingKeys());
    } on SignedPayloadException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// Verifies a signed endpoint list (from `GET /app/config` or GitHub) and
  /// uses it if it is newer. Returns whether the list changed.
  bool applySignedEndpoints(Object? envelope) {
    try {
      final payload = SignedPayload.open(envelope, signingKeys());
      final list = FreedoomEndpoints.fromJson(payload);
      // FreedoomVPN Stage: only a list of the test environment — a list
      // with the working API would send it to a backend whose key it does
      // not have (31.12.2026).
      if (freedoomStageBuild &&
          !list.api.any(FreedoomEndpoints.testing.api.contains)) {
        return false;
      }
      return book.offer(list);
    } on SignedPayloadException {
      return false;
    } on FormatException {
      return false;
    }
  }

  /// Downloads the signed list from the public repository, directly and then
  /// through the VPN. Returns whether a newer list was applied.
  Future<bool> refreshFromGithub() async {
    for (final client in _clients()) {
      try {
        final response = await client.getUri<Object?>(
          FreedoomEndpoints.githubFallback,
          options: Options(responseType: ResponseType.plain),
        );
        final data = response.data;
        final list = data is String ? jsonDecode(data) : data;
        if (list is! Map) {
          continue;
        }
        return applySignedEndpoints(list);
      } on DioException {
        continue;
      } on FormatException {
        return false;
      }
    }
    return false;
  }

  List<Dio> _clients() {
    final vpn = _viaVpn;
    return [_direct, if (vpn != null && vpnAvailable()) vpn];
  }

  Future<Map<String, dynamic>?> _tryRoutes(
    _Request request,
    String? accessToken,
  ) async {
    final routes = ApiRouteOrder.build(
      api: book.endpoints.api,
      lastWorking: book.lastWorking,
      vpnAvailable: _viaVpn != null && vpnAvailable(),
    );
    final device = await headers();
    final requestHeaders = request.anonymous
        // Anonymous reports: no HWID, install id or device model.
        ? {
            for (final entry in device.entries)
              if (entry.key.toLowerCase() == 'user-agent')
                entry.key: entry.value,
          }
        : {
            ...device,
            if (accessToken != null) 'Authorization': 'Bearer $accessToken',
          };
    requestHeaders.addAll(request.headers ?? const {});
    for (final route in routes) {
      final client = route.viaVpn ? _viaVpn! : _direct;
      final Response<Object?> response;
      try {
        response = await client.requestUri<Object?>(
          _join(route.base, request.path, request.query),
          data: request.body,
          options: Options(
            method: request.method,
            headers: requestHeaders,
            responseType: ResponseType.plain,
            validateStatus: (_) => true,
          ),
        );
      } on DioException {
        continue;
      }
      final status = response.statusCode ?? 0;
      if (_gatewayDown.contains(status)) {
        continue;
      }
      // The address answered: remember it even if the answer is an error.
      book.markWorking(route.base);
      final json = _decode(response.data);
      if (status >= 200 && status < 300) {
        if (json != null) return json;
        final data = response.data;
        if (data == null || (data is String && data.isEmpty)) {
          return <String, dynamic>{};
        }
        throw FreedoomBadAnswerException(_describe(response));
      }
      throw _error(status, json);
    }
    return null;
  }

  /// A proxy in front of the API answered instead of the API itself.
  static const _gatewayDown = {502, 503, 504};

  static Uri _join(Uri base, String path, Map<String, dynamic>? query) {
    final basePath = base.path.endsWith('/')
        ? base.path.substring(0, base.path.length - 1)
        : base.path;
    return base.replace(
      path: '$basePath$path',
      queryParameters: query?.map((key, value) => MapEntry(key, '$value')),
    );
  }

  static String _describe(Response<Object?> response) {
    final data = response.data;
    final text = data is String ? data : '$data';
    final start = text.length > 80 ? text.substring(0, 80) : text;
    final end = text.length > 40 ? text.substring(text.length - 40) : '';
    String header(String name) => response.headers.value(name) ?? '-';
    var error = '';
    if (data is String) {
      try {
        jsonDecode(data);
      } on FormatException catch (e) {
        error = ', json: ${e.message} at ${e.offset}';
      }
    }
    return '${response.statusCode} ${data.runtimeType} ${text.length}, '
        'type ${header('content-type')}, '
        'encoding ${header('content-encoding')}, '
        'length ${header('content-length')}$error, '
        'start "$start", end "$end"';
  }

  /// Dio's default transformer decodes large `application/json` answers
  /// (over 50 KB) itself, even with [ResponseType.plain], so a map comes
  /// instead of the text: accept both.
  static Map<String, dynamic>? _decode(Object? data) {
    if (data is Map<String, dynamic>) {
      return data;
    }
    if (data is Map) {
      return data.map((key, value) => MapEntry('$key', value));
    }
    if (data is! String || data.isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(data);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  static FreedoomApiException _error(int status, Map<String, dynamic>? json) {
    final error = json?['error'];
    final code = error is Map ? error['code'] : null;
    final message = error is Map ? error['message'] : null;
    return FreedoomApiException(
      statusCode: status,
      code: code is String ? code : '',
      message: message is String ? message : '',
    );
  }
}

class _Request {
  const _Request(
    this.method,
    this.path,
    this.body,
    this.query, [
    this.anonymous = false,
    this.headers,
  ]);

  final bool anonymous;

  /// Extra headers, e.g. `X-Report-Ticket`.
  final Map<String, String>? headers;

  final String method;
  final String path;
  final Map<String, dynamic>? body;
  final Map<String, dynamic>? query;
}
