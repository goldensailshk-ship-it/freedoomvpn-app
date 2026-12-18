import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/test_log.dart';
import 'package:onexray/service/freedoom/test_updates.dart';

Map<String, dynamic> _release(String tag, {bool pre = true}) => {
  'tag_name': tag,
  'prerelease': pre,
  'draft': false,
  'assets': [
    for (final name in [
      'FreedoomVPN-Test-26.12.2-android.json',
      'FreedoomVPN-Test-26.12.2-android-arm64-v8a.apk',
      'FreedoomVPN-Test-26.12.2-android-universal.apk',
    ])
      {
        'name': name,
        'browser_download_url':
            'https://github.com/o/r/releases/download/$tag/$name',
      },
  ],
};

const _manifest = {
  'version': '26.12.2',
  'build': 10013,
  'files': {
    'arm64-v8a': {
      'name': 'FreedoomVPN-Test-26.12.2-android-arm64-v8a.apk',
      'sha256': 'aa',
    },
    'universal': {
      'name': 'FreedoomVPN-Test-26.12.2-android-universal.apk',
      'sha256': 'bb',
    },
  },
};

void main() {
  test('the releases API of our repository', () {
    expect(
      FreedoomTestUpdates.releasesApi.toString(),
      'https://api.github.com/repos/goldensailshk-ship-it/freedoomvpn-app/'
      'releases?per_page=20',
    );
  });

  test('the newest test pre-release is taken', () {
    final latest = FreedoomTestUpdates.latest([
      _release('v26.12.2', pre: false),
      _release('test-26.12.2-13'),
      _release('test-26.12.2-12'),
    ]);
    expect(latest?['tag_name'], 'test-26.12.2-13');
    expect(FreedoomTestUpdates.latest([_release('v1', pre: false)]), isNull);
    expect(FreedoomTestUpdates.latest('x'), isNull);
  });

  test('the answer has the shape of /app/version for the ABI', () {
    final release = _release('test-26.12.2-13');
    final arm = FreedoomTestUpdates.answer(release, _manifest, 'arm64-v8a');
    expect(arm['version'], '26.12.2+10013');
    expect(arm['sha256'], 'aa');
    expect(arm['url'], endsWith('android-arm64-v8a.apk'));
    final other = FreedoomTestUpdates.answer(release, _manifest, 'x86_64');
    expect(other['url'], endsWith('android-universal.apk'));
    expect(FreedoomTestUpdates.answer(release, {'files': 1}, null), isEmpty);
  });

  test('the journal keeps the newest entries', () async {
    final store = MemoryFreedoomStore();
    final log = FreedoomTestLog(store: store);
    for (var i = 0; i < FreedoomTestLog.maxEntries + 5; i++) {
      unawaited(log.add('switch', {'n': i}));
    }
    await log.add('switch', {'n': -1});
    final entries = await log.read();
    expect(entries, hasLength(FreedoomTestLog.maxEntries));
    expect(entries.last['n'], -1);
    await log.clear();
    expect(await log.read(), isEmpty);
  });
}
