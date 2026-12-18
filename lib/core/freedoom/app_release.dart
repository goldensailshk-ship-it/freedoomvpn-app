import 'package:onexray/core/freedoom/test_build.dart';
import 'package:pub_semver/pub_semver.dart';

/// `GET /app/version` (with `abi` for Android): the latest release for this
/// platform and architecture, and the oldest version still allowed.
class FreedoomAppRelease {
  const FreedoomAppRelease({
    required this.version,
    required this.minVersion,
    this.url,
    this.fallbackUrl,
    this.sha256,
    this.changelogRu = '',
    this.changelogEn = '',
  });

  /// `null` when the answer is malformed.
  static FreedoomAppRelease? fromJson(Map<String, dynamic> json) {
    final version = _version(json['version']);
    if (version == null) return null;
    Uri? https(Object? value) {
      final uri = value is String ? Uri.tryParse(value) : null;
      return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty
          ? uri
          : null;
    }

    final sha = json['sha256'];
    return FreedoomAppRelease(
      version: version,
      minVersion: _version(json['min_version']) ?? Version.none,
      url: https(json['url']),
      fallbackUrl: https(json['fallback_url']),
      sha256: sha is String && RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha)
          ? sha.toLowerCase()
          : null,
      changelogRu: json['changelog_ru'] as String? ?? '',
      changelogEn: json['changelog_en'] as String? ?? '',
    );
  }

  final Version version;
  final Version minVersion;
  final Uri? url;
  final Uri? fallbackUrl;
  final String? sha256;
  final String changelogRu;
  final String changelogEn;

  /// A file to download and a checksum to verify it with.
  bool get installable => url != null && sha256 != null;

  bool newerThan(Version current) => version > current;

  /// The installed version is no longer allowed.
  bool requiredFor(Version current) => current < minVersion;

  String changelog(String languageCode) =>
      languageCode == 'ru' || changelogEn.isEmpty ? changelogRu : changelogEn;

  static Version? _version(Object? value) {
    if (value is! String) return null;
    try {
      // The test build compares build numbers too (FreedoomVPN Test builds
      // of one version differ only by it); the API sends no build part.
      return Version.parse(freedoomTestBuild ? value : value.split('+').first);
    } on FormatException {
      return null;
    }
  }
}

/// ABIs the release has separate APKs for; others get the universal one.
const freedoomApkAbis = {'arm64-v8a', 'armeabi-v7a', 'x86_64'};
