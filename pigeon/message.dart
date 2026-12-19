import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/core/pigeon/messages.g.dart',
    dartOptions: DartOptions(),
    kotlinOut:
        'android/app/src/main/kotlin/net/yuandev/onexray/pigeon/Messages.g.kt',
    kotlinOptions: KotlinOptions(package: "net.yuandev.onexray.pigeon"),
    swiftOut: 'swift/App/pigeon/Messages.g.swift',
    swiftOptions: SwiftOptions(),
    dartPackageName: 'onexray',
  ),
)
@HostApi()
abstract class BridgeHostApi {
  @asyncCallback
  String getTunFilesDir();

  @asyncCallback
  NativeVpnCommandResult readVpnStatus();

  @asyncCallback
  NativeVpnCommandResult startVpn();

  @asyncCallback
  NativeVpnCommandResult stopVpn();

  @asyncCallback
  String invoke(String requestJson);

  //platform======================
  @asyncCallback
  PlatformPermissionResult queryPlatformPermission();

  @asyncCallback
  PlatformPermissionResult requestPlatformPermission();

  @asyncCallback
  AppleVpnRemovalResult removeAppleVpn();

  //android=======================

  @asyncCallback
  List<AndroidAppInfo> getInstalledApps();

  @asyncCallback
  Uint8List? getAppIcon(String packageName);

  //macOS======================
  @asyncCallback
  bool useSystemExtension();

  @asyncCallback
  AppleVpnCapabilities appleVpnCapabilities();

  @asyncCallback
  NativeLaunchAtLoginResult queryLaunchAtLogin();

  @asyncCallback
  NativeLaunchAtLoginResult setLaunchAtLogin(bool enabled);

  @asyncCallback
  bool openLaunchAtLoginSettings();

  //Apple app icon======================
  @asyncCallback
  bool setAppIcon(String appIcon);

  @asyncCallback
  String getCurrentAppIcon();
}

enum VpnStatus { disconnecting, disconnected, connecting, connected }

/// macOS local proxy runtime; this does not create a VPN configuration.
@HostApi()
abstract class BridgeDesktopProxyApi {
  @asyncCallback
  NativeVpnCommandResult startProxy(String requestJson);

  @asyncCallback
  NativeVpnCommandResult stopProxy();

  @asyncCallback
  NativeVpnCommandResult readProxyStatus();
}

@HostApi()
abstract class AppleWidgetHostApi {
  @asyncCallback
  String? takeAction();

  @asyncCallback
  void setLanguage(String languageCode);

  @asyncCallback
  String beginPreparation();

  @asyncCallback
  void finishPreparation(String token);

  @asyncCallback
  NativeVpnCommandResult startPreparedVpn(String token, String requestJson);

  @asyncCallback
  void setStartBlocked(bool blocked);
}

class AndroidAutomationSettings {
  AndroidAutomationSettings({required this.enabled, this.token});
  final bool enabled;
  final String? token;
}

@HostApi()
abstract class AndroidAutomationHostApi {
  @asyncCallback
  AndroidAutomationSettings read();

  @asyncCallback
  AndroidAutomationSettings setEnabled(bool enabled);

  @asyncCallback
  AndroidAutomationSettings resetToken();

  @asyncCallback
  void setStartBlocked(bool blocked);

  @asyncCallback
  void clear();
}

class BackupLocation {
  BackupLocation({required this.identifier, required this.label});
  final String identifier;
  final String label;
}

/// FreedoomVPN: raw device data for the HWID and the device headers.
/// `deviceId` is ANDROID_ID; the App hashes it before sending anything.
class FreedoomDeviceInfo {
  FreedoomDeviceInfo({
    required this.deviceId,
    required this.model,
    required this.osVersion,
    this.abi,
  });
  final String deviceId;
  final String model;
  final String osVersion;

  /// Preferred ABI (Build.SUPPORTED_ABIS[0]) for the update APK.
  final String? abi;
}

/// Result of an update install request: `started`, `permission` (the
/// system "install unknown apps" screen was opened) or `failed`.
@HostApi()
abstract class FreedoomUpdateHostApi {
  String install(String apkPath);
}

