import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:onexray/core/freedoom/app_release.dart';
import 'package:onexray/core/pigeon/messages.g.dart';
import 'package:onexray/core/tools/platform.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/test_updates.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pub_semver/pub_semver.dart';

/// What the App should offer after a check.
class FreedoomUpdate {
  const FreedoomUpdate(this.release, {required this.required});

  final FreedoomAppRelease release;

  /// The installed version is below `min_version`: no "Later".
  final bool required;
}

enum FreedoomInstallResult { started, permission, failed }

class FreedoomUpdateException implements Exception {
  const FreedoomUpdateException(this.reason);

  /// `download` (both addresses failed) or `checksum` (file damaged).
  final String reason;

  @override
  String toString() => 'FreedoomUpdateException($reason)';
}

typedef FreedoomDownload = Future<void> Function(
  Uri url,
  String path,
  void Function(int received, int total) onProgress,
);

/// Own updater (plan п. 9): `GET /app/version?platform=android&abi=…` →
/// download the APK of this architecture (main address, then the GitHub
/// fallback) outside the tunnel → SHA-256 check → system installer. Android
/// rejects an APK signed with another key, so only our builds install.
class FreedoomUpdateService {
  FreedoomUpdateService({
    Future<Map<String, dynamic>> Function(Map<String, dynamic> query)? fetch,
    Future<String> Function()? currentVersion,
    Future<String?> Function()? abi,
    Future<Directory> Function()? cacheDir,
    FreedoomDownload? download,
    Future<String> Function(String path)? install,
    this._store,
    DateTime Function()? now,
    bool? enabled,
  }) : _enabled = enabled ?? supported,
       _fetch = fetch ?? _defaultFetch,
       _currentVersion = currentVersion ?? _defaultVersion,
       _abi = abi ?? _defaultAbi,
       _cacheDir = cacheDir ?? getApplicationCacheDirectory,
       _download = download ?? _defaultDownload,
       _install = install ?? FreedoomUpdateHostApi().install,
       _now = now ?? DateTime.now;

  static final instance = FreedoomUpdateService();

  static const checkedKey = 'update_checked_at';
  static const dismissedKey = 'update_dismissed';
  static const checkInterval = Duration(hours: 6);

  final Future<Map<String, dynamic>> Function(Map<String, dynamic> query)
  _fetch;
  final Future<String> Function() _currentVersion;
  final Future<String?> Function() _abi;
  final Future<Directory> Function() _cacheDir;
  final FreedoomDownload _download;
  final Future<String> Function(String path) _install;
  final FreedoomStore? _store;
  final DateTime Function() _now;
  final bool _enabled;

  FreedoomStore get _storage => _store ?? FreedoomServices.instance.store;

  static bool get supported => AppPlatform.isAndroid;

  static Future<Map<String, dynamic>> _defaultFetch(
    Map<String, dynamic> query,
  ) => freedoomTestBuild
      // FreedoomVPN Test: GitHub pre-releases, no backend.
      ? FreedoomTestUpdates.fetch(query)
      : FreedoomServices.instance.api.send('GET', '/app/version', query: query);

  /// The test build compares build numbers too: test builds of one
  /// version differ only by it.
  static Future<String> _defaultVersion() async {
    final info = await PackageInfo.fromPlatform();
    return freedoomTestBuild
        ? '${info.version}+${info.buildNumber}'
        : info.version;
  }

  static Future<String?> _defaultAbi() async {
    try {
      return (await FreedoomDeviceHostApi().read()).abi;
    } on Exception {
      return null;
    }
  }

  static final _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 60),
    ),
  );

  static Future<void> _defaultDownload(
    Uri url,
    String path,
    void Function(int received, int total) onProgress,
  ) => _dio.downloadUri(url, path, onReceiveProgress: onProgress);

  /// Asks the API for this platform and ABI. [manual] ignores the 6-hour
  /// pause and a "Later" for this version.
  Future<FreedoomUpdate?> check({bool manual = false}) async {
    if (!_enabled) return null;
    final now = _now();
    if (!manual) {
      final last = int.tryParse(await _storage.read(checkedKey) ?? '');
      if (last != null &&
          now.difference(DateTime.fromMillisecondsSinceEpoch(last)) <
              checkInterval) {
        return null;
      }
    }
    final abi = await _abi();
    final json = await _fetch({
      'platform': 'android',
      'channel': 'stable',
      if (abi != null && freedoomApkAbis.contains(abi)) 'abi': abi,
    });
    await _storage.write(checkedKey, '${now.millisecondsSinceEpoch}');
    final release = FreedoomAppRelease.fromJson(json);
    if (release == null || !release.installable) return null;
    final raw = await _currentVersion();
    final current = Version.parse(
      freedoomTestBuild ? raw : raw.split('+').first,
    );
    if (!release.newerThan(current)) return null;
    final required = release.requiredFor(current);
    if (!manual &&
        !required &&
        await _storage.read(dismissedKey) == '${release.version}') {
      return null;
    }
    return FreedoomUpdate(release, required: required);
  }

  /// "Later" for this version (a newer one is offered again).
  Future<void> dismiss(FreedoomAppRelease release) =>
      _storage.write(dismissedKey, '${release.version}');

  /// Downloads and verifies the APK; returns its path.
  Future<String> download(
    FreedoomAppRelease release, {
    void Function(double progress)? onProgress,
  }) async {
    final dir = Directory('${(await _cacheDir()).path}/updates');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    final path = '${dir.path}/FreedoomVPN-${release.version}.apk';
    var damaged = false;
    for (final url in [release.url, release.fallbackUrl]) {
      if (url == null) continue;
      try {
        await _download(url, path, (received, total) {
          if (total > 0) onProgress?.call(received / total);
        });
      } on Object {
        continue;
      }
      if (await _sha256(path) == release.sha256) return path;
      // A damaged or substituted file: delete it, try the other address.
      File(path).deleteSync();
      damaged = true;
    }
    throw FreedoomUpdateException(damaged ? 'checksum' : 'download');
  }

  Future<FreedoomInstallResult> install(String path) async =>
      switch (await _install(path)) {
        'started' => FreedoomInstallResult.started,
        'permission' => FreedoomInstallResult.permission,
        _ => FreedoomInstallResult.failed,
      };

  static Future<String> _sha256(String path) async =>
      (await sha256.bind(File(path).openRead()).first).toString();
}
