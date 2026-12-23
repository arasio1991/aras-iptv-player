/// v3.1.9 — the scan-screen nudge helper: a scanned code that is
/// not our TV pairing QR nudges the user; anything else (empty
/// scan, or a valid pairing QR) produces no nudge.
library;

import 'package:aras_iptv/screens/tv_pair_scan_screen.dart';
import 'package:aras_iptv/tv_pairing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a foreign code nudges, a valid pairing QR does not', () {
    expect(tvPairScanNudge('hello world'), contains('مو رمز تلفزيون'));
    expect(tvPairScanNudge(''), isNull);
    expect(tvPairScanNudge(null), isNull);
  });

  test('a real pairing payload produces no nudge', () {
    final payload = QrPairingPayload(
      ip: '192.168.1.10',
      port: 8091,
      code: '123456',
      key: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
    );
    expect(tvPairScanNudge(payload.toQrString()), isNull);
  });
}