@HostApi()
abstract class FreedoomDeviceHostApi {
  FreedoomDeviceInfo read();

  /// Opens the Android VPN settings (to turn off another app's always-on
  /// VPN). Returns whether the settings screen opened.
  bool openVpnSettings();
}

/// Current underlying network for per-network node history: `kind` is
/// wifi / mobile / ethernet / other / none; `key` is an anonymous id
/// (Wi-Fi: hash of gateway, DNS and IPv6 prefix; mobile: MCC-MNC).
class FreedoomNetworkInfo {
  FreedoomNetworkInfo({
    required this.kind,
    required this.key,
    this.operatorName,
  });

  String kind;
  String key;

  /// Mobile operator name (no permission needed); null on Wi-Fi.
  String? operatorName;
}

@HostApi()
abstract class FreedoomNetworkHostApi {
  FreedoomNetworkInfo current();
}

/// Sent when the underlying network changes (no permissions needed).
@FlutterApi()
abstract class FreedoomNetworkFlutterApi {
  void changed(FreedoomNetworkInfo info);
}

/// FreedoomVPN fcore (Go, bound together with libXray): JSON in, JSON out.
@HostApi()
abstract class FreedoomCoreHostApi {
  @asyncCallback
  String invoke(String request);
}

@HostApi()
abstract class FileExportHostApi {
  @asyncCallback
  bool saveFile(String path, String name);
}

@HostApi()
abstract class BackupHostApi {
  @asyncCallback
  BackupLocation? selectBackupFile(bool create);

  @asyncCallback
  void requireBackupAccess(String identifier);

  @asyncCallback
  void releaseBackupFile(String identifier);
}

@HostApi()
abstract class AppleBackupHostApi {
  @asyncCallback
  bool hasBackupFileContents(String identifier);

  @asyncCallback
  Uint8List readBackupFile(String identifier);

  @asyncCallback
  void writeBackupFile(String identifier, Uint8List bytes);
}

class AppleVpnCapabilities {
  AppleVpnCapabilities({
    required this.serviceExclusions,
    required this.deviceCommunication,
  });
  final bool serviceExclusions;
  final bool deviceCommunication;
}

enum PlatformPermissionKind {
  none,
  androidVpn,
  macosSystemExtension,
  appleVpn,
  androidLocalNetwork,
}

enum PlatformPermissionState {
  notRequired,
  notDetermined,
  awaitingUserApproval,
  granted,
  denied,
  failed,
}

enum NativeVpnCommandState { success, waitingForPlatformPermission, failed }

enum AppleVpnRemovalResult { removed, restartRequired }

enum NativeLaunchAtLoginState {
  enabled,
  disabled,
  requiresApproval,
  unavailable,
  error,
}

class NativeLaunchAtLoginResult {
  NativeLaunchAtLoginResult({required this.state, this.message});

  final NativeLaunchAtLoginState state;
  final String? message;
}

class PlatformPermissionResult {
  PlatformPermissionResult({
    required this.kind,
    required this.state,
    this.message,
  });

  final PlatformPermissionKind kind;
  final PlatformPermissionState state;
  final String? message;
}

class NativeVpnCommandResult {
  NativeVpnCommandResult({
    required this.state,
    this.permission,
    this.message,
    this.status,
    this.sessionId,
    this.connectedAtMilliseconds,
  });

  final NativeVpnCommandState state;
  // Successful status reads and commands supply the confirmed native status.
  // Failures and permission-waiting results may omit it.
  final VpnStatus? status;
  final PlatformPermissionResult? permission;
  final String? message;
  // Identifies this live backend run, including starts that reuse a saved request.
  final String? sessionId;
  // Epoch milliseconds when the native VPN entered connected state, if reported.
  final int? connectedAtMilliseconds;
}

class AndroidAppInfo {
  AndroidAppInfo({required this.name, required this.packageName});

  final String name;
  final String packageName;
}

@FlutterApi()
abstract class BridgeFlutterApi {
  @asyncCallback
  void appleWidgetActionAvailable();

  @asyncCallback
  void vpnStatusChanged(VpnStatus status);

  @asyncCallback
  void openSettings();
}
