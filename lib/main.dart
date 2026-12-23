import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:media_kit/media_kit.dart';

import 'models.dart';
import 'netflix_theme.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'storage.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  // v3.0.4: load settings BEFORE runApp so the saved theme accent
  // seeds accentNotifier (orange fallback if the load fails or the
  // key is absent — SettingsStore.load already returns defaults on
  // corrupt/missing data; the catch is belt-and-braces).
  // NOTE: HomeScreen._boot re-loads the same settings afterwards —
  // it must re-apply the SAME value via applyAccent in
  // _updateSettings, never reset the notifier to orange.
  try {
    final settings = await SettingsStore.load();
    applyAccent(settings.accentColor);
  } catch (_) {
    // Keep the orange default.
  }
  runApp(const ArasIptvApp());
}

class ArasIptvApp extends StatefulWidget {
  const ArasIptvApp({super.key});

  @override
  State<ArasIptvApp> createState() => _ArasIptvAppState();
}

class _ArasIptvAppState extends State<ArasIptvApp> {
  @override
  Widget build(BuildContext context) {
    // v3.0.4: rebuild MaterialApp whenever the accent changes so
    // the theme (seed + primary) follows the Settings picker.
    return ValueListenableBuilder<Color>(
      valueListenable: accentNotifier,
      builder: (context, accent, _) {
        return MaterialApp(
          title: 'Aras IPTV',
          // v3.1.12 — wraps every route: releases focus the moment
          // the on-screen keyboard fully hides (see below).
          builder: (context, child) => UnfocusOnKeyboardHide(child: child),
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          supportedLocales: const [Locale('ar')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          // v2.0: the whole app is dark (black + bright orange),
          // matching the browsing screens — login and settings are
          // dark too, no more light theme anywhere.
          theme: ThemeData(
            fontFamily: 'Cairo',
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: accent,
              brightness: Brightness.dark,
            ).copyWith(primary: accent),
            brightness: Brightness.dark,
            scaffoldBackgroundColor: const Color(0xFF0A0A0A),
            appBarTheme: const AppBarTheme(
              backgroundColor: Color(0xFF0A0A0A),
              foregroundColor: Colors.white,
              elevation: 0,
              surfaceTintColor: Colors.transparent,
            ),
          ),
          home: const StartupGate(),
        );
      },
    );
  }
}

/// If the user chose "remember me", go straight to the channel list.
class StartupGate extends StatefulWidget {
  const StartupGate({super.key});

  @override
  State<StartupGate> createState() => _StartupGateState();
}

class _StartupGateState extends State<StartupGate> {
  PlaylistSource? _account;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    CredStorage.loadActive().then((account) {
      if (mounted) {
        setState(() {
          _account = account;
          _done = true;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_done) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_account != null) {
      return HomeScreen(account: _account!);
    }
    return const LoginScreen();
  }
}

/// v3.1.12 — TV fix, applied to every text field in the app.
///
/// On Android TV, dismissing the on-screen keyboard with Back does
/// NOT release the field's focus: the input connection stays alive,
/// so D-pad keys stop moving focus and pressing the field again
/// does not reopen the keyboard — the field looks stuck on the
/// server address (and the same trap hits search and every other
/// text field). Releasing focus the moment the keyboard fully
/// hides restores normal navigation, and the next press on the
/// field is a fresh focus gain, so the keyboard reopens.
class UnfocusOnKeyboardHide extends StatefulWidget {
  final Widget? child;

  const UnfocusOnKeyboardHide({super.key, required this.child});

  @override
  State<UnfocusOnKeyboardHide> createState() =>
      _UnfocusOnKeyboardHideState();
}

class _UnfocusOnKeyboardHideState extends State<UnfocusOnKeyboardHide>
    with WidgetsBindingObserver {
  bool _wasOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    // MediaQuery is only updated after this frame, so check then.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final open = MediaQuery.viewInsetsOf(context).bottom > 0;
      if (_wasOpen && !open) {
        // v3.1.13 — DO NOT unfocus at once. When focus moves
        // field-to-field via the keyboard's Next key, the IME
        // restarts input and the keyboard blinks off for a frame
        // or two: unfocusing here used to steal the new field's
        // focus and strand the user after one field (v3.1.12 bug
        // on the TV login screen). Wait 400ms and only release
        // focus if the keyboard is STILL hidden and the SAME
        // field still holds focus — i.e. the user really pressed
        // Back and the field is stuck. A Next move, a tap on
        // another field, or the keyboard reopening all skip it.
        final stuck = FocusManager.instance.primaryFocus;
        Future.delayed(const Duration(milliseconds: 400), () {
          if (!mounted) return;
          final stillHidden =
              MediaQuery.viewInsetsOf(context).bottom <= 0;
          final focus = FocusManager.instance.primaryFocus;
          if (stillHidden && focus != null && focus == stuck) {
            focus.unfocus();
          }
        });
      }
      _wasOpen = open;
    });
  }

  @override
  Widget build(BuildContext context) =>
      widget.child ?? const SizedBox.shrink();
}
