import 'dart:async';

import 'package:flutter/material.dart';

import 'adb_client.dart';
import 'netflix_theme.dart';

/// Temporary spike screen for the phone-to-TV ADB install feature.
///
/// NOT the final feature UI: it only proves the native ADB client
/// can connect to a real TV (including the first-connect allow
/// dialog) and run a shell command there. The TV IP is intentionally
/// NOT prefilled: the QR pairing code parses the TV IP from the
/// scanned code but never persists it anywhere, so there is no
/// last-paired IP to read back — the user types it in.
class TvInstallSpikeScreen extends StatefulWidget {
  const TvInstallSpikeScreen({super.key});

  @override
  State<TvInstallSpikeScreen> createState() => _TvInstallSpikeScreenState();
}

class _TvInstallSpikeScreenState extends State<TvInstallSpikeScreen> {
  final _ipController = TextEditingController();
  final _portController = TextEditingController(text: '5555');
  final _adb = AdbClient();
  final _log = <String>[];
  bool _busy = false;

  @override
  void dispose() {
    // Best-effort close so a test connection is not left hanging
    // when the screen goes away.
    unawaited(_adb.disconnect());
    _ipController.dispose();
    _portController.dispose();
    super.dispose();
  }

  void _addLog(String line) {
    if (!mounted) return;
    setState(() => _log.add(line));
  }

  Future<void> _runTest() async {
    final host = _ipController.text.trim();
    final port = int.tryParse(_portController.text.trim()) ?? 5555;
    if (host.isEmpty) {
      _addLog('خطأ: أدخل IP التلفزيون أولاً.');
      return;
    }
    setState(() => _busy = true);
    try {
      _addLog('جارٍ الاتصال بـ $host:$port ...');
      _addLog('(عند أول اتصال ستظهر رسالة تفويض على التلفزيون — اقبلها)');
      await _adb.connect(host: host, port: port);
      _addLog('تم الاتصال والمصادقة.');
      _addLog('جارٍ تنفيذ أمر الاختبار ...');
      final output = await _adb.shell(
        'getprop ro.product.model; getprop ro.product.cpu.abi',
      );
      _addLog('نتيجة الأمر:');
      _addLog(output.isEmpty ? '(لا يوجد إخراج)' : output);
      _addLog('تم بنجاح.');
    } on AdbError catch (e) {
      _addLog('خطأ: ${e.message}');
    } catch (e) {
      _addLog('خطأ غير متوقع: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NetColors.background,
      appBar: AppBar(
        backgroundColor: NetColors.background,
        title: const Text('اختبار ADB (تجريبي)'),
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _ipController,
              decoration: const InputDecoration(
                hintText: 'IP التلفزيون',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _portController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'المنفذ',
              ),
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _busy ? null : _runTest,
              child: Text(_busy ? 'جارٍ الاختبار...' : 'اتصال واختبار'),
            ),
            const SizedBox(height: 16),
            const Divider(),
            Expanded(
              child: SingleChildScrollView(
                child: SelectableText(
                  _log.join('\n'),
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
