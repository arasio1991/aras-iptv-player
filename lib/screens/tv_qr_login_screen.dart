/// v3.1.7 — TV login via QR: the TV shows a pairing QR code, the
/// phone (Settings → تسجيل دخول TV) scans it and sends ALL saved
/// accounts; the TV stores them and opens the phone's active
/// account directly. The rest become switchable in TV Settings.
///
/// The pairing server lives only while this screen is visible, the
/// code is single-use and expires after [pairingValid], and the
/// payload is AES-encrypted with the secret inside the QR itself.
library;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models.dart';
import '../netflix_theme.dart';
import '../storage.dart';
import '../tv_pairing.dart';
import '../tv_pairing_server.dart';
import 'home_screen.dart';

class TvQrLoginScreen extends StatefulWidget {
  const TvQrLoginScreen({super.key});

  @override
  State<TvQrLoginScreen> createState() => _TvQrLoginScreenState();
}

class _TvQrLoginScreenState extends State<TvQrLoginScreen> {
  TvPairingServer? _server;
  String? _code;
  String? _key;
  String? _ip;
  DateTime? _expiresAt;
  Timer? _ticker;
  int _remaining = 0;
  String _status = 'loading'; // loading | ready | expired | paired | error
  String? _error;
  bool _navigating = false;

  @override
  void initState() {
    super.initState();
    _startSession();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _server?.stop();
    super.dispose();
  }

  Future<void> _startSession() async {
    await _server?.stop();
    _ticker?.cancel();
    setState(() {
      _status = 'loading';
      _error = null;
    });
    final ip = await localIpv4();
    if (!mounted) return;
    if (ip == null) {
      setState(() {
        _status = 'error';
        _error = 'ما لقيت عنوان شبكة — تأكد أن التلفزيون متصل بالـWi-Fi';
      });
      return;
    }
    final code = generatePairingCode();
    final key = generatePairingKey();
    final expiresAt = DateTime.now().add(pairingValid);
    final server = TvPairingServer(
      code: code,
      key: key,
      expiresAt: expiresAt,
      onPaired: _onPaired,
    );
    try {
      await server.start(pairingPort);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _status = 'error';
        _error = 'تعذّر بدء الربط على التلفزيون — جرّب مرة تانية';
      });
      return;
    }
    if (!mounted) {
      await server.stop();
      return;
    }
    setState(() {
      _server = server;
      _code = code;
      _key = key;
      _ip = ip;
      _expiresAt = expiresAt;
      _remaining = pairingValid.inSeconds;
      _status = 'ready';
    });
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final left = _expiresAt!.difference(DateTime.now()).inSeconds;
      if (left <= 0) {
        _ticker?.cancel();
        _server?.stop();
        setState(() => _status = 'expired');
      } else {
        setState(() => _remaining = left);
      }
    });
  }

  Future<void> _onPaired(List<SavedAccount> accounts, int activeIndex) async {
    if (_navigating) return;
    _navigating = true;
    await CredStorage.replaceAll(accounts, activeIndex);
    if (!mounted) return;
    setState(() => _status = 'paired');
    await _server?.stop();
    if (!mounted) return;
    final active = await CredStorage.loadActive();
    if (!mounted) return;
    if (active == null) {
      setState(() {
        _status = 'error';
        _error = 'وصلت الحسابات بس ما قدرت أفتح الحساب النشط';
      });
      return;
    }
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => HomeScreen(account: active)),
    );
  }

  String get _qrString => QrPairingPayload(
        ip: _ip!,
        port: pairingPort,
        code: _code!,
        key: _key!,
      ).toQrString();

  String get _countdown {
    final m = (_remaining ~/ 60).toString().padLeft(2, '0');
    final s = (_remaining % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NetColors.background,
      appBar: AppBar(
        title: const Text('تسجيل عبر الهاتف'),
        backgroundColor: NetColors.background,
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_status == 'loading') ...[
                  CircularProgressIndicator(color: NetColors.accent),
                  const SizedBox(height: 20),
                  const Text('عم جهّز رمز الربط...',
                      style: TextStyle(color: NetColors.text, fontSize: 17)),
                ] else if (_status == 'error') ...[
                  const Icon(Icons.error_outline_rounded,
                      size: 64, color: Colors.redAccent),
                  const SizedBox(height: 16),
                  Text(_error ?? 'صار خطأ',
                      textAlign: TextAlign.center,
                      style:
                          const TextStyle(color: NetColors.text, fontSize: 17)),
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _startSession,
                    style: FilledButton.styleFrom(
                        backgroundColor: NetColors.accent,
                        foregroundColor: NetColors.onAccent),
                    child: const Text('إعادة المحاولة'),
                  ),
                ] else if (_status == 'expired') ...[
                  const Icon(Icons.qr_code_2_rounded,
                      size: 64, color: NetColors.subtext),
                  const SizedBox(height: 16),
                  const Text('انتهت صلاحية الرمز',
                      style: TextStyle(color: NetColors.text, fontSize: 19)),
                  const SizedBox(height: 8),
                  const Text('ولّد رمز جديد وامسحو من الموبايل',
                      style: TextStyle(color: NetColors.subtext)),
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _startSession,
                    style: FilledButton.styleFrom(
                        backgroundColor: NetColors.accent,
                        foregroundColor: NetColors.onAccent),
                    child: const Text('توليد رمز جديد'),
                  ),
                ] else if (_status == 'paired') ...[
                  const Icon(Icons.check_circle_rounded,
                      size: 64, color: Colors.greenAccent),
                  const SizedBox(height: 16),
                  const Text('تم! عم أفتح حسابك...',
                      style: TextStyle(color: Colors.white, fontSize: 19)),
                ] else ...[
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: QrImageView(
                      data: _qrString,
                      version: QrVersions.auto,
                      size: 280,
                      backgroundColor: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 24),
                  const Text(
                    'على الموبايل: الإعدادات ← تسجيل دخول TV ← امسح الرمز',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: NetColors.text, fontSize: 17),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'بينتقلوا كل حساباتك، وبيفتح مباشرة الحساب النشط على الموبايل — وبعدين بتبدّل بينهم من إعدادات التلفزيون',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: NetColors.subtext),
                  ),
                  const SizedBox(height: 16),
                  Text('الرمز بينتهي بعد $_countdown',
                      style: const TextStyle(color: NetColors.subtext)),
                  const SizedBox(height: 24),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('إلغاء'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
