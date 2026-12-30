// Run with --dart-define=FREEDOOM_STAGE=true (FreedoomVPN Stage, 30.12.2026).
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/core/freedoom/endpoints.dart';
import 'package:onexray/core/freedoom/signing_keys.dart';
import 'package:onexray/core/freedoom/stage_build.dart';
import 'package:onexray/core/freedoom/test_build.dart';
import 'package:onexray/service/freedoom/services.dart';

void main() {
  test('Stage: the test backend and only the test environment key', () {
    expect(freedoomStageBuild, isTrue, reason: 'FREEDOOM_STAGE=true');
    expect(freedoomTestBuild, isFalse);
    expect(FreedoomBuildConfig.endpoints.api, FreedoomEndpoints.testing.api);
    expect(
      FreedoomBuildConfig.endpoints.api.single.toString(),
      'https://api-test.freedoomnetwork.org',
    );
    expect(FreedoomSigningKeys.active.keys, [FreedoomStageBuild.kid]);
  }, skip: !freedoomStageBuild);

  test('working build: no test environment key', () {
    expect(FreedoomSigningKeys.active.keys, isNot(contains('k1')));
    expect(
      FreedoomBuildConfig.endpoints.api.single.toString(),
      'https://api.freedoomnetwork.org',
    );
  }, skip: freedoomStageBuild || FreedoomSigningKeys.mockApiEnabled);
}
