/// v3.1.4 — error-reason mapping tests (pure logic, no platform
/// channels): the Arabic text shown under failed queue rows.
library;

import 'package:aras_iptv/downloads.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('downloadErrorText', () {
    test('folder_permission maps to the re-pick message', () {
      expect(
        downloadErrorText('folder_permission'),
        'إذن المجلد مفقود — أعد اختيار المجلد',
      );
    });

    test('storage maps to the folder-or-space message', () {
      expect(
        downloadErrorText('storage'),
        'تعذر حفظ الملف — تحقق من المجلد أو المساحة',
      );
    });

    test('size_mismatch maps to the incomplete-size message', () {
      expect(downloadErrorText('size_mismatch'), 'حجم الملف غير مكتمل');
    });

    test('http codes map to the network message with the code', () {
      expect(downloadErrorText('http_404'), 'خطأ شبكة (404)');
      expect(downloadErrorText('http_500'), 'خطأ شبكة (500)');
    });

    test('generic error maps to the unknown message', () {
      expect(downloadErrorText('error'), 'خطأ غير معروف');
    });

    test('unknown codes pass through raw', () {
      expect(downloadErrorText('weird_code'), 'weird_code');
    });

    test('empty reason stays empty so no line renders', () {
      expect(downloadErrorText(''), '');
    });
  });
}
