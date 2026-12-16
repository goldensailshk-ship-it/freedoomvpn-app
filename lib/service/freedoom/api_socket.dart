import 'package:onexray/core/tools/platform.dart';
import 'package:path_provider/path_provider.dart';

/// Private Xray API socket of the VPN instance: `fv-api.sock` in the App's
/// files directory (Android `Context.filesDir`, shared by the VPN process
/// and the main process, closed to other apps). The VPN service deletes a
/// stale one before each start. Other platforms: not yet (`null`).
abstract final class FreedoomApiSocket {
  static const name = 'fv-api.sock';

  static Future<String?> path() async {
    if (!AppPlatform.isAndroid) return null;
    try {
      return '${(await getApplicationSupportDirectory()).path}/$name';
    } on Exception {
      return null;
    }
  }
}
