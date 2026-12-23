import 'package:flutter/material.dart';

import '../download_channel.dart';
import '../models.dart';
import '../netflix_theme.dart';
import '../ratings.dart';
import '../storage.dart';
import '../tv_detect.dart';
import '../tv_install_spike_screen.dart';
import 'tv_pair_scan_screen.dart';

/// Settings screen (v3.0 — a pushed route, not a bottom-nav tab:
/// the bottom nav has exactly 6 items and no settings item).
///
/// - Multi-account visual switcher (avatar + name + status, orange
///   check on the active one, tap to switch) + "إضافة حساب آخر"
///   opening an empty form (server/username/password — NO
///   credentials anywhere in the code) that adds an account card.
/// - Account info card (username, status, expiry, users, formats,
///   server).
/// - OMDb key field (Settings-entered key; the build-time define
///   from the OMDB_API_KEY secret is the other path — the field
///   shows which one is active).
/// - Playback format, manual refresh, clear cache, logout, About
///   (version 3.0.0).
class SettingsScreen extends StatefulWidget {
  final PlaylistSource account;
  final AccountInfo? accountInfo;
  final bool loadingAccountInfo;
  final VoidCallback onRefreshAccountInfo;
  final List<SavedAccount> accounts;
  final int activeIndex;
  final ValueChanged<int> onSwitchAccount;
  final ValueChanged<int> onRemoveAccount;
  final VoidCallback onAddAccount;
  final AppSettings settings;
  final ValueChanged<AppSettings> onSettingsChanged;
  final VoidCallback onRefresh;
  final VoidCallback onClearCache;
  final VoidCallback onLogout;

  /// Reloads the account list in the shell after an inline add.
  final Future<void> Function() onAccountsChanged;

  /// OMDb service (null when the account has no ratings service —
  /// M3U path without a DB cache; the key field still works).
  final RatingsService? ratingsService;

