import 'package:aras_iptv/screens/home_screen.dart';
import 'package:flutter_test/flutter_test.dart';

/// v3.0.1 UI fixes 2 + 5 tests — pure decision logic, local only.
///
/// Fix 2 extracts the "which Xtream sync banner shows above the
/// bottom nav" decision into [xtreamBannerKind]; these tests cover
/// every branch. The shell placement itself (banner directly above
/// [_bottomNav], inside the same AnimatedSlide + AnimatedOpacity)
/// and the shell Scaffold's `resizeToAvoidBottomInset: false`
/// (fix 5) are not widget-tested here: pumping HomeScreen needs a
/// real DbLibrary + database + account, which is far heavier than
/// the one-line properties they verify — they are verified by
/// inspection of home_screen.dart instead.
void main() {
  group('xtreamBannerKind (v3.0.1 fix 2)', () {
    test('M3U account never shows a banner, even while syncing', () {
      expect(
        xtreamBannerKind(
          isXtream: false,
          syncing: true,
          hasFailedLists: true,
          authFailed: true,
        ),
        XtreamBannerKind.none,
      );
    });

    test('M3U account never shows a banner, even with failed lists', () {
      expect(
        xtreamBannerKind(
          isXtream: false,
          syncing: false,
          hasFailedLists: true,
          authFailed: false,
        ),
        XtreamBannerKind.none,
      );
    });

    test('Xtream idle with no failed lists shows nothing', () {
      expect(
        xtreamBannerKind(
          isXtream: true,
          syncing: false,
          hasFailedLists: false,
          authFailed: false,
        ),
        XtreamBannerKind.none,
      );
    });

    test('Xtream syncing shows the progress banner', () {
      expect(
        xtreamBannerKind(
          isXtream: true,
          syncing: true,
          hasFailedLists: false,
          authFailed: false,
        ),
        XtreamBannerKind.progress,
      );
    });

    test('syncing wins over failed lists (progress, not failed)', () {
      expect(
        xtreamBannerKind(
          isXtream: true,
          syncing: true,
          hasFailedLists: true,
          authFailed: true,
        ),
        XtreamBannerKind.progress,
      );
    });

    test('failed lists without bad credentials show the failed banner', () {
      expect(
        xtreamBannerKind(
          isXtream: true,
          syncing: false,
          hasFailedLists: true,
          authFailed: false,
        ),
        XtreamBannerKind.failed,
      );
    });

    test('failed lists with bad credentials show the re-login variant', () {
      expect(
        xtreamBannerKind(
          isXtream: true,
          syncing: false,
          hasFailedLists: true,
          authFailed: true,
        ),
        XtreamBannerKind.credentials,
      );
    });

    test('bad credentials alone (no failed lists) show nothing', () {
      expect(
        xtreamBannerKind(
          isXtream: true,
          syncing: false,
          hasFailedLists: false,
          authFailed: true,
        ),
        XtreamBannerKind.none,
      );
    });
  });
}
