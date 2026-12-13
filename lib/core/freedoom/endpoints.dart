/// Addresses of the FreedoomVPN API, subscription links and site.
///
/// Built-in defaults below; newer lists come signed from `GET /app/config`
/// (field `api_endpoints`) or from the signed file `config/endpoints.json` in
/// the public app repository (decision of 13.12.2026). The app keeps the last
/// verified list and tries the addresses in order (see `ApiRouteOrder`).
class FreedoomEndpoints {
  const FreedoomEndpoints({
    required this.api,
    required this.subscription,
    required this.site,
    this.issuedAt,
  });

  /// API base addresses, most preferred first.
  final List<Uri> api;

  /// Accepted subscription link prefixes, e.g.
  /// `https://panel.freedoomnetwork.org/api/sub/`.
  final List<Uri> subscription;

  /// Site addresses, most preferred first.
  final List<Uri> site;

  /// When the backend issued this list; `null` for the built-in one.
  final DateTime? issuedAt;

  /// Built into the app (production).
  static final production = FreedoomEndpoints(
    api: [Uri.parse('https://api.freedoomnetwork.org')],
    subscription: [Uri.parse('https://panel.freedoomnetwork.org/api/sub/')],
    site: [Uri.parse('https://freedoomvpn.org')],
  );

  /// Built into test builds (test environment of section 11 of the spec).
  static final testing = FreedoomEndpoints(
    api: [Uri.parse('https://api-test.freedoomnetwork.org')],
    subscription: [Uri.parse('https://panel.freedoomnetwork.org/api/sub/')],
    site: [Uri.parse('https://test.freedoomvpn.org')],
  );

  /// Raw address of the signed fallback list in the public app repository.
  static final githubFallback = Uri.parse(
    'https://raw.githubusercontent.com/goldensailshk-ship-it/'
    'freedoomvpn-app/main/config/endpoints.json',
  );

  static final _token = RegExp(r'^[A-Za-z0-9_-]{4,}$');

  /// Parses the payload of a signed endpoint list:
  /// `{"api": [...], "subscription": [...], "site": [...], "issued_at": ...}`.
  /// Only `https` addresses without user info are accepted; throws
  /// [FormatException] when a list is missing, empty or invalid.
  factory FreedoomEndpoints.fromJson(Map<String, dynamic> json) {
    final raw = json['issued_at'];
    final issuedAt = raw is String ? DateTime.tryParse(raw) : null;
    return FreedoomEndpoints(
      api: _uris(json['api'], 'api', prefix: false),
      subscription: _uris(json['subscription'], 'subscription', prefix: true),
      site: _uris(json['site'], 'site', prefix: false),
      issuedAt: issuedAt?.toUtc(),
    );
  }

  /// Whether this list should replace [current]: it must be newer.
  bool isNewerThan(FreedoomEndpoints current) {
    final mine = issuedAt;
    if (mine == null) {
      return false;
    }
    final theirs = current.issuedAt;
    return theirs == null || mine.isAfter(theirs);
  }

  /// Whether [link] is a FreedoomVPN subscription link: `https`, no user info,
  /// same host and port as an accepted prefix, path under the prefix path and
  /// followed by a token (the short UUID).
  bool isOurSubscriptionLink(String link) {
    final uri = Uri.tryParse(link.trim());
    if (uri == null || !_isPlainHttps(uri)) {
      return false;
    }
    for (final prefix in subscription) {
      if (uri.host.toLowerCase() != prefix.host.toLowerCase() ||
          uri.port != prefix.port ||
          !uri.path.startsWith(prefix.path)) {
        continue;
      }
      final rest = uri.path.substring(prefix.path.length).split('/').first;
      if (_token.hasMatch(rest)) {
        return true;
      }
    }
    return false;
  }

  static bool _isPlainHttps(Uri uri) =>
      uri.scheme == 'https' && uri.host.isNotEmpty && uri.userInfo.isEmpty;

  static List<Uri> _uris(Object? value, String field, {required bool prefix}) {
    if (value is! List || value.isEmpty) {
      throw FormatException(field);
    }
    final uris = <Uri>[];
    for (final item in value) {
      final uri = item is String ? Uri.tryParse(item) : null;
      if (uri == null || !_isPlainHttps(uri)) {
        throw FormatException(field);
      }
      if (prefix && !uri.path.endsWith('/')) {
        throw FormatException(field);
      }
      uris.add(uri);
    }
    return List.unmodifiable(uris);
  }
}
