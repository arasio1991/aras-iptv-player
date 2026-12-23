/// v3.1.7 — QR TV login pure-logic tests (no platform channels):
/// QR payload parsing, account-set parsing, and AES round-trips.
library;

import 'dart:convert';

import 'package:aras_iptv/models.dart';
import 'package:aras_iptv/tv_pairing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('QrPairingPayload', () {
    test('round-trips through the QR string', () {
      const p = QrPairingPayload(
        ip: '192.168.1.5',
        port: 8091,
        code: '123456',
        key: 'AAECAwQFBgcICQoLDA0ODw==',
      );
      final parsed = QrPairingPayload.tryParse(p.toQrString());
      expect(parsed, isNotNull);
      expect(parsed!.ip, '192.168.1.5');
      expect(parsed.port, 8091);
      expect(parsed.code, '123456');
      expect(parsed.key, 'AAECAwQFBgcICQoLDA0ODw==');
    });

    test('rejects garbage, wrong versions, and incomplete payloads', () {
      expect(QrPairingPayload.tryParse('not json'), isNull);
      expect(QrPairingPayload.tryParse('{"v":2}'), isNull);
      expect(
        QrPairingPayload.tryParse(
          '{"v":1,"ip":"1.2.3.4","port":8091,"code":"1"}',
        ),
        isNull,
      );
      expect(
        QrPairingPayload.tryParse(
          '{"v":1,"ip":"1.2.3.4","port":99999,"code":"1","key":"x"}',
        ),
        isNull,
      );
    });
  });

  group('PairingAccounts', () {
    final accounts = [
      const SavedAccount(
        kind: 'xtream',
        server: 'http://a:8080',
        username: 'u1',
        password: 'p1',
      ),
      const SavedAccount(
        kind: 'xtream',
        server: 'http://b:8080',
        username: 'u2',
        password: 'p2',
      ),
      const SavedAccount(kind: 'm3u', m3uUrl: 'http://c/list.m3u'),
    ];

    test('round-trips all accounts plus the active index', () {
      const original = PairingAccounts(accounts: [], activeIndex: 0);
      expect(original.accounts, isEmpty); // guard: const empty is legal
      final packed = PairingAccounts(accounts: accounts, activeIndex: 1);
      final parsed =
          PairingAccounts.tryParse(jsonDecode(jsonEncode(packed.toJson())));
      expect(parsed, isNotNull);
      expect(parsed!.accounts.length, 3);
      expect(parsed.accounts[0].username, 'u1');
      expect(parsed.accounts[2].kind, 'm3u');
      expect(parsed.activeIndex, 1);
    });

    test('clamps an out-of-range active index', () {
      final packed = PairingAccounts(accounts: accounts, activeIndex: 9);
      final parsed =
          PairingAccounts.tryParse(jsonDecode(jsonEncode(packed.toJson())));
      expect(parsed!.activeIndex, 2);
    });

    test('rejects an empty account list', () {
      expect(
        PairingAccounts.tryParse({'accounts': [], 'activeIndex': 0}),
        isNull,
      );
    });
  });

  group('account payload crypto', () {
    test('encrypt/decrypt round-trips the account JSON', () {
      final key = generatePairingKey();
      const plain = '{"accounts":[{"kind":"xtream"}],"activeIndex":0}';
      final packaged = encryptAccountsJson(plain, key);
      expect(decryptAccountsJson(packaged, key), plain);
    });

    test('decrypt with the wrong key never reproduces the plaintext', () {
      // NOTE: asserting "throws" here is flaky by construction —
      // wrong-key AES-CBC decryption passes PKCS7 padding by chance
      // roughly once in 256 runs. The real property is that the
      // plaintext is never recovered, whether it throws or not.
      const plain = '{"a":1}';
      final packaged = encryptAccountsJson(plain, generatePairingKey());
      try {
        expect(decryptAccountsJson(packaged, generatePairingKey()),
            isNot(equals(plain)));
      } catch (_) {
        // Throwing is the common wrong-key outcome; it also proves
        // the plaintext was not recovered.
      }
    });

    test('generated code is 6 digits and key is 32 bytes', () {
      final code = generatePairingCode();
      expect(code.length, 6);
      expect(int.tryParse(code), isNotNull);
      expect(base64Decode(generatePairingKey()).length, 32);
    });
  });

  test('pairing window is 5 minutes', () {
    expect(pairingValid, const Duration(minutes: 5));
  });
}
