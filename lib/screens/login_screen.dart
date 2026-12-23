import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../netflix_theme.dart';
import '../storage.dart';
import '../tv_detect.dart';
import '../widgets/v3_widgets.dart';
import '../xtream_service.dart';
import 'home_screen.dart';
import 'tv_qr_login_screen.dart';

/// Login screen: Xtream Codes login, M3U playlist URL login, and an
/// Xtream ←→ M3U link converter (pure string building, no server call).
///
/// In [addMode] (opened from Settings → add account) the screen has a
/// back button and, on success, replaces the home screen with the new
/// account instead of the normal startup flow.
class LoginScreen extends StatefulWidget {
  final bool addMode;

  const LoginScreen({super.key, this.addMode = false});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  // Xtream mode.
  final _serverCtrl = TextEditingController(text: 'http://');
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();

  // M3U mode.
  final _m3uCtrl = TextEditingController(text: 'http://');

  // Converter.
  final _convServerCtrl = TextEditingController(text: 'http://');
  final _convUserCtrl = TextEditingController();
  final _convPassCtrl = TextEditingController();

  // v3.1.12 — TV: explicit focus nodes so the keyboard gets a
  // Next/Done action and focus moves field by field, plus a key
  // per field so the focused field can be scrolled above the
  // on-screen keyboard (which otherwise covers it).
  final _serverNode = FocusNode();
  final _userNode = FocusNode();
  final _passNode = FocusNode();
  final _m3uNode = FocusNode();
  final _convServerNode = FocusNode();
  final _convUserNode = FocusNode();
  final _convPassNode = FocusNode();
  // v3.1.13 — TV: the QR login button, focused first on TV open.
  final _qrNode = FocusNode();
  final _serverKey = GlobalKey();
  final _userKey = GlobalKey();
  final _passKey = GlobalKey();
  final _m3uKey = GlobalKey();
  final _convServerKey = GlobalKey();
  final _convUserKey = GlobalKey();
  final _convPassKey = GlobalKey();

  String _mode = 'xtream'; // 'xtream' | 'm3u'
  bool _remember = true;
  bool _obscure = true;
  bool _busy = false;
  String? _error;
  String? _m3uLink;
  String? _epgLink;
  // v3.1.7 — TV only: offer QR login instead of the on-screen keyboard.
  bool _isTv = false;

