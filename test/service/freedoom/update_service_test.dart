import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/app_release.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/update_service.dart';

final _apk = utf8.encode('apk bytes');
final _sha = sha256.convert(_apk).toString();

Map<String, dynamic> _release({
  String version = '1.2.0',
  String min = '1.0.0',
  String? sha,
}) => {
  'version': version,
  'min_version': min,
  'url': 'https://api.freedoomnetwork.org/files/app.apk',
  'fallback_url': 'https://github.com/x/releases/app.apk',
  'sha256': sha ?? _sha,
  'changelog_ru': 'Исправления',
  'changelog_en': 'Fixes',
};

void main() {
  late Directory dir;
  late List<Map<String, dynamic>> queries;
  late Map<String, dynamic> answer;
  late DateTime now;
  late List<String> downloads;
  late Map<String, List<int>> files;

  FreedoomUpdateService service(FreedoomStore store, {String? abi}) =>
      FreedoomUpdateService(
        fetch: (query) async {
          queries.add(query);
          return answer;
        },
        currentVersion: () async => '1.1.0+5',
        abi: () async => abi,
        cacheDir: () async => dir,
        download: (url, path, onProgress) async {
          downloads.add(url.host);
          final bytes = files[url.host];
          if (bytes == null) throw const SocketException('down');
          File(path).writeAsBytesSync(bytes);
          onProgress(bytes.length, bytes.length);
        },
        install: (path) async => path.endsWith('.apk') ? 'started' : 'failed',
        store: store,
        now: () => now,
        enabled: true,
      );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('fv-update');
    addTearDown(() => dir.deleteSync(recursive: true));
    queries = [];
    answer = _release();
    now = DateTime.utc(2026, 12, 17, 12);
    downloads = [];
    files = {'api.freedoomnetwork.org': _apk};
  });

  test('asks for this ABI and offers a newer version', () async {
    final s = service(MemoryFreedoomStore(), abi: 'armeabi-v7a');
    final update = (await s.check())!;
    expect(queries.single, {
      'platform': 'android',
      'channel': 'stable',
      'abi': 'armeabi-v7a',
    });
    expect(update.release.version.toString(), '1.2.0');
    expect(update.required, isFalse);
  });

  test('unknown ABI gets the universal APK; checks every 6 hours', () async {
    final s = service(MemoryFreedoomStore(), abi: 'mips');
    await s.check();
    expect(queries.single.containsKey('abi'), isFalse);
    expect(await s.check(), isNull);
    expect(queries, hasLength(1));
    now = now.add(const Duration(hours: 7));
    await s.check();
    expect(queries, hasLength(2));
  });

  test('"Later" hides this version, not a required one', () async {
    final store = MemoryFreedoomStore();
    final s = service(store);
    final update = (await s.check(manual: true))!;
    await s.dismiss(update.release);
    expect(await s.check(manual: false), isNull);
    expect(await s.check(manual: true), isNotNull);
    answer = _release(min: '1.2.0');
    final required = (await s.check(manual: true))!;
    expect(required.required, isTrue);
    now = now.add(const Duration(hours: 7));
    expect(await s.check(), isNotNull);
  });

  test('same or older versions and broken answers offer nothing', () async {
    final s = service(MemoryFreedoomStore());
    answer = _release(version: '1.1.0');
    expect(await s.check(manual: true), isNull);
    answer = {'version': '1.5.0', 'url': 'http://insecure/app.apk'};
    expect(await s.check(manual: true), isNull);
  });

  test('downloads, verifies and falls back to the second address', () async {
    final s = service(MemoryFreedoomStore());
    final release = FreedoomAppRelease.fromJson(_release())!;
    final path = await s.download(release);
    expect(File(path).readAsBytesSync(), _apk);
    expect(await s.install(path), FreedoomInstallResult.started);

    files = {
      'api.freedoomnetwork.org': utf8.encode('tampered'),
      'github.com': _apk,
    };
    downloads.clear();
    expect(await s.download(release), endsWith('FreedoomVPN-1.2.0.apk'));
    expect(downloads, ['api.freedoomnetwork.org', 'github.com']);

    files = {'api.freedoomnetwork.org': utf8.encode('tampered')};
    await expectLater(
      s.download(release),
      throwsA(
        isA<FreedoomUpdateException>().having(
          (e) => e.reason,
          'reason',
          'checksum',
        ),
      ),
    );
    files = {};
    await expectLater(
      s.download(release),
      throwsA(
        isA<FreedoomUpdateException>().having(
          (e) => e.reason,
          'reason',
          'download',
        ),
      ),
    );
  });
}
