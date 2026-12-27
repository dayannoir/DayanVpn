import 'dart:io';

import 'android_core.dart';
import 'core_api.dart';
import 'ios_core.dart';

/// The part of the mobile shell that starts and controls the shared Go core.
///
/// Android keeps its existing foreground-service implementation. iOS uses
/// the `app/ios` native Network Extension channel documented in
/// IOS_INTEGRATION.md. No iOS connection result is simulated here.
abstract interface class MobileVpnPlatform {
  Future<String> dataDir();
  Future<CoreApi> connect();
  Future<void> setOn(bool on);
  Stream<String> get status;

  factory MobileVpnPlatform() {
    if (Platform.isAndroid) return AndroidMobileVpnPlatform();
    if (Platform.isIOS) return IosMobileVpnPlatform();
    throw UnsupportedError('Mobile VPN platform is available on Android and iOS');
  }
}

class AndroidMobileVpnPlatform implements MobileVpnPlatform {
  AndroidMobileVpnPlatform();

  String? _dataDir;

  @override
  Future<String> dataDir() async =>
      _dataDir ??= await AndroidCore.dataDir();

  @override
  Future<CoreApi> connect() async =>
      AndroidCore(await dataDir()).connect();

  @override
  Future<void> setOn(bool on) => AndroidCore.setOn(on);

  @override
  Stream<String> get status => const Stream<String>.empty();
}

class IosMobileVpnPlatform implements MobileVpnPlatform {
  IosMobileVpnPlatform();

  String? _dataDir;

  @override
  Future<String> dataDir() async =>
      _dataDir ??= await IosCore.dataDir();

  @override
  Future<CoreApi> connect() async =>
      IosCore(await dataDir()).connect();

  @override
  Future<void> setOn(bool on) => IosCore.setOn(on);

  @override
  Stream<String> get status => IosCore.status;
}
