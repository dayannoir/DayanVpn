import 'package:flutter/services.dart';

import 'core_api.dart';

/// Flutter-to-iOS bridge contract.
///
/// The native Runner and Packet Tunnel extension must implement `app/ios`.
/// This adapter deliberately reports missing native source or a failed core
/// instead of reporting a simulated successful connection.
class IosCore {
  IosCore(this.dataDirectory);

  static const _channel = MethodChannel('app/ios');
  static const _status = EventChannel('app/ios/status');

  final String dataDirectory;

  static Stream<String> get status =>
      _status.receiveBroadcastStream().map((event) => '$event');

  static Future<String> dataDir() async =>
      await _channel.invokeMethod<String>('dataDir') ?? '';

  static Future<void> setOn(bool on) async {
    try {
      await _channel.invokeMethod<void>('setOn', {'on': on});
    } on PlatformException catch (e) {
      if (e.code == 'vpn_denied') {
        throw const VpnNotAllowed();
      }
      throw CoreApiException(0, e.message ?? e.code);
    }
  }

  Future<CoreApi> connect() async {
    if (await _channel.invokeMethod<bool>('isRunning') != true) {
      final error = await _channel.invokeMethod<String>(
        'startCore',
        {'on': false},
      );
      if (error != null) {
        throw CoreUnavailable(CoreProblem.exited, error);
      }
      throw const CoreUnavailable(CoreProblem.starting);
    }
    final listen = await _channel.invokeMethod<String>('dashboardAddress');
    if (listen == null || listen.isEmpty) {
      throw const CoreUnavailable(CoreProblem.starting);
    }
    final api = CoreApi(await CoreLocator.locate(
      dataDirectory,
      listen: listen,
    ));
    try {
      await api.status();
      return api;
    } on Exception {
      api.close();
      rethrow;
    }
  }

  static Future<void> setTimeZone(String name, int offsetSeconds) =>
      _channel.invokeMethod<void>('setTimeZone', {
        'name': name,
        'offsetSeconds': offsetSeconds,
      });

  static Future<void> networkChanged(bool connected) =>
      _channel.invokeMethod<void>('networkChanged', {
        'connected': connected,
      });

  static Future<String?> tunConfig(int mtu) =>
      _channel.invokeMethod<String>('tunConfig', {'mtu': mtu});

  static Future<void> stopTun() =>
      _channel.invokeMethod<void>('stopTun');

  static Future<bool> openUrl(String url) async =>
      await _channel.invokeMethod<bool>('openUrl', {'url': url}) ?? false;
}
