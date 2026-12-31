/// Constants shared with the FreedoomVPN backend, site and bots (section 11
/// of the spec; names agreed by the main chat on 12.12.2026).
class FreedoomConstants {
  FreedoomConstants._();

  /// The brand the person sees (owner, 30.12.2026): «FreedomVPN».
  static const appName = 'FreedomVPN';

  /// Technical name — User-Agent, files (not changed with the brand).
  static const technicalName = 'FreedoomVPN';

  /// Xray-core version in the pinned libXray (build.yml LIBXRAY_REF); the
  /// nodes run the same version (checked 13.12.2026).
  static const xrayVersion = '26.11.9';

  /// LICENSE-EXCEPTION of OneXray: "Based on OneXray" with this link on the
  /// About screen.
  static const oneXrayUrl = 'https://github.com/YuanDevTeam/OneXray';

  /// GPL-3.0: the App's own source code.
  static const sourceUrl =
      'https://github.com/goldensailshk-ship-it/freedoomvpn-app';

  /// Identifier of the App's subscription source in the OneXray database.
  /// Not downloaded directly: the content comes from the signed
  /// configuration through the API client and its fallback addresses.
  static const subscriptionSourceUrl =
      'https://api.freedoomnetwork.org/api/v1/app/subscription-config';

  /// Own deep link scheme; third-party schemes are not handled.
  static const scheme = 'freedoomvpn';

  /// Request headers sent to the API with every call.
  static const headerHwid = 'X-HWID';
  static const headerDeviceOs = 'X-Device-OS';
  static const headerOsVersion = 'X-Ver-OS';
  static const headerDeviceModel = 'X-Device-Model';
  static const headerInstallId = 'X-Install-Id';

  /// `FreedoomVPN/<version> (<os>; xray <version>)`.
  static String userAgent({
    required String appVersion,
    required String os,
    required String xrayVersion,
  }) => '$technicalName/$appVersion ($os; xray $xrayVersion)';
}
