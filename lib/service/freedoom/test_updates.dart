import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:onexray/core/freedoom/constants.dart';

/// FreedoomVPN Test only: updates between test builds come from the GitHub
/// pre-releases `test-<version>-<run>` (no backend for `/app/version`).
/// Each one carries `FreedoomVPN-Test-<version>-android.json`: the build
/// number and the SHA-256 of every APK (build_scripts/app/android.py). The
/// answer has the shape of `/app/version`, so the usual updater downloads,
/// checks the SHA-256 and installs.
abstract final class FreedoomTestUpdates {
  /// `https://github.com/<owner>/<repo>` → the releases API of the repo.
  static Uri get releasesApi {
    final path = Uri.parse(FreedoomConstants.sourceUrl).path;
    return Uri.https('api.github.com', '/repos$path/releases', {
      'per_page': '20',
    });
  }

  static Future<Map<String, dynamic>> fetch(
    Map<String, dynamic> query, {
    Dio? dio,
  }) async {
    final client =
        dio ??
        Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 30),
          ),
        );
    final releases = await client.getUri<Object?>(
      releasesApi,
      options: Options(headers: {'Accept': 'application/vnd.github+json'}),
    );
    final release = latest(releases.data);
    if (release == null) return const {};
    final manifestUrl = assetUrl(
      release,
      (name) => name.endsWith('-android.json'),
    );
    if (manifestUrl == null) return const {};
    final manifest = await client.getUri<Object?>(
      manifestUrl,
      options: Options(responseType: ResponseType.plain),
    );
    final data = manifest.data;
    return answer(
      release,
      data is String ? jsonDecode(data) : data,
      query['abi'] as String?,
    );
  }

  /// The newest test pre-release (GitHub lists the newest first).
  static Map<String, dynamic>? latest(Object? releases) {
    if (releases is! List) return null;
    for (final release in releases) {
      if (release is Map<String, dynamic> &&
          release['prerelease'] == true &&
          release['draft'] != true &&
          (release['tag_name'] as String? ?? '').startsWith('test-')) {
        return release;
      }
    }
    return null;
  }

  static Uri? assetUrl(
    Map<String, dynamic> release,
    bool Function(String name) matches,
  ) {
    for (final asset in release['assets'] as List? ?? const []) {
      if (asset is! Map) continue;
      final name = asset['name'];
      final url = asset['browser_download_url'];
      if (name is String && url is String && matches(name)) {
        return Uri.tryParse(url);
      }
    }
    return null;
  }

  /// `/app/version`-shaped answer for [abi] (universal APK otherwise).
  static Map<String, dynamic> answer(
    Map<String, dynamic> release,
    Object? manifest,
    String? abi,
  ) {
    if (manifest is! Map) return const {};
    final files = manifest['files'];
    final version = manifest['version'];
    final build = manifest['build'];
    if (files is! Map || version is! String || build is! int) return const {};
    final file = files[abi] ?? files['universal'];
    if (file is! Map || file['name'] is! String) return const {};
    final url = assetUrl(release, (name) => name == file['name']);
    return {
      'version': '$version+$build',
      'min_version': '0.0.0',
      'url': ?url?.toString(),
      'sha256': file['sha256'],
      'changelog_ru': 'Тестовая сборка ${release['tag_name']}',
      'changelog_en': 'Test build ${release['tag_name']}',
    };
  }
}