  const SettingsScreen({
    super.key,
    required this.account,
    required this.accountInfo,
    required this.loadingAccountInfo,
    required this.onRefreshAccountInfo,
    required this.accounts,
    required this.activeIndex,
    required this.onSwitchAccount,
    required this.onRemoveAccount,
    required this.onAddAccount,
    required this.settings,
    required this.onSettingsChanged,
    required this.onRefresh,
    required this.onClearCache,
    required this.onLogout,
    required this.onAccountsChanged,
    this.ratingsService,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _showAddForm = false;
  final _addServerCtrl = TextEditingController(text: 'http://');
  final _addUserCtrl = TextEditingController();
  final _addPassCtrl = TextEditingController();
  bool _addObscure = true;
  bool _adding = false;
  String? _addError;

  final _omdbCtrl = TextEditingController();
  bool _omdbKeySaved = false;
  bool _omdbKeyLoading = true;

  /// v3.1.0 — download settings (native service).
  DownloadSettings? _dlSettings;

  // v3.1.7 — the TV-pair row is phone-only (TVs have no camera).
  bool _isTv = false;

  @override
  void initState() {
    super.initState();
    _loadOmdbKey();
    _loadDownloadSettings();
    TvDetect.isTelevision().then((v) {
      if (mounted) setState(() => _isTv = v);
    });
  }

  Future<void> _loadDownloadSettings() async {
    final settings = await DownloadChannel.settings();
    if (!mounted) return;
    setState(() => _dlSettings = settings);
  }

  Future<void> _loadOmdbKey() async {
    final stored = await OmdbKeyStore.read();
    if (!mounted) return;
    setState(() {
      // Never show the key itself — the field starts empty; the
      // status line below says whether a key is configured.
      _omdbKeySaved = stored != null && stored.isNotEmpty;
      _omdbKeyLoading = false;
    });
  }

  @override
  void dispose() {
    _addServerCtrl.dispose();
    _addUserCtrl.dispose();
    _addPassCtrl.dispose();
    _omdbCtrl.dispose();
    super.dispose();
  }

  String _expiryText(DateTime? expiry) {
    if (expiry == null) return 'بدون انتهاء';
    final y = expiry.year.toString().padLeft(4, '0');
    final m = expiry.month.toString().padLeft(2, '0');
    final d = expiry.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  Future<void> _saveOmdbKey() async {
    final value = _omdbCtrl.text.trim();
    await OmdbKeyStore.save(value);
    if (!mounted) return;
    setState(() {
      _omdbKeySaved = value.isNotEmpty;
      _omdbCtrl.clear();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          value.isEmpty
              ? 'تم حذف المفتاح — رح نرجع لتقييمات السيرفر'
              : 'تم حفظ مفتاح OMDb',
        ),
      ),
    );
  }

  Future<void> _addAccountInline() async {
    final server =
        _addServerCtrl.text.trim().replaceAll(RegExp(r'/+$'), '');
    final user = _addUserCtrl.text.trim();
    final pass = _addPassCtrl.text.trim();
    if (server.isEmpty || server == 'http://' || server == 'https://') {
      setState(() => _addError = 'اكتب رابط السيرفر');
      return;
    }
    if (user.isEmpty || pass.isEmpty) {
      setState(() => _addError = 'اكتب اسم المستخدم وكلمة السر');
      return;
    }
    setState(() {
      _adding = true;
      _addError = null;
    });
    await CredStorage.saveAccount(
      SavedAccount.xtream(
        XtreamAccount(server: server, username: user, password: pass),
      ),
    );
    await widget.onAccountsChanged();
    if (!mounted) return;
    setState(() {
      _adding = false;
      _showAddForm = false;
      _addServerCtrl.text = 'http://';
      _addUserCtrl.clear();
      _addPassCtrl.clear();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('تمت إضافة الحساب — بدّل إلو من القائمة')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final info = widget.accountInfo;
    return Scaffold(
      backgroundColor: NetColors.background,
      // v3.0.2 (fix 5 everywhere) — same as the shell: the keyboard
      // overlays the body instead of resizing it, so the settings
      // list does not re-layout mid-animation; the list pads itself
      // by viewInsets.bottom instead (below).
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        backgroundColor: NetColors.background,
        foregroundColor: NetColors.text,
        title: const Text(
          'الإعدادات',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        centerTitle: true,
      ),
      body: SafeArea(
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            18,
            8,
            18,
            24 + MediaQuery.of(context).viewInsets.bottom,
          ),
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 8, 4, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Aras IPTV',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: NetColors.text,
                    ),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'الإصدار 3.0.3',
                    style: TextStyle(color: NetColors.subtext),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'صُنع بواسطة آراس',
                    style: TextStyle(color: NetColors.subtext),
                  ),
                ],
              ),
            ),
            _sectionTitle('الحسابات'),
            _card(
              child: Column(
                children: [
                  for (var i = 0; i < widget.accounts.length; i++)
                    _AccountCard(
                      account: widget.accounts[i],
                      active: i == widget.activeIndex,
                      onTap: i == widget.activeIndex
                          ? null
                          : () => widget.onSwitchAccount(i),
                      onDelete: widget.accounts.length > 1
                          ? () => widget.onRemoveAccount(i)
                          : null,
                    ),
                  const SizedBox(height: 4),
                  _AddAccountButton(
                    onTap: () =>
                        setState(() => _showAddForm = !_showAddForm),
                  ),
                  if (_showAddForm) _addForm(),
                  // v3.1.7 — phone only: send all accounts to a TV by
                  // scanning its QR code (TV Settings then switches
                  // between them; the TV opens the active one first).
                  if (!_isTv) ...[
                    const SizedBox(height: 10),
                    InkWell(
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                            builder: (_) => const TvPairScanScreen()),
                      ),
                      borderRadius: BorderRadius.circular(14),
                      child: Container(
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(
                          border: Border.all(color: NetColors.border),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.qr_code_rounded,
                                color: NetColors.accent),
                            SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('تسجيل دخول TV',
                                      style: TextStyle(
                                          color: NetColors.text,
                                          fontWeight: FontWeight.bold)),
                                  SizedBox(height: 2),
                                  Text(
                                      'امسح رمز التلفزيون لنقل كل حساباتك',
                                      style: TextStyle(
                                          color: NetColors.subtext)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    // Spike (v3.1.11): temporary ADB test screen for
                    // the phone-to-TV install feature — not final UI.
                    // It lives next to the QR row because it is the
                    // same kind of phone-only TV tool.
                    const SizedBox(height: 10),
                    InkWell(
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                            builder: (_) =>
                                const TvInstallSpikeScreen()),
                      ),
                      borderRadius: BorderRadius.circular(14),
                      child: Container(
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(
                          border: Border.all(color: NetColors.border),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.tv_rounded,
                                color: NetColors.accent),
                            SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('اختبار ADB (تجريبي)',
                                      style: TextStyle(
                                          color: NetColors.text,
                                          fontWeight: FontWeight.bold)),
                                  SizedBox(height: 2),
                                  Text(
                                      'اتصال تجريبي بالتلفزيون عبر ADB',
                                      style: TextStyle(
                                          color: NetColors.subtext)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),
            _sectionTitle('الحساب الحالي'),
            _card(
              child: widget.account is XtreamAccount
                  ? _xtreamInfoCard(info)
                  : _m3uInfoCard(widget.account as M3uAccount),
            ),
            const SizedBox(height: 16),
            _sectionTitle('التقييمات (IMDb عبر OMDb)'),
            _card(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        _omdbKeyLoading
                            ? Icons.hourglass_empty_rounded
                            : _omdbKeySaved
                                ? Icons.check_circle_rounded
                                : Icons.info_outline_rounded,
                        color: _omdbKeySaved
                            ? Colors.green.shade400
                            : NetColors.subtext,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _omdbKeyLoading
                              ? 'عم نتحقق من المفتاح...'
                              : _omdbKeySaved
                                  ? 'مفتاح OMDb مضبوط من الإعدادات'
                                  : omdbApiKeyDefine.isNotEmpty
                                      ? 'مفتاح OMDb مضبوط من البناء'
                                      : 'ما في مفتاح — عم نعرض تقييمات السيرفر',
                          style: const TextStyle(
                            fontSize: 13.5,
                            color: NetColors.text,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'المفتاح مجاني (1,000 طلب باليوم) من omdbapi.com — إذا ما انحط، التقييمات بتضل من السيرفر وبتنخفى إذا كانت 9.5 وفوق.',
                    style: TextStyle(fontSize: 12, color: NetColors.subtext),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _omdbCtrl,
                    obscureText: true,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.left,
                    decoration: InputDecoration(
                      labelText: 'مفتاح OMDb (اختياري)',
                      hintText: 'الصق المفتاح هون',
                      filled: true,
                      fillColor: NetColors.placeholder,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: NetColors.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: NetColors.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(
                          color: NetColors.accent,
                          width: 2,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton(
                          onPressed: _saveOmdbKey,
                          style: FilledButton.styleFrom(
                            backgroundColor: NetColors.accent,
                            foregroundColor: NetColors.onAccent,
                          ),
                          child: const Text('حفظ المفتاح'),
                        ),
                      ),
                      if (_omdbKeySaved) ...[
                        const SizedBox(width: 10),
                        OutlinedButton(
                          onPressed: () async {
                            await OmdbKeyStore.clear();
                            if (!mounted) return;
                            setState(() {
                              _omdbKeySaved = false;
                              _omdbCtrl.clear();
                            });
                          },
                          child: const Text('حذف'),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _sectionTitle('التشغيل'),
            _card(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'صيغة البث',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: NetColors.text,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    '«تلقائي» بيستخدم الصيغة المجربة على سيرفرك، وبيجرّب غيرها بس إذا فشل التشغيل.',
                    style: TextStyle(fontSize: 12, color: NetColors.subtext),
                  ),
                  const SizedBox(height: 10),
                  SegmentedButton<StreamFormat>(
                    segments: const [
                      ButtonSegment(
                        value: StreamFormat.auto,
                        label: Text('تلقائي'),
                      ),
                      ButtonSegment(
                        value: StreamFormat.ts,
                        label: Text('TS'),
                      ),
                      ButtonSegment(
                        value: StreamFormat.m3u8,
                        label: Text('M3U8'),
                      ),
                    ],
                    selected: {widget.settings.streamFormat},
                    onSelectionChanged: (sel) {
                      widget.onSettingsChanged(
                        widget.settings.copyWith(streamFormat: sel.first),
                      );
                    },
                    style: SegmentedButton.styleFrom(
                      selectedBackgroundColor: NetColors.accent,
                      selectedForegroundColor: NetColors.onAccent,
                      foregroundColor: NetColors.text,
                      side: const BorderSide(color: NetColors.border),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'التحديث يدوي بس — ما في تحديث تلقائي عند الفتح، مشان ما ينضغط السيرفر وانت عم تشاهد.',
                    style: TextStyle(fontSize: 12, color: NetColors.subtext),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            // v3.1.0 — downloads: data source, folder, open folder.
            _sectionTitle('التحميلات'),
            _card(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'مصدر بيانات التحميل',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: NetColors.text,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'التحميلات بتضل شغالة بالخلفية حتى لو تركت التطبيق، وبتكمل تلقائياً بس يرجع النت.',
                    style: TextStyle(fontSize: 12, color: NetColors.subtext),
                  ),
                  const SizedBox(height: 6),
                  RadioGroup<bool>(
                    groupValue: _dlSettings?.wifiOnly ?? true,
                    onChanged: (v) async {
                      if (v == null) return;
                      await DownloadChannel.setWifiOnly(v);
                      _loadDownloadSettings();
                    },
                    child: Column(
                      children: [
                        RadioListTile<bool>(
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'Wi-Fi فقط (موصى به)',
                            style: TextStyle(color: NetColors.text),
                          ),
                          value: true,
                          activeColor: NetColors.accent,
                        ),
                        RadioListTile<bool>(
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'أي مصدر بيانات (Wi-Fi أو بيانات الجوال)',
                            style: TextStyle(color: NetColors.text),
                          ),
                          value: false,
                          activeColor: NetColors.accent,
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      Icons.folder_rounded,
                      color: NetColors.accent,
                    ),
                    title: const Text(
                      'مجلد التحميل',
                      style: TextStyle(color: NetColors.text),
                    ),
                    subtitle: Text(
                      _dlSettings?.folderLabel ?? 'Downloads/ArasIPTV',
                      style:
                          const TextStyle(color: NetColors.subtext),
                    ),
                    trailing: TextButton(
                      onPressed: () async {
                        final label =
                            await DownloadChannel.pickFolder();
                        if (label != null) _loadDownloadSettings();
                      },
                      child: const Text('اختيار مجلد'),
                    ),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      Icons.folder_open_rounded,
                      color: NetColors.accent,
                    ),
                    title: const Text(
                      'فتح مجلد التحميل',
                      style: TextStyle(color: NetColors.text),
                    ),
                    subtitle: const Text(
                      'بيفتح مستكشف الملفات على مجلد الحفظ',
                      style: TextStyle(color: NetColors.subtext),
                    ),
                    onTap: () async {
                      final ok = await DownloadChannel.openFolder();
                      if (!ok && context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('تعذّر فتح المجلد'),
                          ),
                        );
                      }
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _sectionTitle('لون التطبيق'),
            _card(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'اختار اللون الرئيسي للتطبيق',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: NetColors.text,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'بيتطبق على الأزرار والأيقونات والتحديدات بكل التطبيق.',
                    style: TextStyle(fontSize: 12, color: NetColors.subtext),
                  ),
                  const SizedBox(height: 14),
                  AccentColorPicker(
                    current: widget.settings.accentColor,
                    onSelected: (value) => widget.onSettingsChanged(
                      widget.settings.copyWith(accentColor: value),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _sectionTitle('القنوات'),
            _card(
              child: Column(
                children: [
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      Icons.refresh_rounded,
                      color: NetColors.accent,
                    ),
                    title: const Text(
                      'تحديث التصنيفات',
                      style: TextStyle(color: NetColors.text),
                    ),
                    subtitle: const Text(
                      'جلب قائمة التصنيفات من السيرفر',
                      style: TextStyle(color: NetColors.subtext),
                    ),
                    onTap: widget.onRefresh,
                  ),
                  const Divider(height: 1),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      Icons.delete_sweep_rounded,
                      color: NetColors.accent,
                    ),
                    title: const Text(
                      'مسح ذاكرة التخزين المؤقت',
                      style: TextStyle(color: NetColors.text),
                    ),
                    subtitle: const Text(
                      'حذف التصنيفات والقوائم المحفوظة',
                      style: TextStyle(color: NetColors.subtext),
                    ),
                    onTap: widget.onClearCache,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _sectionTitle('الحساب'),
            _card(
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  Icons.logout_rounded,
                  color: Colors.red.shade400,
                ),
                title: Text(
                  'تسجيل الخروج',
                  style: TextStyle(color: Colors.red.shade300),
                ),
                subtitle: const Text(
                  'حذف هاد الحساب بس — باقي الحسابات بتضل',
                  style: TextStyle(color: NetColors.subtext),
                ),
                onTap: widget.onLogout,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _addForm() {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _addField(
            controller: _addServerCtrl,
            label: 'رابط السيرفر',
            hint: 'http://example.com:8080',
            icon: Icons.dns_rounded,
          ),
          const SizedBox(height: 9),
          _addField(
            controller: _addUserCtrl,
            label: 'اسم المستخدم',
            hint: 'اسم المستخدم',
            icon: Icons.person_rounded,
          ),
          const SizedBox(height: 9),
          _addField(
            controller: _addPassCtrl,
            label: 'كلمة السر',
            hint: 'كلمة السر',
            icon: Icons.lock_rounded,
            obscure: _addObscure,
            suffix: IconButton(
              icon: Icon(
                _addObscure
                    ? Icons.visibility_rounded
                    : Icons.visibility_off_rounded,
              ),
              onPressed: () => setState(() => _addObscure = !_addObscure),
            ),
          ),
          if (_addError != null) ...[
            const SizedBox(height: 8),
            Text(
              _addError!,
              style: TextStyle(color: Colors.red.shade300, fontSize: 13),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  onPressed: _adding ? null : _addAccountInline,
                  style: FilledButton.styleFrom(
                    backgroundColor: NetColors.accent,
                    foregroundColor: NetColors.onAccent,
                  ),
                  child: _adding
                      ? SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            color: NetColors.onAccent,
                            strokeWidth: 2,
                          ),
                        )
                      : const Text('إضافة الحساب'),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton(
                onPressed: () {
                  setState(() {
                    _showAddForm = false;
                    _addError = null;
                  });
                },
                child: const Text('إلغاء'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          TextButton.icon(
            onPressed: widget.onAddAccount,
            icon: const Icon(Icons.login_rounded, size: 18),
            label: const Text('فتح شاشة الدخول الكاملة بدل هيك'),
          ),
        ],
      ),
    );
  }

  Widget _addField({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    bool obscure = false,
    Widget? suffix,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.left,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: Icon(icon),
        suffixIcon: suffix,
        filled: true,
        fillColor: NetColors.placeholder,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: NetColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: NetColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: NetColors.accent, width: 2),
        ),
      ),
    );
  }

  Widget _card({required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: NetColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NetColors.border),
      ),
      child: child,
    );
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Text(
        text,
        style: const TextStyle(
          color: NetColors.subtext,
          fontWeight: FontWeight.bold,
          fontSize: 14,
        ),
      ),
    );
  }

  Widget _xtreamInfoCard(AccountInfo? info) {
    if (widget.loadingAccountInfo) {
      return Row(
        children: [
          SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: NetColors.accent,
            ),
          ),
          SizedBox(width: 12),
          Text(
            'عم جيب معلومات الحساب...',
            style: TextStyle(color: NetColors.text),
          ),
        ],
      );
    }
    if (info == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _infoRow('الحساب', widget.account.label),
          const SizedBox(height: 8),
          const Text(
            'تعذّر جلب معلومات الحساب — السيرفر ما عم يرد حالياً',
            style: TextStyle(fontSize: 13, color: NetColors.subtext),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: widget.onRefreshAccountInfo,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('إعادة المحاولة'),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _infoRow('اسم المستخدم', info.username),
        _infoRow(
          'الحالة',
          info.status.isEmpty ? '—' : info.status,
          valueColor:
              info.isValid ? Colors.green.shade400 : Colors.red.shade300,
        ),
        _infoRow('تاريخ الانتهاء', _expiryText(info.expiry)),
        _infoRow(
          'المستخدمون',
          '${info.activeConnections} متصل الآن من أصل ${info.maxConnections}',
        ),
        if (info.allowedFormats.isNotEmpty)
          _infoRow('الصيغ المسموحة', info.allowedFormats.join('، ')),
        _infoRow(
          'السيرفر',
          info.serverUrl.isEmpty
              ? (widget.account as XtreamAccount).server
              : info.serverUrl,
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: widget.onRefreshAccountInfo,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('تحديث'),
        ),
      ],
    );
  }

  Widget _m3uInfoCard(M3uAccount m3u) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _infoRow('النوع', 'رابط M3U'),
        _infoRow('الرابط', m3u.url),
      ],
    );
  }

  Widget _infoRow(String label, String value, {Color? valueColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: const TextStyle(color: NetColors.subtext, fontSize: 13),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 13,
                color: valueColor ?? NetColors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One theme-accent option for the «لون التطبيق» picker:
/// its Arabic label and its ARGB value (as stored in
/// [AppSettings.accentColor]).
class AccentColorOption {
  final String label;
  final int value;

  const AccentColorOption(this.label, this.value);
}

/// The 10 theme colours (v3.0.4): bright vivid colours, orange
/// first — it is the default ([AppSettings.accentColor] defaults
/// to 0xFFFF7A00).
const List<AccentColorOption> accentColorOptions = <AccentColorOption>[
  AccentColorOption('برتقالي', 0xFFFF7A00),
  AccentColorOption('أحمر', 0xFFFF3B30),
  AccentColorOption('وردي', 0xFFFF2E88),
  AccentColorOption('بنفسجي', 0xFF7C4DFF),
  AccentColorOption('أزرق', 0xFF2E7DFF),
  AccentColorOption('سماوي', 0xFF00B8D9),
  AccentColorOption('أخضر', 0xFF00C853),
  AccentColorOption('تركوازي', 0xFF00BFA5),
  AccentColorOption('ليموني', 0xFFAEEA00),
  AccentColorOption('أصفر', 0xFFFFD600),
];

/// Theme colour picker (v3.0.4): the 10 [accentColorOptions] as
/// tappable circular swatches with Arabic labels underneath. The
/// active swatch gets a bright ring + a check mark (dark on light
/// swatches, white on dark ones). Tapping a swatch calls
/// [onSelected] with that colour's ARGB value; the caller saves it
/// (Settings passes it through `onSettingsChanged`, which persists
/// it via HomeScreen._updateSettings).
class AccentColorPicker extends StatelessWidget {
  /// The currently active colour's ARGB value.
  final int current;

  final ValueChanged<int> onSelected;

  const AccentColorPicker({
    super.key,
    required this.current,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 12,
      runSpacing: 14,
      children: [
        for (final option in accentColorOptions)
          _AccentSwatch(
            option: option,
            active: option.value == current,
            onTap: () => onSelected(option.value),
          ),
      ],
    );
  }
}

class _AccentSwatch extends StatelessWidget {
  final AccentColorOption option;
  final bool active;
  final VoidCallback onTap;

  const _AccentSwatch({
    required this.option,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = Color(option.value);
    // Dark check on light swatches (lime/yellow), white on dark ones.
    final checkColor = color.computeLuminance() > 0.5
        ? Colors.black87
        : Colors.white;
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 56,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color,
                border: Border.all(
                  color: active ? NetColors.text : NetColors.border,
                  width: active ? 2.5 : 1,
                ),
              ),
              alignment: Alignment.center,
              child: active
                  ? Icon(
                      Icons.check_rounded,
                      size: 22,
                      color: checkColor,
                    )
                  : null,
            ),
            const SizedBox(height: 6),
            Text(
              option.label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                fontWeight: active ? FontWeight.bold : FontWeight.normal,
                color: active ? NetColors.text : NetColors.subtext,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One account row (prototype `.acc-card`): gradient avatar with
/// the first letter, name + status, orange check when active.
class _AccountCard extends StatelessWidget {
  final SavedAccount account;
  final bool active;
  final VoidCallback? onTap;
  final VoidCallback? onDelete;

  const _AccountCard({
    required this.account,
    required this.active,
    this.onTap,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final label = account.label;
    final initial = label.isEmpty
        ? '?'
        : label.characters.first.toUpperCase();
    return Container(
      margin: const EdgeInsets.only(bottom: 9),
      decoration: BoxDecoration(
        color: active
            ? NetColors.accent.withValues(alpha: 0.08)
            : const Color(0xFF101010),
        border: Border.all(
          color: active
              ? NetColors.accent.withValues(alpha: 0.65)
              : NetColors.border,
        ),
        borderRadius: BorderRadius.circular(14),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.all(11),
          child: Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    colors: [NetColors.accent, NetColors.accentDark],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                alignment: Alignment.center,
                child: Text(
                  initial,
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w900,
                    color: NetColors.onAccent,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: NetColors.text,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      active
                          ? 'نشط'
                          : account.kind == 'm3u'
                              ? 'رابط M3U'
                              : 'Xtream',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: NetColors.subtext,
                      ),
                    ),
                  ],
                ),
              ),
              if (active)
                Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: NetColors.accent,
                  ),
                  child: Icon(
                    Icons.check_rounded,
                    size: 15,
                    color: NetColors.onAccent,
                  ),
                )
              else if (onDelete != null)
                IconButton(
                  icon: const Icon(Icons.delete_outline_rounded),
                  color: Colors.red.shade400,
                  tooltip: 'حذف الحساب',
                  onPressed: onDelete,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "إضافة حساب آخر" dashed button (prototype `.acc-add`).
class _AddAccountButton extends StatelessWidget {
  final VoidCallback onTap;

  const _AddAccountButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(Icons.add_rounded, size: 19, color: NetColors.accent),
      label: const Text(
        'إضافة حساب آخر',
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w800,
          color: Color(0xFFEDEDED),
        ),
      ),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 12),
        side: BorderSide(
          color: Colors.white.withValues(alpha: 0.25),
          width: 1.5,
          style: BorderStyle.solid,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
      ),
    );
  }
}
