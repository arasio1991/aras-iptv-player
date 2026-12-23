import 'package:flutter/services.dart';

/// Minimal Dart wrapper over the native ADB-over-Wi-Fi client
/// (spike for the phone-to-TV install feature).
///
/// The native side (AdbClient.kt, channel `aras.adb`) implements the
/// ADB protocol over a TCP socket — no external adb binary is
/// involved, because none exists on a phone. All calls run on a
/// native worker thread; errors arrive as [AdbError] carrying the
/// native exception class + message, never as silent nulls.
class AdbClient {
  static const _channel = MethodChannel('aras.adb');

  /// Connects to the TV's ADB daemon and completes authentication.
  /// On first connect the TV shows its key-allow dialog; the caller
  /// must give the user time to accept it (the native side allows
  /// 60s for the connect step for exactly this reason).
  Future<void> connect({required String host, int port = 5555}) async {
    try {
      await _channel.invokeMethod<void>(
        'connect',
        <String, dynamic>{'host': host, 'port': port},
      );
    } on PlatformException catch (e) {
      throw AdbError(e.message ?? e.code);
    }
  }

  /// Runs a shell command on the connected TV and returns its
  /// combined output, up to the server closing the stream.
  Future<String> shell(String command) async {
    try {
      final result = await _channel.invokeMethod<String>(
        'shell',
        <String, dynamic>{'command': command},
      );
      return result ?? '';
    } on PlatformException catch (e) {
      throw AdbError(e.message ?? e.code);
    }
  }

  /// Closes the connection, if any. Safe to call when disconnected.
  Future<void> disconnect() async {
    try {
      await _channel.invokeMethod<void>('disconnect');
    } on PlatformException catch (e) {
      throw AdbError(e.message ?? e.code);
    }
  }
}

/// Typed ADB failure carrying the native error text.
class AdbError implements Exception {
  AdbError(this.message);

  final String message;

  @override
  String toString() => 'AdbError: $message';
}
