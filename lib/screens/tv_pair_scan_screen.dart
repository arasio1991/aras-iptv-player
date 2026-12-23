/// v3.1.9 — phone side of QR TV login (Settings → تسجيل دخول TV).
///
/// Opens the camera, scans the TV's QR code, and POSTs ALL saved
/// accounts (AES-encrypted with the QR secret) to the TV's pairing
/// server. The TV opens the phone's active account directly.
///
/// Scanner switched from mobile_scanner to flutter_zxing in v3.1.9:
/// the old stack failed deterministically on this device with a
/// native NPE during start (genericError, retry-proof — v3.1.8
/// diagnostics). ZXing decodes from the camera stream directly —
/// no CameraX, no ML Kit — so that whole failure class is gone.
///
/// Pairing needs the phone and the TV on the same Wi-Fi with the
/// phone's VPN off — when the TV is unreachable, the error says
/// exactly that instead of a generic failure.
library;
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_zxing/flutter_zxing.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';

import '../netflix_theme.dart';
import '../storage.dart';
import '../tv_pairing.dart';

/// v3.1.9 — pure helper: the nudge shown when a scanned code is not
/// our TV pairing QR. Null means "no nudge" (empty scan, or a valid
/// pairing QR that proceeds to sending). Unit-tested.
String? tvPairScanNudge(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  if (QrPairingPayload.tryParse(raw) != null) return null;
  return 'هاد مو رمز تلفزيون Aras — وجّه الكاميرا لرمز التلفزيون';
}

class TvPairScanScreen extends StatefulWidget {
  const TvPairScanScreen({super.key});

  @override
  State<TvPairScanScreen> createState() => _TvPairScanScreenState();
}

class _TvPairScanScreenState extends State<TvPairScanScreen> {
  String _status = 'checking'; // checking | denied | scanning | sending | done
  String? _error;
  String? _info;
  int _scannerKey = 0;

  @override
  void initState() {
    super.initState();
    _requestCamera();
  }

  Future<void> _requestCamera() async {
    final result = await Permission.camera.request();
    if (!mounted) return;
    if (result.isGranted) {
      setState(() => _status = 'scanning');
    } else {
      setState(() => _status = 'denied');
    }
  }

  void _onScan(Code code) {
    if (_status != 'scanning') return;
    final raw = code.text;
    final nudge = tvPairScanNudge(raw);
    if (nudge != null) {
      // Not our QR — keep scanning, just nudge the user.
      setState(() => _info = nudge);
      return;
    }
    if (raw == null || raw.isEmpty) return;
    final payload = QrPairingPayload.tryParse(raw);
    if (payload == null) return;
    // No controller to stop: the _status guard below ignores any
    // further scans while sending, and the widget keeps running so
    // a failed send resumes scanning automatically.
    _send(payload);
  }

  Future<void> _send(QrPairingPayload payload) async {
    setState(() {
      _status = 'sending';
      _error = null;
      _info = null;
    });
    try {
      final accounts = await CredStorage.loadAll();
      final activeIndex = await CredStorage.activeIndex();
      if (accounts.isEmpty) {
        throw StateError('no_accounts');
      }
      final plain = jsonEncode(
        PairingAccounts(accounts: accounts, activeIndex: activeIndex).toJson(),
      );
      final encrypted = encryptAccountsJson(plain, payload.key);
      final res = await http
          .post(
            Uri.parse('http://${payload.ip}:${payload.port}/pair'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'code': payload.code, 'payload': encrypted}),
          )
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) throw StateError('http_${res.statusCode}');
      if (!mounted) return;
      setState(() => _status = 'done');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _status = 'scanning';
        _error = e.toString().contains('no_accounts')
            ? 'ما في حسابات محفوظة على الموبايل'
            : 'ما وصلت للتلفزيون — تأكد أن الهاتف والتلفزيون على نفس الـWi-Fi وVPN مطفي على الموبايل';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NetColors.background,
      appBar: AppBar(
        title: const Text('تسجيل دخول TV'),
        backgroundColor: NetColors.background,
      ),
      body: SafeArea(
        child: switch (_status) {
          'checking' => Center(
              child: CircularProgressIndicator(color: NetColors.accent)),
          'denied' => Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.no_photography_rounded,
                        size: 64, color: Color(0xFF9E9E9E)),
                    const SizedBox(height: 16),
                    const Text('المسح بحاجة لإذن الكاميرا',
                        style: TextStyle(color: NetColors.text, fontSize: 17)),
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: openAppSettings,
                      style: FilledButton.styleFrom(
                          backgroundColor: NetColors.accent,
                          foregroundColor: NetColors.onAccent),
                      child: const Text('فتح إعدادات التطبيق'),
                    ),
                    const SizedBox(height: 12),
                    TextButton(
                      onPressed: _requestCamera,
                      child: const Text('إعادة المحاولة'),
                    ),
                  ],
                ),
              ),
            ),
          'done' => Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.check_circle_rounded,
                        size: 72, color: Colors.greenAccent),
                    const SizedBox(height: 16),
                    const Text('تم إرسال حساباتك للتلفزيون',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white, fontSize: 19)),
                    const SizedBox(height: 8),
                    const Text(
                        'الحساب النشط رح يفتح مباشرة على التلفزيون، وباقي الحسابات بتبدّل بينهم من إعدادات التلفزيون',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white70)),
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: () => Navigator.of(context).pop(),
                      style: FilledButton.styleFrom(
                          backgroundColor: NetColors.accent,
                          foregroundColor: NetColors.onAccent),
                      child: const Text('تم'),
                    ),
                  ],
                ),
              ),
            ),
          _ => Stack(
              children: [
                ReaderWidget(
                  key: ValueKey(_scannerKey),
                  codeFormat: Format.qrCode,
                  lensDirection: CameraLensDirection.back,
                  showScannerOverlay: true,
                  showFlashlight: false,
                  showToggleCamera: false,
                  showGallery: false,
                  onScan: _onScan,
                  onScanFailure: (code) {
                    // Decode-level failure (not a camera failure) —
                    // keep scanning, just note it.
                    if (_status == 'scanning' && mounted) {
                      setState(() => _info = 'ما قدرت أقرا الرمز — ثبّت الكاميرا على الـQR');
                    }
                  },
                ),
                if (_status == 'sending')
                  Container(
                    color: Colors.black54,
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(color: NetColors.accent),
                          const SizedBox(height: 16),
                          const Text('عم أبعت الحسابات للتلفزيون...',
                              style: TextStyle(color: Colors.white)),
                        ],
                      ),
                    ),
                  ),
                Positioned(
                  left: 24,
                  right: 24,
                  bottom: 32,
                  child: Column(
                    children: [
                      if (_info != null)
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.black87,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(_info!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white)),
                        ),
                      if (_error != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.red.shade900,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(_error!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white)),
                        ),
                      ],
                      const SizedBox(height: 12),
                      const Text(
                        'وجّه الكاميرا لرمز الـQR على شاشة التلفزيون',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white, fontSize: 16),
                      ),
                      TextButton(
                        onPressed: () =>
                            setState(() => _scannerKey++),
                        child: const Text('إعادة فتح الكاميرا'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
        },
      ),
    );
  }
}
