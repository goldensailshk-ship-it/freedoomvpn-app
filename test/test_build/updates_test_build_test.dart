// FreedoomVPN Test only (see session_test_build_test.dart).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:onexray/service/freedoom/update_service.dart';

void main() {
  const skip = freedoomTestBuild ? false : 'needs FREEDOOM_TEST=true';

  FreedoomUpdateService service(String current, String latest) =>
      FreedoomUpdateService(
        fetch: (_) async => {
          'version': latest,
          'min_version': '0.0.0',
          'url': 'https://github.com/o/r/a.apk',
          'sha256': 'a' * 64,
        },
        currentVersion: () async => current,
        abi: () async => 'arm64-v8a',
        cacheDir: () async => Directory.systemTemp,
        store: MemoryFreedoomStore(),
        enabled: true,
      );

  test('a newer test build of the same version is offered', () async {
    expect(
      await service('26.12.2+10012', '26.12.2+10013').check(manual: true),
      isNotNull,
    );
    expect(
      await service('26.12.2+10013', '26.12.2+10013').check(manual: true),
      isNull,
    );
  }, skip: skip);
}
