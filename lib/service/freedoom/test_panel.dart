import 'dart:convert';

import 'package:dio/dio.dart';

/// FreedoomVPN Test only (see core/freedoom/test_build.dart): reads the
/// subscription straight from the Remnawave panel, without the backend.
/// The panel answers `XRAY_JSON` for the App's User-Agent through the
/// owner's response rule «FreedoomVPN»; the device headers are the App's
/// usual ones (`X-HWID` and others), so the phone counts as one device of
/// the subscription when the panel limits devices.
abstract final class FreedoomTestPanel {
  static Future<List<Map<String, dynamic>>> fetch(
    String link,
    Map<String, String> headers, {
    Dio? dio,
  }) async {
    final client =
        dio ??
        Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 30),
            responseType: ResponseType.plain,
          ),
        );
    final response = await client.get<String>(
      link.trim(),
      options: Options(headers: headers, responseType: ResponseType.plain),
    );
    return parse(response.data ?? '');
  }

  /// The panel's answer: a JSON array of Xray configurations (one per
  /// host). Anything else (links in Base64, an HTML page) means the response
  /// rule is missing or below a rule that matched first.
  static List<Map<String, dynamic>> parse(String body) {
    final Object? json;
    try {
      json = jsonDecode(body);
    } on FormatException {
      throw const FormatException(
        'panel did not answer Xray JSON: check the FreedoomVPN response rule',
      );
    }
    if (json is! List || json.isEmpty) {
      throw const FormatException('panel answered no Xray configurations');
    }
    return [
      for (final item in json)
        if (item is Map<String, dynamic>) item,
    ];
  }
}
