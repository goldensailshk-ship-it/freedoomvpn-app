import 'package:onexray/core/tools/platform.dart';
import 'package:onexray/service/freedoom/services.dart';
import 'package:onexray/service/freedoom/store.dart';
import 'package:permission_handler/permission_handler.dart';

/// The location permission for «Автовыбор» (owner, 27.12.2026, notes п. 44):
/// only the zone of the mobile cell (TAC / LAC) is read — no coordinates.
/// Asked once, with the App's own words before Android's window.
class FreedoomLocationService {
  FreedoomLocationService({FreedoomStore? store}) : _storeOverride = store;

  static final instance = FreedoomLocationService();
  static const askedKey = 'location_asked';

  final FreedoomStore? _storeOverride;
  FreedoomStore get _store => _storeOverride ?? FreedoomServices.instance.store;

  bool get supported => AppPlatform.isAndroid;

  /// `always`: also when the App is in the background.
  Future<({bool inUse, bool always})> status() async {
    if (!supported) return (inUse: false, always: false);
    try {
      final inUse = await Permission.locationWhenInUse.isGranted;
      final always = inUse && await Permission.locationAlways.isGranted;
      return (inUse: inUse, always: always);
    } on Object {
      return (inUse: false, always: false);
    }
  }

  /// Not asked yet (the App's window shows once).
  Future<bool> needsAsk() async {
    if (!supported) return false;
    try {
      if ((await status()).always) return false;
      return await _store.read(askedKey) == null;
    } on Object {
      return false;
    }
  }

  Future<void> asked() async {
    try {
      await _store.write(askedKey, '1');
    } on Object {
      // Asked once more later.
    }
  }

  /// Android's window; `true` when allowed (at least while in use).
  Future<bool> requestInUse() async {
    try {
      return (await Permission.locationWhenInUse.request()).isGranted;
    } on Object {
      return false;
    }
  }

  /// «Разрешить всегда»: Android opens its settings for it.
  Future<bool> requestAlways() async {
    try {
      return (await Permission.locationAlways.request()).isGranted;
    } on Object {
      return false;
    }
  }
}
