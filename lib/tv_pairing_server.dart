/// v3.1.7 — the TV side of QR pairing: a tiny one-shot HTTP server.
///
/// Binds 0.0.0.0:[pairingPort] while the QR screen is visible and
/// accepts exactly one valid POST /pair: the one-time code must
/// match, the session must not be expired, and the payload must
/// decrypt with the QR secret and parse as [PairingAccounts].
/// Anything else gets 403/400 and the session stays unclaimed.
/// Call [stop] when the QR screen closes — the server must never
/// outlive it.
library;
import 'dart:convert';
import 'dart:io';

import 'models.dart';
import 'tv_pairing.dart';

typedef OnPaired = Future<void> Function(
    List<SavedAccount> accounts, int activeIndex);

class TvPairingServer {
  final String code;
  final String key;
  final DateTime expiresAt;
  final OnPaired onPaired;

  HttpServer? _server;
  bool _used = false;

  TvPairingServer({
    required this.code,
    required this.key,
    required this.expiresAt,
    required this.onPaired,
  });

  Future<int> start(int port) async {
    _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    _server!.listen(_handle);
    return _server!.port;
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      if (req.method != 'POST' || req.uri.path != '/pair') {
        req.response
          ..statusCode = 404
          ..close();
        return;
      }
      final body = await utf8.decoder.bind(req).join();
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        req.response
          ..statusCode = 400
          ..close();
        return;
      }
      if (_used ||
          DateTime.now().isAfter(expiresAt) ||
          decoded['code'] != code) {
        req.response
          ..statusCode = 403
          ..write(jsonEncode({'ok': false, 'error': 'bad_code'}))
          ..close();
        return;
      }
      final plain = decryptAccountsJson(decoded['payload'] as String, key);
      final parsed = PairingAccounts.tryParse(jsonDecode(plain) as Map);
      if (parsed == null) {
        req.response
          ..statusCode = 400
          ..write(jsonEncode({'ok': false, 'error': 'bad_payload'}))
          ..close();
        return;
      }
      _used = true;
      await onPaired(parsed.accounts, parsed.activeIndex);
      req.response
        ..statusCode = 200
        ..write(jsonEncode({'ok': true}))
        ..close();
    } catch (_) {
      try {
        req.response
          ..statusCode = 400
          ..write(jsonEncode({'ok': false}))
          ..close();
      } catch (_) {}
    }
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }
}

/// The device's LAN IPv4 address (TVs have no cellular, so the first
/// non-loopback IPv4 interface is the LAN one). Null when offline.
Future<String?> localIpv4() async {
  final interfaces = await NetworkInterface.list(
    includeLoopback: false,
    type: InternetAddressType.IPv4,
  );
  for (final iface in interfaces) {
    for (final addr in iface.addresses) {
      if (!addr.isLoopback) return addr.address;
    }
  }
  return null;
}