  @override
  void initState() {
    super.initState();
    TvDetect.isTelevision().then((v) {
      if (!mounted) return;
      setState(() => _isTv = v);
      // v3.1.13 — TV: land focus on the QR button (first in the
      // layout), so OK opens phone login at once and Down walks
      // into the manual form. Without a focused node the remote's
      // D-pad does nothing on first open.
      if (v && !widget.addMode) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _qrNode.requestFocus();
        });
      }
    });
    // v3.1.12 — keep the focused field visible above the keyboard.
    _bindScroll(_serverNode, _serverKey);
    _bindScroll(_userNode, _userKey);
    _bindScroll(_passNode, _passKey);
    _bindScroll(_m3uNode, _m3uKey);
    _bindScroll(_convServerNode, _convServerKey);
    _bindScroll(_convUserNode, _convUserKey);
    _bindScroll(_convPassNode, _convPassKey);
  }

  /// Scrolls the just-focused field near the top of the viewport so
  /// the on-screen keyboard (which overlays the lower half of this
  /// screen instead of resizing it) can never cover what is being
  /// typed.
  void _bindScroll(FocusNode node, GlobalKey key) {
    node.addListener(() {
      if (!node.hasFocus) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !node.hasFocus) return;
        final ctx = key.currentContext;
        if (ctx == null) return;
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.1,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      });
    });
  }

  @override
  void dispose() {
    _serverCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _m3uCtrl.dispose();
    _convServerCtrl.dispose();
    _convUserCtrl.dispose();
    _convPassCtrl.dispose();
    _serverNode.dispose();
    _userNode.dispose();
    _passNode.dispose();
    _m3uNode.dispose();
    _convServerNode.dispose();
    _convUserNode.dispose();
    _convPassNode.dispose();
    _qrNode.dispose();
    super.dispose();
  }

  Future<void> _loginXtream() async {
    final server = _serverCtrl.text.trim().replaceAll(RegExp(r'/+$'), '');
    final user = _userCtrl.text.trim();
    final pass = _passCtrl.text.trim();
    if (server.isEmpty || server == 'http://' || server == 'https://') {
      setState(() => _error = 'اكتب رابط السيرفر');
      return;
    }
    if (user.isEmpty || pass.isEmpty) {
      setState(() => _error = 'اكتب اسم المستخدم وكلمة السر');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final account =
        XtreamAccount(server: server, username: user, password: pass);
    final result = await XtreamService().validate(account);
    if (!mounted) return;
    if (!result.ok) {
      setState(() {
        _busy = false;
        _error = result.error ?? 'فشل تسجيل الدخول';
      });
      return;
    }
    if (_remember) {
      await CredStorage.saveAccount(SavedAccount.xtream(account));
    }
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => HomeScreen(account: account)),
    );
  }

  Future<void> _loginM3u() async {
    final url = _m3uCtrl.text.trim();
    if (url.isEmpty || url == 'http://' || url == 'https://') {
      setState(() => _error = 'اكتب رابط قائمة M3U');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final account = M3uAccount(url: url);
    try {
      // A real download+parse: a bad link must fail here, not on the
      // home screen. The loaded list is cached for the home screen.
      await XtreamService().fetchPlaylist(account, forceRefresh: true);
    } on ServerBusyException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
      return;
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'تعذّر تحميل قائمة M3U — تحقق من الرابط والإنترنت';
      });
      return;
    }
    if (_remember) {
      await CredStorage.saveAccount(SavedAccount.m3u(url));
    }
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => HomeScreen(account: account)),
    );
  }

  void _generateLinks() {
    final server =
        _convServerCtrl.text.trim().replaceAll(RegExp(r'/+$'), '');
    final user = _convUserCtrl.text.trim();
    final pass = _convPassCtrl.text.trim();
    if (server.isEmpty ||
        server == 'http://' ||
        server == 'https://' ||
        user.isEmpty ||
        pass.isEmpty) {
      setState(() {
        _m3uLink = null;
        _epgLink = null;
        _error = 'اكتب رابط السيرفر واسم المستخدم وكلمة السر لتوليد الروابط';
      });
      return;
    }
    setState(() {
      _error = null;
      _m3uLink = buildM3uLink(server: server, username: user, password: pass);
      _epgLink = buildEpgLink(server: server, username: user, password: pass);
    });
  }

  Future<void> _copyLink(String link) async {
    await Clipboard.setData(ClipboardData(text: link));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('تم النسخ')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      // v3.0.2 (fix 5 everywhere) — same as the shell: the keyboard
      // overlays the body instead of resizing it, so the login form
      // does not re-layout mid-animation; the
      // V3KeyboardBottomSpacer at the end of the form (below)
      // absorbs the keyboard instead (v3.0.3 item 1).
      resizeToAvoidBottomInset: false,
      appBar: widget.addMode
          ? AppBar(title: const Text('إضافة حساب جديد'))
          : null,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 32, 24, 32),
          child: Focus(
            // v3.1.13 — TV: deterministic D-pad navigation. When the
            // on-screen keyboard is open the remote drives the
            // keyboard itself; when it is closed, Up/Down here move
            // focus field by field instead of depending on the
            // keyboard's Next key alone.
            onKeyEvent: (node, event) {
              if (event is KeyDownEvent) {
                if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                  FocusManager.instance.primaryFocus?.nextFocus();
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
                  FocusManager.instance.primaryFocus?.previousFocus();
                  return KeyEventResult.handled;
                }
              }
              return KeyEventResult.ignored;
            },
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
              const SizedBox(height: 8),
              Center(
                child: Container(
                  width: 96,
                  height: 96,
                  decoration: BoxDecoration(
                    // v2.0: bright orange logo, matching the dark theme.
                    gradient: LinearGradient(
                      colors: [NetColors.accentLight, NetColors.accent],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(28),
                    boxShadow: [
                      BoxShadow(
                        color: NetColors.accent.withValues(alpha: 0.35),
                        blurRadius: 24,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.live_tv_rounded,
                    size: 48,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Text(
                'Aras IPTV',
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: NetColors.text,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _mode == 'xtream'
                    ? 'سجّل دخول بحساب Xtream تبعك'
                    : 'سجّل دخول برابط قائمة M3U',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: NetColors.subtext,
                ),
              ),
              const SizedBox(height: 20),
              // v3.1.13 — TV only: phone (QR) login FIRST, the
              // manual form below it as the fallback.
              if (_isTv && !widget.addMode) ...[
                FilledButton.icon(
                  focusNode: _qrNode,
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                        builder: (_) => const TvQrLoginScreen()),
                  ),
                  icon: const Icon(Icons.qr_code_rounded),
                  label: const Text(
                    'تسجيل عبر الهاتف (QR)',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: NetColors.accent,
                    foregroundColor: NetColors.onAccent,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'امسح الرمز بموبايلك وبيسجّل لحاله — بدون كتابة',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: NetColors.subtext,
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    const Expanded(child: Divider()),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text(
                        'أو سجّل يدوياً',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: NetColors.subtext,
                        ),
                      ),
                    ),
                    const Expanded(child: Divider()),
                  ],
                ),
                const SizedBox(height: 16),
              ],
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'xtream', label: Text('Xtream')),
                  ButtonSegment(value: 'm3u', label: Text('رابط M3U')),
                ],
                selected: {_mode},
                onSelectionChanged: (sel) {
                  setState(() {
                    _mode = sel.first;
                    _error = null;
                  });
                },
              ),
              const SizedBox(height: 20),
              if (_mode == 'xtream') ...[
                _field(
                  controller: _serverCtrl,
                  label: 'رابط السيرفر',
                  hint: 'http://example.com:8080',
                  icon: Icons.dns_rounded,
                  keyboardType: TextInputType.url,
                  textDirection: TextDirection.ltr,
                  focusNode: _serverNode,
                  fieldKey: _serverKey,
                  textInputAction: TextInputAction.next,
                  onSubmitted: () => _userNode.requestFocus(),
                ),
                const SizedBox(height: 14),
                _field(
                  controller: _userCtrl,
                  label: 'اسم المستخدم',
                  hint: 'اسم المستخدم',
                  icon: Icons.person_rounded,
                  textDirection: TextDirection.ltr,
                  focusNode: _userNode,
                  fieldKey: _userKey,
                  textInputAction: TextInputAction.next,
                  onSubmitted: () => _passNode.requestFocus(),
                ),
                const SizedBox(height: 14),
                _field(
                  controller: _passCtrl,
                  label: 'كلمة السر',
                  hint: 'كلمة السر',
                  icon: Icons.lock_rounded,
                  obscure: _obscure,
                  textDirection: TextDirection.ltr,
                  focusNode: _passNode,
                  fieldKey: _passKey,
                  textInputAction: TextInputAction.done,
                  onSubmitted: _loginXtream,
                  suffix: IconButton(
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_rounded
                          : Icons.visibility_off_rounded,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ] else ...[
                _field(
                  controller: _m3uCtrl,
                  label: 'رابط قائمة M3U',
                  hint: 'http://example.com:8080/get.php?...',
                  icon: Icons.link_rounded,
                  keyboardType: TextInputType.url,
                  textDirection: TextDirection.ltr,
                  focusNode: _m3uNode,
                  fieldKey: _m3uKey,
                  textInputAction: TextInputAction.done,
                  onSubmitted: _loginM3u,
                ),
                const SizedBox(height: 8),
                Text(
                  'رابط قائمة التشغيل الكامل (m3u_plus). بينحفظ على جهازك بس.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: NetColors.subtext,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              CheckboxListTile(
                value: _remember,
                onChanged: (v) => setState(() => _remember = v ?? true),
                title: const Text('تذكّرني على هاد الجهاز'),
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
                dense: true,
              ),
              const SizedBox(height: 8),
              if (_error != null)
                Container(
                  padding: const EdgeInsets.all(12),
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: Colors.red.shade900.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.red.shade800),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.error_outline_rounded,
                          color: Colors.red.shade300),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _error!,
                          style: TextStyle(color: Colors.red.shade100),
                        ),
                      ),
                    ],
                  ),
                ),
              FilledButton(
                onPressed:
                    _busy ? null : (_mode == 'xtream' ? _loginXtream : _loginM3u),
                style: FilledButton.styleFrom(
                  backgroundColor: NetColors.accent,
                  foregroundColor: NetColors.onAccent,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: _busy
                    ? SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          color: NetColors.onAccent,
                          strokeWidth: 2.5,
                        ),
                      )
                    : const Text(
                        'تسجيل الدخول',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
              ),
              const SizedBox(height: 24),
              _converterCard(theme),
              const SizedBox(height: 20),
              Text(
                'بياناتك بتنحفظ على جهازك بس، وما بتنبعت لأي جهة تانية.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: NetColors.subtext,
                ),
              ),
              // v3.0.3 item 1: the ONLY viewInsets reader on this
              // screen — absorbs the keyboard so the form above
              // never rebuilds on keyboard frames.
              const V3KeyboardBottomSpacer(base: 32),
            ],
          ),
          ),
        ),
      ),
    );
  }

  Widget _converterCard(ThemeData theme) {
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: NetColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: NetColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'تحويل Xtream ←→ M3U',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            Text(
              'اكتب بيانات حساب Xtream وبيولّد لك رابطي M3U و EPG — بدون أي اتصال بالسيرفر.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: NetColors.subtext,
              ),
            ),
            const SizedBox(height: 12),
            _field(
              controller: _convServerCtrl,
              label: 'رابط السيرفر',
              hint: 'http://example.com:8080',
              icon: Icons.dns_rounded,
              keyboardType: TextInputType.url,
              textDirection: TextDirection.ltr,
              focusNode: _convServerNode,
              fieldKey: _convServerKey,
              textInputAction: TextInputAction.next,
              onSubmitted: () => _convUserNode.requestFocus(),
            ),
            const SizedBox(height: 10),
            _field(
              controller: _convUserCtrl,
              label: 'اسم المستخدم',
              hint: 'اسم المستخدم',
              icon: Icons.person_rounded,
              textDirection: TextDirection.ltr,
              focusNode: _convUserNode,
              fieldKey: _convUserKey,
              textInputAction: TextInputAction.next,
              onSubmitted: () => _convPassNode.requestFocus(),
            ),
            const SizedBox(height: 10),
            _field(
              controller: _convPassCtrl,
              label: 'كلمة السر',
              hint: 'كلمة السر',
              icon: Icons.lock_rounded,
              textDirection: TextDirection.ltr,
              focusNode: _convPassNode,
              fieldKey: _convPassKey,
              textInputAction: TextInputAction.done,
              onSubmitted: _generateLinks,
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _generateLinks,
              icon: const Icon(Icons.link_rounded),
              label: const Text('توليد الروابط'),
            ),
            if (_m3uLink != null) ...[
              const SizedBox(height: 12),
              _linkRow('رابط M3U', _m3uLink!),
              const SizedBox(height: 8),
              _linkRow('رابط EPG', _epgLink!),
            ],
          ],
        ),
      ),
    );
  }

  Widget _linkRow(String label, String link) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: NetColors.placeholder,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  link,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
          IconButton(
            icon: Icon(Icons.copy_rounded, color: NetColors.accent),
            tooltip: 'نسخ',
            onPressed: () => _copyLink(link),
          ),
        ],
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    bool obscure = false,
    TextInputType? keyboardType,
    TextDirection? textDirection,
    Widget? suffix,
    FocusNode? focusNode,
    TextInputAction? textInputAction,
    VoidCallback? onSubmitted,
    Key? fieldKey,
  }) {
    return TextField(
      key: fieldKey,
      controller: controller,
      focusNode: focusNode,
      obscureText: obscure,
      keyboardType: keyboardType,
      textInputAction: textInputAction,
      onSubmitted: (_) => onSubmitted?.call(),
      textDirection: textDirection,
      textAlign: textDirection == TextDirection.ltr
          ? TextAlign.left
          : TextAlign.right,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: Icon(icon),
        suffixIcon: suffix,
        filled: true,
        fillColor: NetColors.surface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: NetColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: NetColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: NetColors.accent, width: 2),
        ),
      ),
    );
  }
}
