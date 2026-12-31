import 'package:onexray/core/freedoom/net_map.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/service/freedoom/api_client.dart';
import 'package:onexray/service/freedoom/services.dart';

typedef FreedoomNetMapFetcher = Future<Map<String, dynamic>> Function(
  Map<String, String> query,
  String ticket,
);

/// `GET /app/net-map` (main chat, 27.12.2026): the signed map of working
/// servers for the current network and zone, kept for its `ttl_s`.
class FreedoomNetMapService {
  FreedoomNetMapService({
    FreedoomNetMapFetcher? fetch,
    Map<String, dynamic>? Function(Object? envelope)? open,
    Future<String?> Function()? ticket,
    DateTime Function()? now,
  }) : _fetch = fetch ?? _defaultFetch,
       _open = open ?? FreedoomServices.instance.api.openSigned,
       _ticket = ticket ?? FreedoomServices.instance.session.reportTicket,
       _now = now ?? DateTime.now;

  static final instance = FreedoomNetMapService();

  final FreedoomNetMapFetcher _fetch;
  final Map<String, dynamic>? Function(Object? envelope) _open;
  final Future<String?> Function() _ticket;
  final DateTime Function() _now;
  final _cache = <String, ({FreedoomNetMap map, DateTime at})>{};

  static Future<Map<String, dynamic>> _defaultFetch(
    Map<String, String> query,
    String ticket,
  ) => FreedoomServices.instance.api.send(
    'GET',
    '/app/net-map',
    query: query,
    anonymous: true,
    headers: {'X-Report-Ticket': ticket},
  );

  /// The map for this network key of the app; `null` when the network has
  /// no map (other / unknown), there is no daily pass, the answer is not
  /// signed by a trusted key or the API cannot be reached.
  Future<FreedoomNetMap?> forNetwork(String networkKey) async {
    // FreedoomVPN Test: no backend.
    if (freedoomTestBuild) return null;
    final query = netMapQuery(networkKey);
    if (query == null) return null;
    final cacheKey = query.values.join(':');
    final cached = _cache[cacheKey];
    final now = _now();
    // Kept by the local fetch time: the phone clock may differ.
    if (cached != null &&
        now.difference(cached.at) < Duration(seconds: cached.map.ttlS)) {
      return cached.map;
    }
    final ticket = await _ticket();
    if (ticket == null) return null;
    final Map<String, dynamic> answer;
    try {
      answer = await _fetch(query, ticket);
    } on FreedoomApiException {
      return null;
    } on FreedoomUnreachableException {
      return null;
    }
    final payload = _open(answer);
    if (payload == null ||
        payload['scope'] is! String ||
        payload['generated_at'] is! String) {
      return null;
    }
    try {
      final map = FreedoomNetMap.fromJson(payload);
      _cache[cacheKey] = (map: map, at: now);
      return map;
    } on FormatException {
      return null;
    }
  }
}
