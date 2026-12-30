import 'package:dio/dio.dart';
import 'package:onexray/core/freedoom/constants.dart';
import 'package:onexray/core/freedoom/endpoints.dart';
import 'package:onexray/core/freedoom/signing_keys.dart';
import 'package:onexray/core/freedoom/stage_build.dart';
import 'package:onexray/service/freedoom/api_client.dart';
import 'package:onexray/service/freedoom/device_service.dart';
import 'package:onexray/service/freedoom/session_service.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Build settings of the FreedoomVPN client.
class FreedoomBuildConfig {
  FreedoomBuildConfig._();

  /// Mock API address for development builds made with
  /// `--dart-define=FREEDOOM_MOCK_API=true
  ///  --dart-define=FREEDOOM_API_BASE=http://10.0.2.2:8080`
  /// (10.0.2.2 is the host computer from the Android emulator).
  static const mockApiBase = String.fromEnvironment('FREEDOOM_API_BASE');

  /// Endpoints this build starts with.
  static FreedoomEndpoints get endpoints {
    if (FreedoomSigningKeys.mockApiEnabled && mockApiBase.isNotEmpty) {
      final production = FreedoomEndpoints.production;
      return FreedoomEndpoints(
        api: [Uri.parse(mockApiBase)],
        subscription: production.subscription,
        site: production.site,
      );
    }
    // FreedoomVPN Stage: the test environment of the backend.
    if (freedoomStageBuild) return FreedoomEndpoints.testing;
    return FreedoomEndpoints.production;
  }
}

/// The FreedoomVPN services of the App, created once.
class FreedoomServices {
  FreedoomServices._();

  static final instance = FreedoomServices._();

  late final FreedoomStore store = SecureFreedoomStore();

  late final FreedoomDeviceService device = FreedoomDeviceService(store: store);

  late final EndpointBook endpoints = EndpointBook(
    endpoints: FreedoomBuildConfig.endpoints,
  );

  late final FreedoomApiClient api = FreedoomApiClient(
    direct: Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 20),
        sendTimeout: const Duration(seconds: 20),
      ),
    ),
    book: endpoints,
    signingKeys: () => FreedoomSigningKeys.active,
    headers: _headers,
  );

  late final FreedoomSessionService session = FreedoomSessionService(
    api: api,
    store: store,
    device: device.identity,
    signingKeys: () => FreedoomSigningKeys.active,
    endpoints: () => endpoints.endpoints,
  );

  String? _appVersion;

  Future<Map<String, String>> _headers() async {
    final identity = await device.identity();
    final version = _appVersion ??= (await PackageInfo.fromPlatform()).version;
    return identity.headers(
      appVersion: version,
      xrayVersion: FreedoomConstants.xrayVersion,
    );
  }
}
