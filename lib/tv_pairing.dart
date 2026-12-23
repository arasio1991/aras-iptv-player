/// v3.1.7 — QR TV login, pure logic (unit-tested, no platform code).
///
/// Flow: the TV shows a QR code carrying its LAN address plus a
/// one-time code and a random AES secret. The phone scans it, packs
/// ALL its saved accounts (plus which one is active) into one JSON,
/// AES-encrypts that JSON with the QR secret, and POSTs it to the
/// TV's pairing server. The TV decrypts, stores every account, and
/// opens the active one immediately. The code is single-use and
/// expires after [pairingValid]; the payload never travels in clear
/// text, even on the LAN.
library;
import 'dart:convert';
import 'dart:math';

import 'package:encrypt/encrypt.dart' as enc;

import 'models.dart';

/// How long a displayed QR code stays valid.
const pairingValid = Duration(minutes: 5);

/// Fixed port the TV pairing server listens on.
const pairingPort = 8091;

/// What the TV encodes in its QR code.
class QrPairingPayload {
  final String ip;
  final int port;
  final String code;
  final String key; // base64 AES-256 key

  const QrPairingPayload({
    required this.ip,
    required this.port,
    required this.code,
    required this.key,
  });

  Map<String, dynamic> toJson() =>
      {'v': 1, 'ip': ip, 'port': port, 'code': code, 'key': key};

  String toQrString() => jsonEncode(toJson());

  /// Returns null for anything that is not our v1 QR format — a
  /// random QR the camera happens to see must never start a send.
  static QrPairingPayload? tryParse(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      if (decoded['v'] != 1) return null;
      final ip = decoded['ip'];
      final port = decoded['port'];
      final code = decoded['code'];
      final key = decoded['key'];
      if (ip is! String || ip.isEmpty) return null;
      if (port is! int || port <= 0 || port > 65535) return null;
      if (code is! String || code.isEmpty) return null;
      if (key is! String || key.isEmpty) return null;
      return QrPairingPayload(ip: ip, port: port, code: code, key: key);
    } catch (_) {
      return null;
    }
  }
}

/// The account set the phone sends: every saved account, plus the
/// index of the one currently active on the phone (the TV opens
/// that one directly; the rest become switchable in TV Settings).
class PairingAccounts {
  final List<SavedAccount> accounts;
  final int activeIndex;

  const PairingAccounts({required this.accounts, required this.activeIndex});

  Map<String, dynamic> toJson() => {
        'accounts': accounts.map((a) => a.toJson()).toList(),
        'activeIndex': activeIndex,
      };

  static PairingAccounts? tryParse(Map decoded) {
    try {
      final rawList = decoded['accounts'];
      final rawActive = decoded['activeIndex'];
      if (rawList is! List || rawList.isEmpty) return null;
      final accounts = rawList
          .map((e) => SavedAccount.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final active = rawActive is int ? rawActive : 0;
      return PairingAccounts(
        accounts: accounts,
        activeIndex: active.clamp(0, accounts.length - 1),
      );
    } catch (_) {
      return null;
    }
  }
}

String generatePairingCode() {
  final rnd = Random.secure();
  return List.generate(6, (_) => rnd.nextInt(10)).join();
}

String generatePairingKey() {
  final rnd = Random.secure();
  final bytes = List<int>.generate(32, (_) => rnd.nextInt(256));
  return base64Encode(bytes);
}

/// Encrypts [plainJson] with AES-256-CBC and returns a JSON envelope
/// `{"iv": ..., "data": ...}` the TV can decrypt with the same key.
String encryptAccountsJson(String plainJson, String base64Key) {
  final key = enc.Key.fromBase64(base64Key);
  final iv = enc.IV.fromSecureRandom(16);
  final encrypter = enc.Encrypter(enc.AES(key));
  final encrypted = encrypter.encrypt(plainJson, iv: iv);
  return jsonEncode({'iv': iv.base64, 'data': encrypted.base64});
}

String decryptAccountsJson(String packaged, String base64Key) {
  final decoded = jsonDecode(packaged);
  if (decoded is! Map) throw const FormatException('bad envelope');
  final key = enc.Key.fromBase64(base64Key);
  final iv = enc.IV.fromBase64(decoded['iv'] as String);
  final encrypter = enc.Encrypter(enc.AES(key));
  return encrypter.decrypt64(decoded['data'] as String, iv: iv);
}
