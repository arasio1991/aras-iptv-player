import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../curated.dart';
import '../db_library.dart';
import '../download_channel.dart';
import '../favorites.dart';
import '../filters.dart';
import '../hero.dart';
import '../models.dart';
import '../nav_state.dart';
import '../netflix_theme.dart';
import '../random_pick.dart';
import '../ratings.dart';
import '../resume.dart';
import '../storage.dart';
import '../tv_detect.dart';
import '../tv_keys.dart';
import '../widgets/channel_panel.dart';
import '../widgets/epg_box.dart';
import '../widgets/poster.dart';
import '../widgets/v3_widgets.dart';
import '../xtream_service.dart';
import 'continue_screen.dart';
import 'downloads_screen.dart';
import 'login_screen.dart';
import 'movie_detail_screen.dart';
import 'player_screen.dart';
import 'series_detail_screen.dart';
import 'settings_screen.dart';
import 'tv_tabs.dart';
import 'tv_widgets.dart';

/// Main screen after login: bottom navigation with six sections —
/// home, search, movies, series, channels, favorites — plus a side
/// drawer (8 items) and a pushed Settings screen.
///
/// v3.0 — the agreed redesign (prototype rounds 1–12, design frozen
/// 2026-10-27): black + bright orange, hero carousel of 10 movies
/// refreshed daily, Continue Watching with exact resume positions,
/// IMDb-only ratings via OMDb (on-demand + SQLite cache), 3-column
/// grids, morph button (gear → hamburger in place), bottom nav
/// that hides on scroll down, safe-area padding top + bottom.
/// No in-app logo anywhere.
///
/// v2.0 data paths, untouched: Xtream accounts use [DbLibrary]
/// (DB-backed, XCIPTV system); M3U accounts keep the legacy
/// [LazyLibrary] path. No auto-refresh anywhere.

/// v3.0.1 fix 2 — which Xtream sync banner (if any) sits directly
/// above the bottom nav. Pure decision, unit-tested in
/// test/v301_ui_test.dart: syncing wins over a failed list; a
/// failed list with bad credentials shows the re-login variant;
/// M3U accounts never show a banner here.
enum XtreamBannerKind { none, progress, failed, credentials }

XtreamBannerKind xtreamBannerKind({
  required bool isXtream,
  required bool syncing,
  required bool hasFailedLists,
  required bool authFailed,
}) {
  if (!isXtream) return XtreamBannerKind.none;
  if (syncing) return XtreamBannerKind.progress;
  if (!hasFailedLists) return XtreamBannerKind.none;
  return authFailed ? XtreamBannerKind.credentials : XtreamBannerKind.failed;
}

class HomeScreen extends StatefulWidget {
  final PlaylistSource account;

  const HomeScreen({super.key, required this.account});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _service = XtreamService();
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  /// M3U path only (never initialized for Xtream accounts).
  late final LazyLibrary _library;

  /// Xtream path only (null for M3U accounts).
  DbLibrary? _dbLibrary;

  // v3.0 services — created in _boot AFTER _load() (the Xtream DB
  // opens inside _load). Nullable until then; the tabs treat a null
  // service as "panel ratings only / no favorites / no resume".
  RatingsService? _ratings;
  FavoritesRepository? _favorites;
  ResumeStore? _resumeStore;

  // v3.0 scroll-driven nav state (prototype rounds 2, 9–12):
  // v3.1.3: _scrolled is still tracked and passed to the tab
  // headers, but MorphButton ignores it (always hamburger);
  // _navHidden fades the bottom nav out on scroll down (> 90 px)
  // and back in on scroll up. Updated from the NotificationListener
  // in build().
  bool _scrolled = false;
  bool _navHidden = false;
  double _lastScrollOffset = 0;

  bool _loading = true;

  /// M3U path only: the Xtream path derives its error state from
  /// [DbLibrary] fields instead (see [_xtreamBody]).
  String? _error;
  bool _credentialsError = false;
  int _tabIndex = 0;

  // v3.0.4 — double-back-to-exit: timestamp of the last back press
  // on the home root. Reset whenever the tab changes or the drawer
  // opens, so a stale first press can never exit the app.
  DateTime? _lastBackPress;

  // v3.0.4 — full-DB year list for the year dropdowns (Xtream
  // only; M3U tabs fall back to years parsed from the loaded
  // titles). Loaded once in _boot, after the DB is open.
  List<int> _allYears = [];

  // v3.0.5 — Android TV mode: positive detection only (see
  // [TvDetect]). When true the shell renders the TV layout
  // ([_tvBuild]) instead of the phone layout; every data path,
  // callback and pushed screen is shared, so phone behavior is
  // byte-identical when this is false.
  bool _isTv = false;

  // v3.0.5 — TV drawer state (overlay panel, not a Scaffold drawer:
  // the shell needs explicit open/close control for the Back-key
  // order drawer → tab → double-back).
  bool _tvDrawerOpen = false;

  // v3.0.5 — Menu-key short/long-press tracking: KeyDown starts a
  // timer; firing it means long press (open search); KeyUp before
  // it fires means short press (toggle drawer).
  Timer? _menuTimer;
  bool _menuLongFired = false;

  // v3.0.5 — focus target when the TV drawer closes, so focus never
  // lands in a dead end (the hamburger is always visible).
  final _tvHamburgerNode = FocusNode();

  // Settings (v1.4).
  AppSettings _settings = const AppSettings();
  List<SavedAccount> _accounts = [];
  int _activeIndex = 0;
  AccountInfo? _accountInfo;
  bool _loadingAccountInfo = false;

  bool get _isXtream => widget.account is XtreamAccount;

  @override
  void initState() {
    super.initState();
    _library = LazyLibrary(service: _service, source: widget.account);
    if (_isXtream) {
      _dbLibrary = DbLibrary(
        account: widget.account as XtreamAccount,
        service: _service,
      );
      _dbLibrary!.addListener(_onDbLibraryChanged);
    } else {
      _library.addListener(_onLibraryChanged);
    }
    _boot();
    // v3.0.5 — TV detection is async and positive-only; until it
    // resolves the phone layout shows (a frame or two on a TV,
    // invisible on phones where the channel always fails fast).
    TvDetect.isTelevision().then((isTv) {
      if (mounted && isTv) setState(() => _isTv = true);
    });
  }

  @override
  void dispose() {
    _menuTimer?.cancel();
    _tvHamburgerNode.dispose();
    _library.removeListener(_onLibraryChanged);
    _dbLibrary?.removeListener(_onDbLibraryChanged);
    _dbLibrary?.dispose();
    _library.dispose();
    super.dispose();
  }

  void _onLibraryChanged() {
    if (mounted) setState(() {});
  }

  void _onDbLibraryChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _boot() async {
    // v3.1.0 — restart the download service when the queue has
    // unfinished work (OS kill / force-stop recovery; the service
    // itself also resumes on boot and on connectivity restore).
    DownloadChannel.restore();
    final settings = await SettingsStore.load();
    final accounts = await CredStorage.loadAll();
    final active = await CredStorage.activeIndex();
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _accounts = accounts;
      _activeIndex = accounts.isEmpty
          ? 0
          : active.clamp(0, accounts.length - 1);
    });
    // v2.0.1 — XCIPTV order, exactly: the login FIRST (one request,
    // awaited), THEN the 6-request sync burst. Firing the
    // account-info and the burst at the same instant (7 concurrent
    // requests) trips the panel's flood protection — the whole panel
    // then refuses everything for minutes (the v2.0 first-run 0/6
    // failure, 2026-10-27: XCIPTV works because it logs in first,
    // waits, then fires the 6).
    if (widget.account is XtreamAccount) await _loadAccountInfo();
    await _load();
    // v3.0.4 — full-DB year list for the dropdowns (the DB is open
    // after _load; M3U has no DB, so _allYears stays empty and the
    // tabs fall back to years parsed from the loaded titles).
    if (_isXtream && _dbLibrary != null) {
      _allYears = await _dbLibrary!.distinctYears();
    }
    // v3.0 services (after the DB is open — see _load).
    if (_isXtream && _dbLibrary != null) {
      _ratings = RatingsService(
        db: _dbLibrary!.db,
        client: OmdbClient(),
        readStoredKey: OmdbKeyStore.read,
        // v3.0.3 item 6 — panel-first detail: the ratings service
        // fetches get_vod_info/get_series_info through the same
        // XtreamService; OMDb stays only as fallback.
        panelService: _service,
        panelAccount: widget.account as XtreamAccount,
      );
      _favorites = DbFavorites(_dbLibrary!.db);
      _resumeStore = DbResumeStore(_dbLibrary!.db);
    } else {
      _ratings = RatingsService(
        db: null,
        client: OmdbClient(),
        readStoredKey: OmdbKeyStore.read,
      );
      _favorites = MemoryFavorites();
      _resumeStore = MemoryResumeStore();
    }
    if (mounted) setState(() {});
  }

  Future<void> _loadAccountInfo() async {
    final account = widget.account;
    if (account is! XtreamAccount) return;
    setState(() => _loadingAccountInfo = true);
    try {
      final info = await _service.getAccountInfo(account);
      if (!mounted) return;
      setState(() {
        _accountInfo = info;
        _loadingAccountInfo = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingAccountInfo = false);
    }
  }

  /// Loads the library for the current account type.
  ///
  /// Xtream: [DbLibrary.initialize] is fast — it reads the DB, then
  /// starts the sync in the BACKGROUND. It never throws for an
  /// empty DB and never blocks on the network; the body below
  /// derives its state from the [DbLibrary] fields as the sync
  /// lands. A sync failure (including bad credentials — the sync
  /// reports it as a failed list, not an exception) surfaces via
  /// [DbLibrary.listsFailed] / [DbLibrary.syncFailedLists].
  ///
  /// M3U: the v1.8 behavior — the error screen shows only when
  /// there is nothing at all to show; a credentials error (401)
  /// offers a re-login button instead of a plain retry.
  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _credentialsError = false;
    });
    if (_isXtream) {
      await _dbLibrary!.initialize();
      if (!mounted) return;
      setState(() => _loading = false);
      return;
    }
    try {
      await _library.initialize();
    } on InvalidCredentials {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'بيانات الدخول غلط — سجّل دخول من جديد';
        _credentialsError = true;
      });
      return;
    } catch (_) {
      // initialize() is defensive; a failure just leaves us empty.
    }
    if (!mounted) return;
    setState(() => _loading = false);
    if (!_library.hasLists && !_library.hasAnyData) {
      setState(() {
        _error = 'السيرفر ما عم يرد حالياً — استنى 60 ثانية وجرّب بعدين';
      });
    }
  }

  Future<void> _refreshLists() async {
    // v3.0.4 — success ONLY on a real success. M3U returns a bool
    // (false when the re-download/import fails); DbLibrary's
    // refreshLists is void, so success there = no list failed in
    // the sync. The old code showed "تم تحديث التصنيفات" even when
    // the refresh had silently failed.
    bool ok;
    if (_isXtream) {
      await _dbLibrary!.refreshLists();
      ok = _dbLibrary!.syncFailedLists.isEmpty;
    } else {
      ok = await _library.refreshLists();
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok ? 'تم تحديث التصنيفات' : 'تعذّر التحديث — جرّب بعدين',
          ),
        ),
      );
    }
  }

  Future<void> _clearCache() async {
    if (_isXtream) {
      await _dbLibrary!.clearCache();
    } else {
      await _service.clearCache();
      _library.reset();
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم مسح ذاكرة التخزين المؤقت')),
      );
    }
    await _load();
  }

  Future<void> _updateSettings(AppSettings next) async {
    setState(() => _settings = next);
    await SettingsStore.save(next);
    applyAccent(next.accentColor); // v3.0.4 — repaints the app
  }

  /// v3.0.4 — every tab change goes through here so a stale
  /// first back press can never exit the app (see [_onBackInvoked]).
  void _setTab(int i) {
    _lastBackPress = null;
    setState(() => _tabIndex = i);
  }

  /// v3.0.4 — double-back-to-exit, handled by the [PopScope] in
  /// [build]. Order matters:
  /// 1. Drawer first: an open endDrawer is closed explicitly —
  ///    a blanket `canPop: false` may swallow the drawer-close
  ///    back press on some Flutter versions.
  /// 2. Tab first: a non-home tab goes back to Home (the tabs are
  ///    an IndexedStack, not routes, so back would otherwise exit).
  /// 3. Double-back: two presses within 2 s exit via
  ///    [SystemNavigator.pop]; the first press only shows the hint.
  /// Detail screens, Settings, Continue and Category screens are
  /// pushed MaterialPageRoutes above home, so back from them pops
  /// normally and never reaches this handler; the player keeps its
  /// own PopScope.
  void _onBackInvoked(bool didPop, Object? result) {
    if (didPop) return;
    if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
      _lastBackPress = null;
      Navigator.of(context).pop();
      return;
    }
    if (_tabIndex != 0) {
      _setTab(0);
      return;
    }
    final now = DateTime.now();
    final last = _lastBackPress;
    if (last != null && now.difference(last) < const Duration(seconds: 2)) {
      SystemNavigator.pop();
      return;
    }
    _lastBackPress = now;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('اضغط مرة أخرى للخروج')),
    );
  }

  // ---------------------------------------------------------------------------
  // Android TV shell (v3.0.5) — same tabs, same order, same data as
  // the phone shell; only the chrome changes: no bottom nav, a
  // left drawer opened from an always-visible hamburger, and remote
  // shortcuts (Menu short/long, GUIDE, EXIT) handled here.
  // ---------------------------------------------------------------------------

  void _openTvDrawer() {
    if (!_tvDrawerOpen) setState(() => _tvDrawerOpen = true);
  }

  void _closeTvDrawer() {
    if (_tvDrawerOpen) {
      setState(() => _tvDrawerOpen = false);
      // Return focus to the always-visible hamburger so the next
      // D-pad press always has a sane starting point.
      _tvHamburgerNode.requestFocus();
    }
  }

  void _toggleTvDrawer() {
    if (_tvDrawerOpen) {
      _closeTvDrawer();
    } else {
      _openTvDrawer();
    }
  }

  /// Back-key order on TV, mirroring the phone shell: drawer first,
  /// then tab → Home, then double-back-to-exit with the same hint.
  void _tvOnBackInvoked(bool didPop, Object? result) {
    if (didPop) return;
    if (_tvDrawerOpen) {
      _lastBackPress = null;
      _closeTvDrawer();
      return;
    }
    if (_tabIndex != 0) {
      _setTab(0);
      return;
    }
    final now = DateTime.now();
    final last = _lastBackPress;
    if (last != null && now.difference(last) < const Duration(seconds: 2)) {
      SystemNavigator.pop();
      return;
    }
    _lastBackPress = now;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('اضغط مرة أخرى للخروج')),
    );
  }

  /// Shell-level remote keys. Menu short/long press is timed here;
  /// GUIDE opens search; EXIT/Escape exits immediately. Arrow keys
  /// are NOT handled here — cards and lists own their own
  /// traversal, and left-edge cards open the drawer via
  /// [_openTvDrawer].
  KeyEventResult _tvShellKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (isTvMenuKey(key)) {
      if (event is KeyDownEvent) {
        if (_menuTimer == null) {
          _menuLongFired = false;
          _menuTimer = Timer(menuLongPressThreshold, () {
            _menuLongFired = true;
            _menuTimer = null;
            if (mounted) {
              _closeTvDrawer();
              _setTab(1);
            }
          });
        }
        return KeyEventResult.handled;
      }
      if (event is KeyUpEvent) {
        final timer = _menuTimer;
        _menuTimer = null;
        if (timer != null) {
          timer.cancel();
          if (!_menuLongFired && mounted) _toggleTvDrawer();
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) {
      switch (tvKeyAction(key)) {
        case TvKeyAction.openSearch:
          _closeTvDrawer();
          _setTab(1);
          return KeyEventResult.handled;
        case TvKeyAction.exitApp:
          SystemNavigator.pop();
          return KeyEventResult.handled;
        case TvKeyAction.toggleDrawer:
        case TvKeyAction.togglePlayPause:
        case TvKeyAction.seekBack:
        case TvKeyAction.seekForward:
        case TvKeyAction.toggleControls:
        case TvKeyAction.none:
          break;
      }
    }
    return KeyEventResult.ignored;
  }

  Widget _tvBuild() {
    final shellBanner = _xtreamShellBanner();
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: _tvOnBackInvoked,
      child: Scaffold(
        backgroundColor: NetColors.background,
        resizeToAvoidBottomInset: false,
        body: Focus(
          autofocus: true,
          onKeyEvent: _tvShellKey,
          child: Stack(
            children: [
              Column(
                children: [
                  shellBanner,
                  Expanded(child: _tvBody()),
                ],
              ),
              // Always-visible hamburger, top-LEFT (explicit left,
              // not directional — RTL would mirror it to the right).
              Positioned(
                left: 16,
                top: 16,
                child: Focus(
                  focusNode: _tvHamburgerNode,
                  child: GestureDetector(
                    onTap: _openTvDrawer,
                    child: Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(
                        Icons.menu_rounded,
                        color: Colors.white,
                        size: 30,
                      ),
                    ),
                  ),
                ),
              ),
              if (_tvDrawerOpen)
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  child: TvSidebar(
                    activeIndex: _tabIndex,
                    onNavigate: (i) {
                      _closeTvDrawer();
                      _setTab(i);
                    },
                    onOpenContinue: () {
                      _closeTvDrawer();
                      _openContinue();
                    },
                    onOpenDownloads: () {
                      _closeTvDrawer();
                      _openDownloads();
                    },
                    onOpenSettings: () {
                      _closeTvDrawer();
                      _openSettings();
                    },
                    onClose: _closeTvDrawer,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// TV tabs: same data states as [_body]/[_xtreamBody] (loading,
  /// syncing, error) but TV tab widgets and no bottom nav.
  Widget _tvBody() {
    if (_isXtream) return _tvXtreamBody();
    if (_loading) {
      return _loadingView('عم جيب التصنيفات...');
    }
    if (_error != null) {
      return _errorView(
        message: _error!,
        onRetry: _load,
        credentialsError: _credentialsError,
      );
    }
    return _tvTabs();
  }

  Widget _tvXtreamBody() {
    final db = _dbLibrary!;
    if (_loading || !db.listsLoaded) {
      return _loadingView('عم جيب التصنيفات...');
    }
    if (!db.hasLists) {
      if (db.syncing) {
        return _syncingView(db);
      }
      return _errorView(
        message: db.authFailed
            ? 'بيانات الدخول غلط — سجّل دخول من جديد'
            : db.saveFailed
                ? 'تم تحميل البيانات بس تعذّر حفظها على الجهاز — جرّب إعادة المحاولة'
                : 'السيرفر ما عم يرد حالياً — استنى 60 ثانية وجرّب بعدين',
        onRetry: _refreshLists,
        credentialsError: db.authFailed,
      );
    }
    return _tvTabs();
  }

  Widget _tvTabs() {
    return IndexedStack(
      index: _tabIndex,
      children: [
        TvHomeTab(
          library: _isXtream ? null : _library,
          dbLibrary: _dbLibrary,
          onOpenMovie: _openMovie,
          onOpenSeries: _openSeries,
          onLeftEdge: _openTvDrawer,
        ),
        TvSearchTab(
          library: _isXtream ? null : _library,
          dbLibrary: _dbLibrary,
          onOpenMovie: _openMovie,
          onOpenSeries: _openSeries,
          onLeftEdge: _openTvDrawer,
        ),
        TvGridTab(
          library: _isXtream ? null : _library,
          dbLibrary: _dbLibrary,
          isSeries: false,
          onOpenMovie: _openMovie,
          onOpenSeries: _openSeries,
          allYears: _allYears,
          onLeftEdge: _openTvDrawer,
        ),
        TvGridTab(
          library: _isXtream ? null : _library,
          dbLibrary: _dbLibrary,
          isSeries: true,
          onOpenMovie: _openMovie,
          onOpenSeries: _openSeries,
          allYears: _allYears,
          onLeftEdge: _openTvDrawer,
        ),
        TvLiveTab(
          library: _isXtream ? null : _library,
          dbLibrary: _dbLibrary,
          onPlay: _openPlayer,
          onOpenChannelFullscreen: _openChannelFullscreen,
          onLeftEdge: _openTvDrawer,
        ),
        TvFavoritesTab(
          favorites: _favorites,
          onOpenMovie: _openMovie,
          onOpenSeries: _openSeries,
          onLeftEdge: _openTvDrawer,
        ),
      ],
    );
  }

  Future<void> _switchAccount(int index) async {
    if (index == _activeIndex || index < 0 || index >= _accounts.length) {
      return;
    }
    await CredStorage.setActive(index);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => HomeScreen(account: _accounts[index].toSource()),
      ),
    );
  }

  Future<void> _removeAccount(int index) async {
    if (_accounts.length <= 1) return;
    final account = _accounts[index];
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('حذف الحساب'),
        content: Text('بدك تحذف حساب ${account.label}؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    await _service.clearCache(account.toSource());
    await CredStorage.removeAccount(index);
    if (!mounted) return;
    final remaining = await CredStorage.loadAll();
    if (!mounted) return;
    if (remaining.isEmpty) {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const LoginScreen()),
        (_) => false,
      );
      return;
    }
    final active = await CredStorage.activeIndex();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => HomeScreen(
          account: remaining[active.clamp(0, remaining.length - 1)]
              .toSource(),
        ),
      ),
    );
  }

  Future<void> _logout() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('تسجيل الخروج'),
        content: const Text('بدك تسجّل خروج من هاد الحساب؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('تسجيل الخروج'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    // Logout clears the CURRENT account only (v1.4).
    await _service.clearCache(widget.account);
    await CredStorage.removeAccount(_activeIndex);
    if (!mounted) return;
    final remaining = await CredStorage.loadAll();
    if (!mounted) return;
    if (remaining.isEmpty) {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const LoginScreen()),
        (_) => false,
      );
      return;
    }
    final active = await CredStorage.activeIndex();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => HomeScreen(
          account:
              remaining[active.clamp(0, remaining.length - 1)].toSource(),
        ),
      ),
    );
  }

  void _openPlayer(PlayableItem item) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          item: item,
          source: widget.account,
          format: _settings.streamFormat,
          tvMode: _isTv,
        ),
      ),
    );
  }

  /// v3.0.2 item 4d — the channel panel's fullscreen button: the
  /// panel player is already stopped by the time this runs (the
  /// tab closes the panel first), so the full player takes the
  /// single connection cleanly. The resolved EPG id + the DB query
  /// are passed through so the in-player EPG button shows real
  /// data instead of the no-data line (M3U: no EPG, both stay null).
  void _openChannelFullscreen(Channel channel, String epgChannelId) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          item: channel.toPlayableItem(),
          source: widget.account,
          format: _settings.streamFormat,
          epgChannelId: epgChannelId.isEmpty ? null : epgChannelId,
          epgQuery:
              _dbLibrary != null ? dbEpgQuery(_dbLibrary!.db) : null,
          tvMode: _isTv,
        ),
      ),
    );
  }

  /// v3.0 — a movie tap opens the detail screen (poster hero,
  /// OMDb meta, resume). The detail screen owns playback.
  void _openMovie(Movie movie) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MovieDetailScreen(
          movie: movie,
          source: widget.account,
          format: _settings.streamFormat,
          favorites: _favorites ?? MemoryFavorites(),
          ratings: _ratings,
          resumeStore: _resumeStore,
          // v3.1.0 — same-title candidates for the honest
          // quality picker (grouped only when the panel really
          // lists the title twice with quality tags).
          findVariants: _dbLibrary == null
              ? null
              : (baseTitle) => _dbLibrary!.searchMovies(baseTitle),
        ),
      ),
    );
  }

  /// v3.1.0 — Downloads screen (drawer entry "التحميلات").
  void _openDownloads() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DownloadsScreen(
          source: widget.account,
          format: _settings.streamFormat,
        ),
      ),
    );
  }

  Future<void> _openSeries(SeriesItem series) async {
    var toOpen = series;
    if (_isXtream && _dbLibrary != null) {
      // Episodes come from the DB first (one network request only
      // on a miss) — the detail screen then shows them immediately
      // instead of fetching itself. SeriesDetailScreen still
      // fetches via XtreamService directly when the series it gets
      // has no episodes (e.g. this pre-fetch failed), so the
      // fallback stays working.
      try {
        toOpen = await _dbLibrary!.episodesFor(series);
      } catch (_) {
        // Fall through with the unloaded series: the detail screen
        // shows its own loading/error state.
      }
    }
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SeriesDetailScreen(
          series: toOpen,
          source: widget.account,
          format: _settings.streamFormat,
          favorites: _favorites ?? MemoryFavorites(),
          ratings: _ratings,
          resumeStore: _resumeStore,
        ),
      ),
    );
  }

  /// M3U path only.
  void _openCategory(LazyCategory category) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CategoryScreen(
          library: _library,
          category: category,
          onPlay: _openPlayer,
          // v3.0.2 item 4 — a channel tap here opens the full
          // player with the stored EPG id (usually '' on M3U, so
          // the in-player EPG params stay null), exactly like
          // the Channels tab's fullscreen handover.
          onPlayChannel: _openChannelFullscreen,
          onOpenSeries: _openSeries,
          onOpenMovie: _openMovie,
        ),
      ),
    );
  }

  /// Xtream path only.
  void _openDbCategory(XtreamCategory category, CategoryKind kind) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DbCategoryScreen(
          dbLibrary: _dbLibrary!,
          category: category,
          kind: kind,
          onPlay: _openPlayer,
          // v3.0.2 item 4 — a channel tap here opens the full
          // player with the resolved EPG id, exactly like the
          // Channels tab's fullscreen handover.
          onPlayChannel: _openChannelFullscreen,
          onOpenSeries: _openSeries,
          onOpenMovie: _openMovie,
        ),
      ),
    );
  }

  /// v3.0 shell: no AppBar (the home tab owns its sticky top row
  /// with the search box + morph button); the drawer slides from
  /// the LEFT (endDrawer in RTL) with exactly 8 items; the custom
  /// 6-item bottom nav fades + slides out on scroll down and back
  /// in on scroll up, and hides while the drawer is open
  /// (prototype rounds 2, 9–12). Scroll notifications from any tab
  /// drive the morph state (gear → hamburger past 50 px) and the
  /// nav hide (past 90 px, scrolling down).
  @override
  Widget build(BuildContext context) {
    // v3.0.5 — TV shell (see [_tvBuild]); phone layout below is
    // untouched.
    if (_isTv) return _tvBuild();
    // v3.0.1 fix 2 — the Xtream sync banner (if any) is computed
    // here and rendered in the shell, directly above the bottom
    // nav, so it can never collide with the status bar.
    final shellBanner = _xtreamShellBanner();
    // v3.0.4 — double-back-to-exit (see [_onBackInvoked]): the
    // home root never pops on a single back press.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: _onBackInvoked,
      child: Scaffold(
        key: _scaffoldKey,
      // v3.0.1 fix 5 — the keyboard overlays the body instead of
      // resizing it, so the heavy home scroll view does not
      // re-layout mid-animation (that re-layout is what made the
      // keyboard open/close slowly). Search-results scrollables
      // end with a V3KeyboardBottomSpacer that owns the viewInsets
      // read instead; the bottom nav being covered by the keyboard
      // is expected.
      resizeToAvoidBottomInset: false,
      backgroundColor: NetColors.background,
      endDrawer: _AppDrawer(
        activeIndex: _tabIndex,
        onNavigate: (i) {
          Navigator.of(context).pop();
          _setTab(i);
        },
        onOpenContinue: () {
          Navigator.of(context).pop();
          _openContinue();
        },
        onOpenDownloads: () {
          Navigator.of(context).pop();
          _openDownloads();
        },
        onOpenSettings: () {
          Navigator.of(context).pop();
          _openSettings();
        },
      ),
      onEndDrawerChanged: (open) {
        // v3.0.4 — opening the drawer resets the double-back
        // timer (a stale first press must never exit the app).
        if (open) _lastBackPress = null;
        // While the drawer is open the bottom nav disappears
        // (prototype round 2); it returns when the drawer closes.
        if (open != _navHidden) setState(() => _navHidden = open);
      },
      body: Stack(
        children: [
          NotificationListener<ScrollNotification>(
            onNotification: (n) {
              if (n is ScrollUpdateNotification) {
                final offset = n.metrics.pixels;
                final scrolled = morphShowsHamburger(offset);
                var hidden = _navHidden;
                if (navShouldHide(offset: offset, previousOffset: _lastScrollOffset)) {
                  hidden = true;
                } else if (navShouldShow(offset: offset, previousOffset: _lastScrollOffset)) {
                  hidden = false;
                }
                _lastScrollOffset = offset;
                if (scrolled != _scrolled || hidden != _navHidden) {
                  setState(() {
                    _scrolled = scrolled;
                    _navHidden = hidden;
                  });
                }
              }
              return false;
            },
            child: _body(),
          ),
          PositionedDirectional(
            bottom: 0,
            start: 0,
            end: 0,
            child: AnimatedSlide(
              offset: _navHidden ? const Offset(0, 1.2) : Offset.zero,
              duration: const Duration(milliseconds: 350),
              curve: Curves.ease,
              child: AnimatedOpacity(
                opacity: _navHidden ? 0 : 1,
                duration: const Duration(milliseconds: 350),
                curve: Curves.ease,
                // v3.0.1 fix 2 — the banner (if any) sits directly
                // above the nav with no gap, inside the SAME slide
                // + fade wrappers, so it slides/fades together with
                // the nav on scroll and hides while the drawer is
                // open. The nav's own SafeArea padding stays at the
                // bottom; the banner sits above the nav widget.
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    shellBanner,
                    _bottomNav(),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  /// v3.1.3 — the morph button is always the hamburger, so it
  /// always opens the drawer. Settings lives only in the drawer
  /// (last item); there is no direct settings button anymore.
  void _onMorphTap() {
    _scaffoldKey.currentState?.openEndDrawer();
  }

  void _openContinue() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ContinueScreen(
          resumeStore: _resumeStore ?? MemoryResumeStore(),
          source: widget.account,
          format: _settings.streamFormat,
          onOpenSeries: _openSeries,
        ),
      ),
    );
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(
          account: widget.account,
          accountInfo: _accountInfo,
          loadingAccountInfo: _loadingAccountInfo,
          onRefreshAccountInfo: _loadAccountInfo,
          accounts: _accounts,
          activeIndex: _activeIndex,
          onSwitchAccount: _switchAccount,
          onRemoveAccount: _removeAccount,
          onAddAccount: () {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => const LoginScreen(addMode: true),
              ),
            );
          },
          settings: _settings,
          onSettingsChanged: _updateSettings,
          onRefresh: _refreshLists,
          onClearCache: _clearCache,
          onLogout: _logout,
          onAccountsChanged: () async {
            final accounts = await CredStorage.loadAll();
            final active = await CredStorage.activeIndex();
            if (!mounted) return;
            setState(() {
              _accounts = accounts;
              _activeIndex = accounts.isEmpty
                  ? 0
                  : active.clamp(0, accounts.length - 1);
            });
          },
          ratingsService: _ratings,
        ),
      ),
    );
  }

  /// v3.0.1 fix 2 — the Xtream sync banner for the shell, rendered
  /// directly above the bottom nav (see [build]). Xtream-only:
  /// M3U accounts have no banner here ([_dbLibrary] is null).
  /// Same conditions as the old top-of-screen banner: only once
  /// the tabs are actually showing (lists loaded + non-empty);
  /// while the DB is empty the full-screen syncing/error views
  /// speak instead, so no banner is shown then. Returns
  /// [SizedBox.shrink] when there is no banner, so the shell
  /// Column needs no null check. The retry button still calls
  /// [_refreshLists] (via [_syncFailedBanner]).
  Widget _xtreamShellBanner() {
    final db = _dbLibrary;
    if (db == null || !db.listsLoaded || !db.hasLists) {
      return const SizedBox.shrink();
    }
    switch (xtreamBannerKind(
      isXtream: true,
      syncing: db.syncing,
      hasFailedLists: db.syncFailedLists.isNotEmpty,
      authFailed: db.authFailed,
    )) {
      case XtreamBannerKind.progress:
        return _syncProgressBanner(db);
      case XtreamBannerKind.failed:
        return _syncFailedBanner();
      case XtreamBannerKind.credentials:
        return _syncFailedBanner(credentialsError: true);
      case XtreamBannerKind.none:
        return const SizedBox.shrink();
    }
  }

  /// Custom 6-item bottom nav (prototype: exactly 6, minimal
  /// distinct icons, orange when selected). The labels match the
  /// drawer destinations; Channels is the eye icon.
  Widget _bottomNav() {
    const items = [
      (Icons.home_rounded, 'الرئيسية'),
      (Icons.search_rounded, 'بحث'),
      (Icons.movie_rounded, 'الأفلام'),
      (Icons.tv_rounded, 'المسلسلات'),
      (Icons.remove_red_eye_rounded, 'القنوات'),
      (Icons.favorite_rounded, 'المفضلة'),
    ];
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xF7101010),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
      ),
      padding: EdgeInsets.fromLTRB(
        6,
        10,
        6,
        14 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Row(
        children: [
          for (var i = 0; i < items.length; i++)
            Expanded(
              child: InkWell(
                onTap: () => _setTab(i),
                borderRadius: BorderRadius.circular(12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      items[i].$1,
                      size: 24,
                      color: i == _tabIndex
                          ? NetColors.accent
                          : Colors.grey.shade500,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      items[i].$2,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: i == _tabIndex
                            ? NetColors.accent
                            : Colors.grey.shade500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _body() {
    if (_isXtream) return _xtreamBody();
    if (_loading) {
      return _loadingView('عم جيب التصنيفات...');
    }
    if (_error != null) {
      return _errorView(
        message: _error!,
        onRetry: _load,
        credentialsError: _credentialsError,
      );
    }
    final tabs = IndexedStack(
      index: _tabIndex,
      children: [
        HomeTab(
          library: _library,
          onNavigate: (i) => _setTab(i),
          onPlay: _openPlayer,
          onOpenSeries: _openSeries,
          onOpenMovie: _openMovie,
          onOpenCategory: _openCategory,
          morphHamburger: _scrolled,
          onMorphTap: _onMorphTap,
          ratings: _ratings,
          favorites: _favorites,
          resumeStore: _resumeStore,
          onOpenContinue: _openContinue,
        ),
        SearchTab(
          library: _library,
          onOpenMovie: _openMovie,
          onOpenSeries: _openSeries,
          ratings: _ratings,
          morphHamburger: _scrolled,
          onMorphTap: _onMorphTap,
          allYears: _allYears,
        ),
        MoviesTab(
          library: _library,
          onOpenMovie: _openMovie,
          onOpenCategory: _openCategory,
          ratings: _ratings,
          favorites: _favorites,
          morphHamburger: _scrolled,
          onMorphTap: _onMorphTap,
          allYears: _allYears,
        ),
        SeriesTab(
          library: _library,
          onOpenSeries: _openSeries,
          onOpenCategory: _openCategory,
          ratings: _ratings,
          favorites: _favorites,
          morphHamburger: _scrolled,
          onMorphTap: _onMorphTap,
          allYears: _allYears,
        ),
        LiveTab(
          library: _library,
          onPlay: _openPlayer,
          onOpenCategory: _openCategory,
          onOpenChannelFullscreen: _openChannelFullscreen,
          format: _settings.streamFormat,
          visible: _tabIndex == 4,
          morphHamburger: _scrolled,
          onMorphTap: _onMorphTap,
        ),
        FavoritesTab(
          favorites: _favorites,
          onOpenMovie: _openMovie,
          onOpenSeries: _openSeries,
          ratings: _ratings,
        ),
      ],
    );
    final banners = <Widget>[];
    if (_library.isPartial) {
      banners.add(_partialBanner());
    } else if (_library.isStale) {
      banners.add(_staleBanner());
    }
    if (_library.listsFailed && _library.hasAnyData) {
      banners.add(_listsFailedBanner());
    }
    if (banners.isEmpty) return tabs;
    return Column(
      children: [
        ...banners,
        Expanded(child: tabs),
      ],
    );
  }

  /// Xtream body (v2.0): the UI paints as soon as the DB has been
  /// read ([DbLibrary.listsLoaded]) — NEVER blocked on the sync.
  /// A running sync / failed lists show as a thin banner above the
  /// bottom nav (shell, v3.0.1 fix 2 — NOT at the top here, where
  /// it collided with the status bar); an empty DB shows an honest
  /// syncing state with progress (no cancel — the burst cannot be
  /// cancelled mid-flight, it just runs in the background); a
  /// finished sync with nothing on disk shows the error screen
  /// with a retry.
  Widget _xtreamBody() {
    final db = _dbLibrary!;
    if (_loading || !db.listsLoaded) {
      return _loadingView('عم جيب التصنيفات...');
    }
    if (!db.hasLists) {
      if (db.syncing) {
        return _syncingView(db);
      }
      return _errorView(
        message: db.authFailed
            ? 'بيانات الدخول غلط — سجّل دخول من جديد'
            : db.saveFailed
                ? 'تم تحميل البيانات بس تعذّر حفظها على الجهاز — جرّب إعادة المحاولة'
                : 'السيرفر ما عم يرد حالياً — استنى 60 ثانية وجرّب بعدين',
        onRetry: _refreshLists,
        credentialsError: db.authFailed,
      );
    }
    final tabs = IndexedStack(
      index: _tabIndex,
      children: [
        HomeTab(
          dbLibrary: db,
          onNavigate: (i) => _setTab(i),
          onPlay: _openPlayer,
          onOpenSeries: _openSeries,
          onOpenMovie: _openMovie,
          onOpenDbCategory: _openDbCategory,
          morphHamburger: _scrolled,
          onMorphTap: _onMorphTap,
          ratings: _ratings,
          favorites: _favorites,
          resumeStore: _resumeStore,
          onOpenContinue: _openContinue,
        ),
        SearchTab(
          dbLibrary: db,
          onOpenMovie: _openMovie,
          onOpenSeries: _openSeries,
          ratings: _ratings,
          morphHamburger: _scrolled,
          onMorphTap: _onMorphTap,
          allYears: _allYears,
        ),
        MoviesTab(
          dbLibrary: db,
          onOpenMovie: _openMovie,
          onOpenDbCategory: _openDbCategory,
          ratings: _ratings,
          favorites: _favorites,
          morphHamburger: _scrolled,
          onMorphTap: _onMorphTap,
          allYears: _allYears,
        ),
        SeriesTab(
          dbLibrary: db,
          onOpenSeries: _openSeries,
          onOpenDbCategory: _openDbCategory,
          ratings: _ratings,
          favorites: _favorites,
          morphHamburger: _scrolled,
          onMorphTap: _onMorphTap,
          allYears: _allYears,
        ),
        LiveTab(
          dbLibrary: db,
          onPlay: _openPlayer,
          onOpenDbCategory: _openDbCategory,
          onOpenChannelFullscreen: _openChannelFullscreen,
          format: _settings.streamFormat,
          visible: _tabIndex == 4,
          morphHamburger: _scrolled,
          onMorphTap: _onMorphTap,
        ),
        FavoritesTab(
          favorites: _favorites,
          onOpenMovie: _openMovie,
          onOpenSeries: _openSeries,
          ratings: _ratings,
        ),
      ],
    );
    // v3.0.1 fix 2 — no banners here anymore: the sync progress /
    // failed banner lives in the shell, directly above the bottom
    // nav (see [_xtreamShellBanner]).
    return tabs;
  }

  Widget _loadingView(String message) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: NetColors.accent),
            const SizedBox(height: 16),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: NetColors.text),
            ),
          ],
        ),
      ),
    );
  }

  Widget _errorView({
    required String message,
    required VoidCallback onRetry,
    bool credentialsError = false,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_rounded,
              size: 56,
              color: Colors.grey.shade600,
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 15, color: NetColors.text),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: onRetry,
              style: FilledButton.styleFrom(
                backgroundColor: NetColors.accent,
                foregroundColor: NetColors.onAccent,
              ),
              child: const Text('إعادة المحاولة'),
            ),
            if (credentialsError) ...[
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () {
                  Navigator.of(context).pushAndRemoveUntil(
                    MaterialPageRoute(
                      builder: (_) => const LoginScreen(),
                    ),
                    (_) => false,
                  );
                },
                child: const Text('تسجيل الدخول من جديد'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// First run with an empty DB (Xtream): the sync is running and
  /// there is nothing to show yet. Honest progress, no cancel
  /// button — the burst cannot be cancelled mid-flight; it runs in
  /// the background and the categories paint the moment they land.
  Widget _syncingView(DbLibrary db) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: NetColors.accent),
            const SizedBox(height: 16),
            Text(
              'جارٍ تحديث المكتبة… ${db.syncDone.clamp(0, db.syncTotal)} من ${db.syncTotal}',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 15,
                color: NetColors.text,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'أول مزامنة بياخد وقت — التصنيفات رح تطلع لحالها لما توصل، لا تسكّر التطبيق',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: NetColors.subtext),
            ),
          ],
        ),
      ),
    );
  }

  /// Thin non-blocking sync progress above the tabs (Xtream):
  /// the user keeps browsing what is already on disk while the
  /// burst finishes behind them.
  Widget _syncProgressBanner(DbLibrary db) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      color: NetColors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LinearProgressIndicator(
            value: db.syncTotal > 0 ? (db.syncDone / db.syncTotal).clamp(0.0, 1.0) : 0,
            color: NetColors.accent,
            backgroundColor: NetColors.placeholder,
          ),
          const SizedBox(height: 6),
          Text(
            'جارٍ تحديث المكتبة… ${db.syncDone.clamp(0, db.syncTotal)} من ${db.syncTotal}',
            style: const TextStyle(color: NetColors.subtext, fontSize: 12),
          ),
        ],
      ),
    );
  }

  /// Some lists failed in the last sync but there is data on disk
  /// (Xtream): show the saved lists, with a retry for the rest.
  /// Shown above the tabs when the last sync left some lists
  /// incomplete (Xtream path). With saved data on disk the user
  /// keeps browsing it; the banner just offers a retry — unless
  /// the failure was bad credentials, in which case retrying can
  /// never succeed and the banner offers re-login instead.
  Widget _syncFailedBanner({bool credentialsError = false}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: NetColors.surface,
      child: Row(
        children: [
          Icon(
            Icons.info_outline_rounded,
            color: NetColors.accent,
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              credentialsError
                  ? 'بيانات الدخول غلط — سجّل دخول من جديد'
                  : 'تعذّر تحديث بعض التصنيفات — عم نعرض القائمة المحفوظة',
              style: const TextStyle(color: NetColors.text, fontSize: 13),
            ),
          ),
          const SizedBox(width: 8),
          if (credentialsError)
            OutlinedButton(
              onPressed: () {
                Navigator.of(context).pushAndRemoveUntil(
                  MaterialPageRoute(
                    builder: (_) => const LoginScreen(),
                  ),
                  (_) => false,
                );
              },
              style: OutlinedButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                foregroundColor: NetColors.accent,
                side: BorderSide(color: NetColors.accent),
              ),
              child: const Text('تسجيل الدخول من جديد'),
            )
          else
            FilledButton(
              onPressed: _refreshLists,
              style: FilledButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                backgroundColor: NetColors.accent,
                foregroundColor: NetColors.onAccent,
              ),
              child: const Text('إعادة المحاولة'),
            ),
        ],
      ),
    );
  }

  /// The M3U list is incomplete (v1.5 partial download): the entries
  /// that arrived are shown, with a button to re-download.
  /// M3U path only — the Xtream path never downloads an M3U.
  Widget _partialBanner() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: const Color(0xFFFEF3C7),
      child: Row(
        children: [
          const Icon(
            Icons.warning_amber_rounded,
            color: Color(0xFFB45309),
            size: 20,
          ),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'القائمة ناقصة — التحميل ما اكتمل، والقنوات المعروضة هي يلي وصلت بس',
              style: TextStyle(color: Color(0xFF92400E), fontSize: 13),
            ),
          ),
          const SizedBox(width: 8),
          _library.m3uResuming
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : FilledButton(
                  onPressed: () => _library.resumeM3uDownload(),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('إكمال التحميل'),
                ),
        ],
      ),
    );
  }

  Widget _staleBanner() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: const Color(0xFFFEF3C7),
      child: const Row(
        children: [
          Icon(
            Icons.warning_amber_rounded,
            color: Color(0xFFB45309),
            size: 20,
          ),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'القائمة قديمة — حدّثها يدوياً من زر التحديث لما بدك',
              style: TextStyle(color: Color(0xFF92400E), fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Widget _listsFailedBanner() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: const Color(0xFFE0F2FE),
      child: Row(
        children: [
          const Icon(
            Icons.info_outline_rounded,
            color: Color(0xFF0369A1),
            size: 20,
          ),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'تعذّر تحديث التصنيفات — عم نعرض القائمة المحفوظة',
              style: TextStyle(color: Color(0xFF0C4A6E), fontSize: 13),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: _refreshLists,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('إعادة المحاولة'),
          ),
        ],
      ),
    );
  }
}


/// Side drawer (v3.0, prototype round 2): slides from the LEFT
/// (endDrawer in RTL — the hamburger sits top-left). Navigation
/// ONLY, exactly 8 items in the user's order plus the v3.1.0
/// Downloads entry just before Settings (Settings stays last).
/// Glassy dark panel, rounded content-facing corners, icon chips
/// (38 px, orange tint when active). No logo anywhere. While it
/// is open the bottom nav hides (the shell handles that via
/// onEndDrawerChanged).
class _AppDrawer extends StatelessWidget {
  final int activeIndex;
  final ValueChanged<int> onNavigate;
  final VoidCallback onOpenContinue;
  final VoidCallback onOpenDownloads;
  final VoidCallback onOpenSettings;

  const _AppDrawer({
    required this.activeIndex,
    required this.onNavigate,
    required this.onOpenContinue,
    required this.onOpenDownloads,
    required this.onOpenSettings,
  });

  @override
  Widget build(BuildContext context) {
    const items = [
      (0, Icons.home_rounded, 'الرئيسية'),
      (4, Icons.remove_red_eye_rounded, 'القنوات'),
      (2, Icons.movie_rounded, 'الأفلام'),
      (3, Icons.tv_rounded, 'المسلسلات'),
      (1, Icons.search_rounded, 'بحث شامل'),
      (5, Icons.favorite_rounded, 'المفضلة'),
    ];
    final drawerWidth = MediaQuery.sizeOf(context).width * 0.78;
    return Drawer(
      width: drawerWidth > 330 ? 330 : drawerWidth,
      backgroundColor: const Color(0xE0111111),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadiusDirectional.only(
          topStart: Radius.circular(26),
          bottomStart: Radius.circular(26),
        ),
      ),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 12, 10),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'القائمة',
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w900,
                        color: NetColors.text,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                    color: NetColors.subtext,
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: NetColors.border),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                children: [
                  for (final (tab, icon, label) in items)
                    _DrawerItem(
                      icon: icon,
                      label: label,
                      active: activeIndex == tab,
                      onTap: () => onNavigate(tab),
                    ),
                  _DrawerItem(
                    icon: Icons.play_circle_fill_rounded,
                    label: 'أكمل المشاهدة',
                    active: false,
                    onTap: onOpenContinue,
                  ),
                  // v3.1.0 — Downloads, just before Settings.
                  _DrawerItem(
                    icon: Icons.download_rounded,
                    label: 'التحميلات',
                    active: false,
                    onTap: onOpenDownloads,
                  ),
                  _DrawerItem(
                    icon: Icons.settings_rounded,
                    label: 'الإعدادات',
                    active: false,
                    onTap: onOpenSettings,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DrawerItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _DrawerItem({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(
        color: active
            ? NetColors.accent.withValues(alpha: 0.12)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: active
                      ? NetColors.accent.withValues(alpha: 0.22)
                      : NetColors.placeholder,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(
                  icon,
                  size: 20,
                  color: active ? NetColors.accent : NetColors.text,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight:
                        active ? FontWeight.w800 : FontWeight.w600,
                    color: active ? NetColors.accent : NetColors.text,
                  ),
                ),
              ),
              if (active)
                Icon(
                  Icons.check_rounded,
                  size: 18,
                  color: NetColors.accent,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Shared bits
// ---------------------------------------------------------------------------

/// Search field (v1.8): dark on the browsing screens.
Widget _searchField({
  required TextEditingController controller,
  required String hint,
  required ValueChanged<String> onChanged,
  required VoidCallback onClear,
  required bool hasQuery,
}) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: TextField(
      controller: controller,
      onChanged: onChanged,
      // v3.1.13 — TV keyboard shows a search key instead of a
      // plain enter; the global unfocus fix (main.dart) covers
      // the stuck-focus trap here too.
      textInputAction: TextInputAction.search,
      style: const TextStyle(color: NetColors.text),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(color: NetColors.subtext),
        prefixIcon: const Icon(Icons.search_rounded, color: NetColors.subtext),
        suffixIcon: hasQuery
            ? IconButton(
                icon: const Icon(
                  Icons.clear_rounded,
                  color: NetColors.subtext,
                ),
                onPressed: onClear,
              )
            : null,
        filled: true,
        fillColor: NetColors.surface,
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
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
          borderSide: BorderSide(color: NetColors.accent),
        ),
      ),
    ),
  );
}

/// Static placeholder icon only (v1.6, live channels only since
/// v1.7). Channel logos are hosted on the panel, and fetching
/// 50–150 of them when a category opens is exactly the burst that
/// trips the flood block — so live channels never load network
/// images. Movies/series use [PosterImage] instead (their posters
/// are lazy, disk-cached and shown a handful at a time). [logo] is
/// kept in the signature so call sites do not change; it is
/// intentionally ignored.
Widget _logoBox(String logo, {double size = 52, IconData fallback = Icons.live_tv_rounded}) {
  return ClipRRect(
    borderRadius: BorderRadius.circular(10),
    child: Container(
      width: size,
      height: size,
      color: NetColors.placeholder,
      child: Icon(fallback, color: Colors.white70),
    ),
  );
}

/// One grid cell (v1.6, dark since v1.8): static icon + name, no
/// network image.
Widget _gridCell({
  required String name,
  required IconData icon,
  required VoidCallback onTap,
}) {
  return Card(
    margin: EdgeInsets.zero,
    elevation: 0,
    color: NetColors.surface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: const BorderSide(color: NetColors.border),
    ),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Container(
              decoration: const BoxDecoration(
                color: NetColors.placeholder,
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(14),
                ),
              ),
              child: Icon(icon, color: Colors.white70, size: 42),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 12,
                color: NetColors.text,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// One grid cell (v1.7, dark + rating since v1.8) for a
/// movie/series: poster on top, name + rating below. Posters are
/// lazy + disk-cached ([PosterImage]); a missing or failed poster
/// falls back to the static icon.
Widget _posterGridCell({
  required String name,
  required String posterUrl,
  required IconData icon,
  required VoidCallback onTap,
  double rating = 0,
}) {
  return Card(
    margin: EdgeInsets.zero,
    elevation: 0,
    color: NetColors.surface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: const BorderSide(color: NetColors.border),
    ),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              children: [
                ClipRRect(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(14),
                  ),
                  child: PosterImage(
                    url: posterUrl,
                    width: double.infinity,
                    height: double.infinity,
                    fallbackIcon: icon,
                    borderRadius: BorderRadius.zero,
                    dark: true,
                  ),
                ),
                if (hasRating(rating))
                  PositionedDirectional(
                    bottom: 6,
                    start: 6,
                    child: RatingBadge(rating: rating),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 12,
                color: NetColors.text,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// One list row (v1.7, dark + rating since v1.8) for a
/// movie/series: poster thumbnail on the side, name + group (+ IMDb
/// rating when the panel gave one), play chevron.
Widget _posterTile({
  required String name,
  required String group,
  required String posterUrl,
  required IconData icon,
  required VoidCallback onTap,
  Widget? trailing,
  double rating = 0,
}) {
  return Card(
    margin: const EdgeInsets.symmetric(vertical: 4),
    elevation: 0,
    color: NetColors.surface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: const BorderSide(color: NetColors.border),
    ),
    child: ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      leading: PosterImage(
        url: posterUrl,
        width: 48,
        height: 72,
        fallbackIcon: icon,
        dark: true,
      ),
      title: Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontWeight: FontWeight.w600,
          color: NetColors.text,
        ),
      ),
      subtitle: Row(
        children: [
          Expanded(
            child: Text(
              group,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: NetColors.subtext,
                fontSize: 12,
              ),
            ),
          ),
          if (hasRating(rating)) ...[
            const SizedBox(width: 6),
            const Icon(
              Icons.star_rounded,
              color: NetColors.star,
              size: 14,
            ),
            const SizedBox(width: 2),
            Text(
              ratingText(rating),
              style: const TextStyle(
                color: NetColors.text,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ],
      ),
      trailing: trailing ??
          Icon(
            Icons.play_circle_fill_rounded,
            color: NetColors.accent,
            size: 30,
          ),
      onTap: onTap,
    ),
  );
}



/// An item list as a list or a 3-column grid (v1.6), depending on
/// the session-wide [ItemViewPref]. [tile] builds one list row,
/// [gridTile] builds one grid cell.
/// v3.0.2 (fix 5 everywhere) — the category lists never got the
/// v3.0.1 keyboard treatment: their Scaffolds resized for the
/// keyboard (default `resizeToAvoidBottomInset: true`, so the heavy
/// list re-laid out mid-animation = the slow keyboard the user
/// reported outside Home) and their padding was fixed, so the last
/// rows hid under the open keyboard. Same treatment as the main
/// tabs now: the Scaffold overlays the keyboard instead
/// (resize disabled on both category Scaffolds) and the lists end
/// with a V3KeyboardBottomSpacer so the last row scrolls above it.
/// v3.0.3 — no viewInsets read here: the trailing
/// [V3KeyboardBottomSpacer] owns the keyboard clearance, so
/// keyboard animation frames no longer rebuild this list.
Widget _itemsView<T>({
  required List<T> items,
  required Widget Function(T item) tile,
  required Widget Function(T item) gridTile,
  required Widget empty,
}) {
  if (items.isEmpty) return empty;
  if (ItemViewPref.current == ItemView.grid) {
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        childAspectRatio: 0.72,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: items.length + 1,
      itemBuilder: (context, index) => index == items.length
          ? const V3KeyboardBottomSpacer(base: 96)
          : gridTile(items[index]),
    );
  }
  return ListView.builder(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
    itemCount: items.length + 1,
    itemBuilder: (context, index) => index == items.length
        ? const V3KeyboardBottomSpacer(base: 96)
        : tile(items[index]),
  );
}



/// Formats a count with comma thousands separators
/// (11266 → '11,266').
String _formatCount(int n) {
  final s = n.toString();
  final out = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) out.write(',');
    out.write(s[i]);
  }
  return out.toString();
}

Widget _countLabel(String text) {
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: Text(
        text,
        style: const TextStyle(color: NetColors.subtext, fontSize: 13),
      ),
    ),
  );
}

/// Shown when a category fails to load (v1.5): the server just
/// refused that one category. Offers a retry for THAT category only.
Widget _failedSectionView(String message, VoidCallback onRetry) {
  return Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.cloud_off_rounded,
            size: 52,
            color: Colors.grey.shade600,
          ),
          const SizedBox(height: 12),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 15, color: NetColors.text),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: onRetry,
            style: FilledButton.styleFrom(
              backgroundColor: NetColors.accent,
              foregroundColor: NetColors.onAccent,
            ),
            child: const Text('إعادة المحاولة'),
          ),
        ],
      ),
    ),
  );
}

Widget _pendingSectionView(String message) {
  return Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        CircularProgressIndicator(color: NetColors.accent),
        const SizedBox(height: 12),
        Text(
          message,
          style: const TextStyle(fontSize: 15, color: NetColors.text),
        ),
      ],
    ),
  );
}





// ---------------------------------------------------------------------------
// Home tab — v3.0 (agreed design, prototype rounds 1–12).
//
// - Sticky home-top row: search box + ONE morph button (gear →
//   hamburger in place on scroll > 50 px), 10 px + safe-area from
//   the top.
// - Hero carousel: 10 movies, refreshed daily (top-rated +
//   recently-added + trending; overlap allowed), foreign titles in
//   ENGLISH ONLY, durations HH:MM, NO play button (tap opens the
//   detail). The hero scrolls away and returns at the top.
// - "أكمل المشاهدة" rail: last 20 movies/series (NO live
//   channels), exact stop position, progress bar + remaining time;
//   "عرض الكل" opens the dedicated Continue Watching screen.
// - Curated rails from the DB (Xtream) / loaded categories (M3U).
// - Live home search: movies + series only, max 8 compact rows;
//   hero/rails hide while searching.
// ---------------------------------------------------------------------------

class HomeTab extends StatefulWidget {
  /// M3U path (null on the Xtream path).
  final LazyLibrary? library;

  /// Xtream path (null on the M3U path).
  final DbLibrary? dbLibrary;
  final ValueChanged<int> onNavigate;
  final ValueChanged<PlayableItem> onPlay;
  final ValueChanged<SeriesItem> onOpenSeries;
  final ValueChanged<Movie> onOpenMovie;

  /// M3U path only.
  final ValueChanged<LazyCategory>? onOpenCategory;

  /// Xtream path only.
  final void Function(XtreamCategory, CategoryKind)? onOpenDbCategory;

  /// Morph button state (owned by the shell's scroll listener).
  final bool morphHamburger;
  final VoidCallback onMorphTap;
  final RatingsService? ratings;
  final FavoritesRepository? favorites;
  final ResumeStore? resumeStore;
  final VoidCallback onOpenContinue;

  const HomeTab({
    super.key,
    this.library,
    this.dbLibrary,
    required this.onNavigate,
    required this.onPlay,
    required this.onOpenSeries,
    required this.onOpenMovie,
    this.onOpenCategory,
    this.onOpenDbCategory,
    required this.morphHamburger,
    required this.onMorphTap,
    this.ratings,
    this.favorites,
    this.resumeStore,
    required this.onOpenContinue,
  });

  @override
  State<HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<HomeTab> {
  final _searchCtrl = TextEditingController();
  String _query = '';
  Timer? _debounce;
  int _searchSeq = 0;
  bool _searching = false;
  List<Movie> _foundMovies = [];
  List<SeriesItem> _foundSeries = [];

  List<CuratedEntry> _hero = [];
  List<CuratedRail> _rails = [];
  String _railsSignature = '';

  /// v3.0.2 item 5 — ids already suggested by "ملل" this session,
  /// so the same movie is never suggested twice in a row.
  final Set<Object> _recentRandomIds = {};


  @override
  void initState() {
    super.initState();
    _loadHome();
    widget.dbLibrary?.addListener(_onDbChanged);
    widget.library?.addListener(_onDbChanged);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    widget.dbLibrary?.removeListener(_onDbChanged);
    widget.library?.removeListener(_onDbChanged);
    super.dispose();
  }

  void _onDbChanged() {
    // Rails arrive/refresh with the library; re-derive home data
    // only when the rail set actually changed (signature guard —
    // the library notifies on every sync progress tick too).
    final db = widget.dbLibrary;
    if (db != null) {
      final sig = db.rails
          .map((r) => '${r.title}:${r.entries.length}')
          .join('|');
      if (sig != _railsSignature) _loadHome();
    } else {
      _loadHome();
    }
  }

  Future<void> _loadHome() async {
    final db = widget.dbLibrary;
    if (db != null) {
      final pool = await db.db.heroPool();
      final movies = pool.where((e) => !e.isSeries).toList();
      final hero = selectHeroCarousel(movies, DateTime.now());
      if (!mounted) return;
      setState(() {
        _hero = hero;
        _rails = db.rails;
        _railsSignature = db.rails
            .map((r) => '${r.title}:${r.entries.length}')
            .join('|');
      });
      return;
    }
    // M3U path: rails + hero from the categories already loaded.
    final lib = widget.library;
    if (lib == null) return;
    final movies = <Movie>[
      for (final c in lib.vodCategories) ...c.movies,
    ];
    final series = <SeriesItem>[
      for (final c in lib.seriesCategories) ...c.series,
    ];
    final rails = buildCuratedRails(movies, series);
    final hero = selectHeroCarousel(
      [for (final m in movies) CuratedEntry.movie(m)],
      DateTime.now(),
    );
    if (!mounted) return;
    setState(() {
      _hero = hero;
      _rails = rails;
    });
  }

  void _onQueryChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      _runSearch(v.trim());
    });
    setState(() => _query = v.trim());
  }

  Future<void> _runSearch(String q) async {
    if (q.isEmpty) {
      if (mounted) {
        setState(() {
          _searching = false;
          _foundMovies = [];
          _foundSeries = [];
        });
      }
      return;
    }
    final seq = ++_searchSeq;
    setState(() => _searching = true);
    final db = widget.dbLibrary;
    List<Movie> movies;
    List<SeriesItem> series;
    if (db != null) {
      // v3.0.8 — uncapped home search: the default LIMIT 100
      // truncated broad queries (same cap the Search tab had).
      movies = await db.searchMovies(q, limit: null);
      series = await db.searchSeries(q, limit: null);
    } else {
      final lib = widget.library!;
      final lower = q.toLowerCase();
      movies = [
        for (final c in lib.vodCategories)
          ...c.movies.where((m) => m.name.toLowerCase().contains(lower)),
      ];
      series = [
        for (final c in lib.seriesCategories)
          ...c.series.where((s) => s.name.toLowerCase().contains(lower)),
      ];
    }
    if (!mounted || seq != _searchSeq) return;
    setState(() {
      _searching = false;
      _foundMovies = movies;
      _foundSeries = series;
    });
  }

  void _openEntry(CuratedEntry entry) {
    if (entry.movie != null) {
      widget.onOpenMovie(entry.movie!);
    } else if (entry.series != null) {
      widget.onOpenSeries(entry.series!);
    }
  }

  /// v3.0.3 item 5 — "ملل" on Home: genre sheet → "فاجئني" →
  /// one random MOVIE from that genre, opened in the movie detail
  /// screen (same navigation as a hero/rail tap). Xtream path:
  /// pre-randomized candidates from the DB ([DbLibrary.randomVods])
  /// + panel genres via [RatingsService.panelGenreFor]; M3U path:
  /// the old in-memory category-name match. The session set
  /// excludes already-suggested movies until the pool is exhausted.
  /// 'عشوائي' needs no genre data, so it works even when the panel
  /// genre lookup fails.
  Future<void> _onRandomPressed() async {
    final genre = await showRandomGenreSheet(context);
    if (genre == null || !mounted) return;
    final db = widget.dbLibrary;
    Movie? pick;
    if (db != null) {
      final candidates = await db.randomVods();
      if (!mounted) return;
      pick = await pickRandomPanelTitle<Movie>(
        candidates: candidates,
        idOf: movieKey,
        genre: genre,
        genreOf: (m) async {
          final ratings = widget.ratings;
          if (ratings == null) return null;
          return ratings.panelGenreFor(
            kind: 'movie',
            itemId: m.streamId.toString(),
          );
        },
        recentIds: _recentRandomIds,
      );
    } else {
      final movies = [
        for (final c in widget.library!.vodCategories) ...c.movies,
      ];
      pick = pickRandomSession(
        moviesOfGenre(movies, genre),
        idOf: movieKey,
        recentIds: _recentRandomIds,
      );
    }
    if (pick == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            genre == randomAnyGenre
                ? 'جرّب مرة تانية'
                : 'ما في أفلام بتصنيف $genre',
          ),
        ),
      );
      return;
    }
    widget.onOpenMovie(pick);
  }

  @override
  Widget build(BuildContext context) {
    final searching = _query.isNotEmpty;
    final topPad = MediaQuery.paddingOf(context).top;
    return CustomScrollView(
      slivers: [
        SliverPersistentHeader(
          pinned: true,
          delegate: _HomeTopDelegate(
            topPad: topPad,
            searchCtrl: _searchCtrl,
            onQueryChanged: _onQueryChanged,
            onClear: () {
              _searchCtrl.clear();
              _onQueryChanged('');
            },
            morphHamburger: widget.morphHamburger,
            onMorphTap: widget.onMorphTap,
            onRandomTap: _onRandomPressed,
            accent: NetColors.accent,
          ),
        ),
        if (searching) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 6),
              child: Text(
                _searching
                    ? 'عم نبحث...'
                    : _foundMovies.length + _foundSeries.length == 0
                        ? 'ما في نتائج لـ "$_query"'
                        // v3.0.8 — true match count across both sections.
                        : 'نتائج البحث عن "$_query" — ${_foundMovies.length + _foundSeries.length} نتيجة',
                style: const TextStyle(
                  color: NetColors.subtext,
                  fontSize: 13,
                ),
              ),
            ),
          ),
          Builder(
            builder: (context) {
              // v3.0.8 — separate sections, no shared cap.
              final movieRows = _movieRows();
              final seriesRows = _seriesRows();
              final rows = <Widget>[
                if (movieRows.isNotEmpty) ...[
                  _sectionHeader('الأفلام (${movieRows.length})'),
                  ...movieRows,
                ],
                if (seriesRows.isNotEmpty) ...[
                  _sectionHeader('المسلسلات (${seriesRows.length})'),
                  ...seriesRows,
                ],
              ];
              return SliverList.builder(
                itemCount: rows.length,
                itemBuilder: (context, i) => rows[i],
              );
            },
          ),
        ] else ...[
          if (_hero.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 14),
                child: HeroCarousel(
                  entries: _hero,
                  ratings: widget.ratings,
                  onOpen: _openEntry,
                ),
              ),
            ),
          SliverToBoxAdapter(child: _continueRail()),
          for (final rail in _rails)
            SliverToBoxAdapter(
              child: RailSection(
                title: rail.title,
                onShowAll: () => widget.onNavigate(
                  rail.entries.every((e) => e.isSeries) ? 3 : 2,
                ),
                cards: [
                  for (final e in rail.entries)
                    V3PosterCard(
                      name: e.name,
                      posterUrl: e.posterUrl,
                      panelRating: e.rating,
                      year: releaseYearFromTitle(e.name),
                      ratings: widget.ratings,
                      onTap: () => _openEntry(e),
                    ),
                ],
              ),
            ),
        ],
        // Bottom clearance so the last row never hides under the nav.
        // v3.0.3 — the spacer owns the only viewInsets read in this
        // tab, so keyboard animation frames no longer rebuild the
        // heavy scroll view (v3.0.2 keyboard regression).
        const SliverToBoxAdapter(
          child: V3KeyboardBottomSpacer(base: 96),
        ),
      ],
    );
  }

  /// Compact search rows, sectioned (v3.0.8): no shared cap — the
  /// old single list broke at 8 rows with movies looped first, so
  /// 8+ matching movies crowded out every series row. 42×63 thumb,
  /// title, ★ rating • year • kind.
  List<Widget> _movieRows() {
    return [
      for (final m in _foundMovies)
        _CompactRow(
          name: m.name,
          posterUrl: m.logo,
          panelRating: m.rating,
          year: releaseYearFromTitle(m.name),
          kindLabel: 'فيلم',
          ratings: widget.ratings,
          onTap: () => widget.onOpenMovie(m),
        ),
    ];
  }

  List<Widget> _seriesRows() {
    return [
      for (final s in _foundSeries)
        _CompactRow(
          name: s.name,
          posterUrl: s.logo,
          panelRating: s.rating,
          year: releaseYearFromTitle(s.name),
          kindLabel: 'مسلسل',
          ratings: widget.ratings,
          onTap: () => widget.onOpenSeries(s),
        ),
    ];
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 2),
      child: Text(
        title,
        style: const TextStyle(
          color: NetColors.subtext,
          fontSize: 13,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  /// "أكمل المشاهدة" rail (last 20, movies/series only — never
  /// live). A fresh future per build keeps it current when the
  /// user comes back from the player/detail screens; the query is
  /// a tiny local SQLite read.
  Widget _continueRail() {
    final store = widget.resumeStore;
    if (store == null) return const SizedBox.shrink();
    return FutureBuilder<List<ResumeEntry>>(
      future: store.list(limit: continueWatchingMax),
      builder: (context, snap) {
        final entries = snap.data ?? const <ResumeEntry>[];
        if (entries.isEmpty) return const SizedBox.shrink();
        return RailSection(
          title: 'أكمل المشاهدة',
          onShowAll: widget.onOpenContinue,
          cards: [
            for (final e in entries)
              ContinueWatchingCard(
                entry: e,
                onTap: () {
                  if (e.isSeries) {
                    // Resume the RIGHT episode: the detail screen
                    // re-loads the series (episodes via the panel
                    // for Xtream, from the loaded categories for
                    // M3U) and seeks to the saved position.
                    SeriesItem? full;
                    if (e.itemId.startsWith('name|')) {
                      final name = e.itemId.substring(5);
                      final lib = widget.library;
                      if (lib != null) {
                        for (final c in lib.seriesCategories) {
                          for (final s in c.series) {
                            if (s.name == name) full = s;
                          }
                        }
                      }
                    }
                    widget.onOpenSeries(
                      full ??
                          SeriesItem(
                            name: e.name,
                            group: '',
                            logo: e.cover,
                            episodes: const [],
                            seriesId: e.itemId.startsWith('name|')
                                ? null
                                : e.itemId,
                            rating: e.rating,
                            added: e.added,
                          ),
                    );
                  } else {
                    widget.onOpenMovie(
                      Movie(
                        name: e.name,
                        group: '',
                        logo: e.cover,
                        url: e.url,
                        rating: e.rating,
                        added: e.added,
                      ),
                    );
                  }
                },
              ),
          ],
        );
      },
    );
  }
}

/// Sticky home-top row (prototype round 10–12): search box +
/// ONE morph button beside it (14 px gap, same level), pinned at
/// 10 px + safe-area from the top. The button's shape comes from
/// the shell's scroll state; its tap opens Settings (gear) or the
/// drawer (hamburger).
class _HomeTopDelegate extends SliverPersistentHeaderDelegate {
  final double topPad;
  final TextEditingController searchCtrl;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onClear;
  final bool morphHamburger;
  final VoidCallback onMorphTap;
  final VoidCallback onRandomTap;

  /// v3.0.4 — the current accent: part of the rebuild comparison
  /// so the sticky header repaints its accent ring when the theme
  /// picker changes the accent (NetColors.accent is non-const now).
  final Color accent;

  _HomeTopDelegate({
    required this.topPad,
    required this.searchCtrl,
    required this.onQueryChanged,
    required this.onClear,
    required this.morphHamburger,
    required this.onMorphTap,
    required this.onRandomTap,
    required this.accent,
  });

  @override
  double get minExtent => 10 + topPad + 48;

  @override
  double get maxExtent => 10 + topPad + 48;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return Container(
      color: NetColors.background,
      padding: EdgeInsets.fromLTRB(18, 10 + topPad, 18, 0),
      // v3.0.2 — the row is pinned to exactly 48 px (the delegate's
      // min/maxExtent): the search box's intrinsic height is
      // font-dependent (~47 px in tests), and a shorter child made
      // the pinned header's layoutExtent exceed its paintExtent —
      // a SliverGeometry assert in debug. Children (44 px morph,
      // ≤ 47 px search box) always fit inside 48 px.
      child: SizedBox(
        height: 48,
        child: Row(
          children: [
            Expanded(
              child: V3SearchBox(
                controller: searchCtrl,
                hint: 'ابحث عن فيلم أو مسلسل...',
                onChanged: onQueryChanged,
                onClear: onClear,
              ),
            ),
            const SizedBox(width: 14),
            MorphButton(hamburger: morphHamburger, onTap: onMorphTap),
            // v3.0.2 item 5 — "ملل" (dice), 10 px past the morph.
            const SizedBox(width: 10),
            V3RandomButton(onTap: onRandomTap),
          ],
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(_HomeTopDelegate old) =>
      old.morphHamburger != morphHamburger ||
      old.topPad != topPad ||
      old.searchCtrl != searchCtrl ||
      old.accent != accent;
}

/// One compact search row (prototype: 42×63 thumb, title,
/// ★ rating • year • kind badge).
class _CompactRow extends StatelessWidget {
  final String name;
  final String posterUrl;
  final double panelRating;
  final int year;
  final String kindLabel;
  final RatingsService? ratings;
  final VoidCallback onTap;

  const _CompactRow({
    required this.name,
    required this.posterUrl,
    required this.panelRating,
    required this.year,
    required this.kindLabel,
    required this.ratings,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
        child: Row(
          children: [
            PosterImage(
              url: posterUrl,
              width: 42,
              height: 63,
              fallbackIcon: Icons.movie_rounded,
              dark: true,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: NetColors.text,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      FutureBuilder<double?>(
                        future: ratings?.ratingFor(
                          title: name,
                          panelRating: panelRating,
                        ),
                        initialData: displayRating(panelRating: panelRating),
                        builder: (context, snap) {
                          final r = snap.data;
                          if (r == null) return const SizedBox.shrink();
                          return Text(
                            '★ ${r.toStringAsFixed(1)}',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: NetColors.star,
                            ),
                          );
                        },
                      ),
                      if (year > 0)
                        Text(
                          '  •  $year',
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: NetColors.subtext,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 9,
                vertical: 4,
              ),
              decoration: BoxDecoration(
                color: NetColors.placeholder,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: NetColors.border),
              ),
              child: Text(
                kindLabel,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: NetColors.subtext,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}


// ---------------------------------------------------------------------------
// Search tab — smart search (design round 3): live input + type /
// rating / year / genre filters, compact rows (max 12), count
// line, recent-search chips; default view = top-rated.
// ---------------------------------------------------------------------------

class SearchTab extends StatefulWidget {
  final LazyLibrary? library;
  final DbLibrary? dbLibrary;
  final ValueChanged<Movie> onOpenMovie;
  final ValueChanged<SeriesItem> onOpenSeries;
  final RatingsService? ratings;

  /// Morph button state (owned by the shell's scroll listener —
  /// same as Home, v3.0.2 item 3).
  final bool morphHamburger;
  final VoidCallback onMorphTap;

  /// v3.0.4 — full-DB year list from the shell ([DbLibrary]
  /// distinctYears). Empty on M3U / before the shell loads it:
  /// the tab then falls back to years parsed from the loaded
  /// titles.
  final List<int> allYears;

  const SearchTab({
    super.key,
    this.library,
    this.dbLibrary,
    required this.onOpenMovie,
    required this.onOpenSeries,
    this.ratings,
    required this.morphHamburger,
    required this.onMorphTap,
    this.allYears = const [],
  });

  @override
  State<SearchTab> createState() => _SearchTabState();
}

class _SearchTabState extends State<SearchTab> {
  final _searchCtrl = TextEditingController();
  String _query = '';
  Timer? _debounce;
  SearchType _type = SearchType.all;
  RatingFilter _rating = RatingFilter.all;
  int _year = 0;
  String _genre = 'All';
  bool _searching = false;
  List<Movie> _movies = [];
  List<SeriesItem> _series = [];
  final List<String> _recent = [];

  @override
  void initState() {
    super.initState();
    _loadDefault();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadDefault() async {
    final db = widget.dbLibrary;
    List<Movie> movies;
    List<SeriesItem> series;
    if (db != null) {
      final top = await db.db.topRated(limit: 12);
      movies = [for (final e in top) if (e.movie != null) e.movie!];
      series = [for (final e in top) if (e.series != null) e.series!];
    } else {
      final lib = widget.library!;
      movies = [for (final c in lib.vodCategories) ...c.movies]
        ..sort((a, b) => b.rating.compareTo(a.rating));
      series = [for (final c in lib.seriesCategories) ...c.series]
        ..sort((a, b) => b.rating.compareTo(a.rating));
      movies = movies.take(12).toList();
      series = series.take(12).toList();
    }
    if (!mounted) return;
    setState(() {
      _movies = movies;
      _series = series;
    });
  }

  void _onQueryChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      _runSearch(v.trim());
    });
    setState(() => _query = v.trim());
  }

  Future<void> _runSearch(String q) async {
    if (q.isEmpty) {
      _loadDefault();
      return;
    }
    setState(() => _searching = true);
    final db = widget.dbLibrary;
    List<Movie> movies;
    List<SeriesItem> series;
    if (db != null) {
      // v3.0.7 — no cap: the Search tab must never truncate a
      // broad query (the old default 100 hid titles).
      movies = await db.searchMovies(q, limit: null);
      series = await db.searchSeries(q, limit: null);
    } else {
      final lib = widget.library!;
      final lower = q.toLowerCase();
      movies = [
        for (final c in lib.vodCategories)
          ...c.movies.where((m) => m.name.toLowerCase().contains(lower)),
      ];
      series = [
        for (final c in lib.seriesCategories)
          ...c.series.where((s) => s.name.toLowerCase().contains(lower)),
      ];
    }
    if (!mounted) return;
    setState(() {
      _searching = false;
      _movies = movies;
      _series = series;
    });
    if (!_recent.contains(q)) {
      setState(() {
        _recent.insert(0, q);
        if (_recent.length > 6) _recent.removeLast();
      });
    }
  }

  // v3.0.7 — movies and series build SEPARATE row lists with no
  // shared cap. The old single list broke at 12 rows with movies
  // looped first, so 12+ matching movies crowded out every series
  // row (the user-proven "house" case in the Search tab: series
  // rows could show zero even when Dr House matched).
  TabFilter get _filter => TabFilter(
        query: _query,
        rating: _rating,
        year: _year,
        genre: _genre,
      );

  List<Widget> _movieRows() {
    if (_type == SearchType.series) return const [];
    final filter = _filter;
    return [
      for (final m in _movies)
        if (tabFilterMatches(
          filter,
          name: m.name,
          group: m.group,
          panelRating: m.rating,
        ))
          _CompactRow(
            name: m.name,
            posterUrl: m.logo,
            panelRating: m.rating,
            year: releaseYearFromTitle(m.name),
            kindLabel: 'فيلم',
            ratings: widget.ratings,
            onTap: () => widget.onOpenMovie(m),
          ),
    ];
  }

  List<Widget> _seriesRows() {
    if (_type == SearchType.movies) return const [];
    final filter = _filter;
    return [
      for (final s in _series)
        if (tabFilterMatches(
          filter,
          name: s.name,
          group: s.group,
          panelRating: s.rating,
        ))
          _CompactRow(
            name: s.name,
            posterUrl: s.logo,
            panelRating: s.rating,
            year: releaseYearFromTitle(s.name),
            kindLabel: 'مسلسل',
            ratings: widget.ratings,
            onTap: () => widget.onOpenSeries(s),
          ),
    ];
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 2),
      child: Text(
        title,
        style: const TextStyle(
          color: NetColors.subtext,
          fontSize: 13,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // v3.0.7 — separate sections, no shared cap; the count is the
    // true match count across both sections.
    final movieRows = _movieRows();
    final seriesRows = _seriesRows();
    final hasResults = movieRows.isNotEmpty || seriesRows.isNotEmpty;
    // v3.0.4 — the full-DB list when the shell loaded it; the
    // result-set fallback only on M3U / before the load lands.
    final years = widget.allYears.isNotEmpty
        ? widget.allYears
        : distinctYears([
            for (final m in _movies) m.name,
            for (final s in _series) s.name,
          ]);
    if (_year != 0 && !years.contains(_year)) {
      // v3.0.4 — the chosen year dropped out of the list: reset
      // the filter instead of filtering on a year the dropdown
      // shows as "كل السنوات".
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _year != 0 && !years.contains(_year)) {
          setState(() => _year = 0);
        }
      });
    }
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
            child: Row(
              children: [
                Expanded(
                  child: V3SearchBox(
                    controller: _searchCtrl,
                    hint: 'ابحث عن فيلم أو مسلسل...',
                    onChanged: _onQueryChanged,
                    onClear: () {
                      _searchCtrl.clear();
                      _onQueryChanged('');
                    },
                  ),
                ),
                // v3.0.2 item 3 — the SAME morph button as Home:
                // gear → Settings, hamburger → drawer, flips past
                // 50 px of scroll (shell-owned state), 14 px gap.
                const SizedBox(width: 14),
                MorphButton(
                  hamburger: widget.morphHamburger,
                  onTap: widget.onMorphTap,
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              children: [
                for (final (type, label) in [
                  (SearchType.all, 'الكل'),
                  (SearchType.movies, 'أفلام'),
                  (SearchType.series, 'مسلسلات'),
                ])
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: V3Chip(
                      label: label,
                      selected: _type == type,
                      onTap: () => setState(() => _type = type),
                    ),
                  ),
                for (final (rating, label) in [
                  (RatingFilter.all, 'كل التقييمات'),
                  (RatingFilter.ninePlus, '★ 9+'),
                  (RatingFilter.eightPlus, '★ 8+'),
                  (RatingFilter.sevenPlus, '★ 7+'),
                ])
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: V3Chip(
                      label: label,
                      selected: _rating == rating,
                      onTap: () => setState(() => _rating = rating),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Row(
              children: [
                Expanded(
                  child: _YearSelect(
                    value: _year,
                    years: years,
                    onChanged: (y) => setState(() => _year = y ?? 0),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _GenreSelect(
                    value: _genre,
                    onChanged: (g) => setState(() => _genre = g ?? 'All'),
                  ),
                ),
              ],
            ),
          ),
          if (_recent.isNotEmpty && _query.isEmpty) ...[
            const SizedBox(height: 10),
            SizedBox(
              height: 36,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 18),
                children: [
                  const Padding(
                    padding: EdgeInsetsDirectional.only(end: 8, top: 8),
                    child: Text(
                      'عمليات بحث سابقة:',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: NetColors.subtext,
                      ),
                    ),
                  ),
                  for (final r in _recent)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: V3Chip(
                        label: r,
                        selected: false,
                        onTap: () {
                          _searchCtrl.text = r;
                          _onQueryChanged(r);
                        },
                      ),
                    ),
                ],
              ),
            ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                _searching
                    ? 'عم نبحث...'
                    : _query.isEmpty
                        ? 'الأعلى تقييماً'
                        : '${movieRows.length + seriesRows.length} نتيجة',
                style: const TextStyle(
                  color: NetColors.subtext,
                  fontSize: 13,
                ),
              ),
            ),
          ),
          Expanded(
            child: !hasResults
                ? const V3EmptyState(
                    icon: Icons.search_off_rounded,
                    message: 'ما في نتائج مطابقة — جرّب كلمة تانية',
                  )
                : ListView(
                    // v3.0.3 — no viewInsets read here: the trailing
                    // spacer owns the keyboard clearance, so
                    // keyboard frames no longer rebuild this list.
                    children: [
                      if (movieRows.isNotEmpty) ...[
                        if (_type == SearchType.all)
                          _sectionHeader('الأفلام (${movieRows.length})'),
                        ...movieRows,
                      ],
                      if (seriesRows.isNotEmpty) ...[
                        if (_type == SearchType.all)
                          _sectionHeader(
                            'المسلسلات (${seriesRows.length})',
                          ),
                        ...seriesRows,
                      ],
                      const V3KeyboardBottomSpacer(base: 96),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _YearSelect extends StatelessWidget {
  final int value;
  final List<int> years;
  final ValueChanged<int?> onChanged;

  const _YearSelect({
    required this.value,
    required this.years,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: NetColors.placeholder,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: NetColors.border),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: years.contains(value) ? value : 0,
          isExpanded: true,
          dropdownColor: NetColors.surface,
          icon: const Icon(
            Icons.keyboard_arrow_down_rounded,
            color: NetColors.subtext,
          ),
          style: const TextStyle(fontSize: 14, color: NetColors.text),
          items: [
            const DropdownMenuItem(value: 0, child: Text('كل السنوات')),
            for (final y in years)
              DropdownMenuItem(value: y, child: Text('$y')),
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }
}

class _GenreSelect extends StatelessWidget {
  final String value;
  final ValueChanged<String?> onChanged;

  const _GenreSelect({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: NetColors.placeholder,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: NetColors.border),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: imdbGenres.contains(value) ? value : 'All',
          isExpanded: true,
          dropdownColor: NetColors.surface,
          icon: const Icon(
            Icons.keyboard_arrow_down_rounded,
            color: NetColors.subtext,
          ),
          style: const TextStyle(fontSize: 14, color: NetColors.text),
          items: [
            for (final g in imdbGenres)
              DropdownMenuItem(value: g, child: Text(g)),
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Movies / Series tabs — v3.0: 3-column grid (big posters) by default,
// with the FULL IMDb genre list (English only) as chips + own live
// search + rating chips + year select, all combined in one filter.
// ---------------------------------------------------------------------------

class MoviesTab extends StatefulWidget {
  final LazyLibrary? library;
  final DbLibrary? dbLibrary;
  final ValueChanged<Movie> onOpenMovie;
  final ValueChanged<LazyCategory>? onOpenCategory;
  final void Function(XtreamCategory, CategoryKind)? onOpenDbCategory;
  final RatingsService? ratings;
  final FavoritesRepository? favorites;

  /// Morph button state (owned by the shell's scroll listener —
  /// same as Home, v3.0.2 item 3).
  final bool morphHamburger;
  final VoidCallback onMorphTap;

  /// v3.0.4 — full-DB year list from the shell ([DbLibrary]
  /// distinctYears). Empty on M3U / before the shell loads it:
  /// the tab then falls back to years parsed from the loaded
  /// titles.
  final List<int> allYears;

  const MoviesTab({
    super.key,
    this.library,
    this.dbLibrary,
    required this.onOpenMovie,
    this.onOpenCategory,
    this.onOpenDbCategory,
    this.ratings,
    this.favorites,
    required this.morphHamburger,
    required this.onMorphTap,
    this.allYears = const [],
  });

  @override
  State<MoviesTab> createState() => _MoviesTabState();
}

class _MoviesTabState extends State<MoviesTab> {
  final _searchCtrl = TextEditingController();
  TabFilter _filter = const TabFilter();
  List<Movie> _all = [];

  /// v3.0.6 (B2/B3) — DB-path results: the SQL full-DB filter
  /// output for [_filter]. M3U keeps using [_all] + in-memory
  /// [_filtered]; the DB path never reads [_all].
  List<Movie> _dbItems = [];
  int _filterSeq = 0;
  Timer? _debounce;

  bool _loading = true;

  /// v3.0.2 item 5 — ids already suggested by "ملل" this session,
  /// so the same movie is never suggested twice in a row.
  final Set<Object> _recentRandomIds = {};

  /// v3.0.3 item 7 — last DB total seen; the listener reloads
  /// only when the total actually changes, so a sync progress tick
  /// can never loop a reload.
  int _lastSeenTotal = 0;

  @override
  void initState() {
    super.initState();
    _loadAll();
    widget.library?.addListener(_loadAll);
    final db = widget.dbLibrary;
    if (db != null) {
      _lastSeenTotal = db.totalMovies;
      db.addListener(_onDbTotalsChanged);
    }
  }

  void _onDbTotalsChanged() {
    final total = widget.dbLibrary?.totalMovies ?? 0;
    if (total != _lastSeenTotal) {
      _lastSeenTotal = total;
      _loadAll();
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _debounce?.cancel();
    widget.library?.removeListener(_loadAll);
    widget.dbLibrary?.removeListener(_onDbTotalsChanged);
    super.dispose();
  }

  Future<void> _loadAll() async {
    final db = widget.dbLibrary;
    if (db != null) {
      // v3.0.6 (B2/B3) — DB path: the grid IS the filter query
      // over the whole table (no 500-cap). The totals listener
      // re-runs it when a sync lands new rows.
      await _reloadFiltered();
      return;
    }
    final lib = widget.library!;
    final items = [for (final c in lib.vodCategories) ...c.movies];
    if (!mounted) return;
    setState(() {
      _all = items;
      _loading = false;
    });
  }

  /// v3.0.6 (B2/B3) — runs [DbLibrary.filterVods] for the current
  /// filter. Out-of-order completions are dropped via [_filterSeq];
  /// previous results stay visible while a query runs (no spinner
  /// flash per keystroke).
  Future<void> _reloadFiltered() async {
    final db = widget.dbLibrary;
    if (db == null) return;
    final seq = ++_filterSeq;
    final filter = _filter;
    final items = await db.filterVods(filter);
    if (!mounted || seq != _filterSeq) return;
    setState(() {
      _dbItems = items;
      _loading = false;
    });
  }

  /// v3.0.6 (B2/B3) — applies a filter change. M3U: plain setState
  /// (in-memory [_filtered] re-evaluates). DB: text edits are
  /// debounced 250 ms (same as the Search tab); chip/select taps
  /// re-query immediately.
  void _updateFilter(TabFilter f, {bool debounce = false}) {
    final db = widget.dbLibrary;
    if (db == null) {
      setState(() => _filter = f);
      return;
    }
    _debounce?.cancel();
    setState(() => _filter = f);
    if (debounce) {
      _debounce = Timer(
        const Duration(milliseconds: 250),
        _reloadFiltered,
      );
    } else {
      _reloadFiltered();
    }
  }

  List<Movie> get _filtered {
    if (widget.dbLibrary != null) return _dbItems;
    return _all
        .where((m) => tabFilterMatches(
              _filter,
              name: m.name,
              group: m.group,
              panelRating: m.rating,
            ))
        .toList();
  }

  /// v3.0.3 item 7 — count line above the grid: the movie total
  /// from the SQLite DB per the latest sync (Xtream) or the loaded
  /// list (M3U). An active filter shows the filtered count against
  /// the total.
  String _countText() {
    if (_loading) return 'عم نحمل الأفلام...';
    final total = widget.dbLibrary?.totalMovies ?? _all.length;
    if (total == 0) return 'لا توجد أفلام بعد';
    final totalText = _formatCount(total);
    if (_filter.isEmpty) return '$totalText فيلم • حسب آخر تحديث';
    return '${_formatCount(_filtered.length)} من $totalText فيلم • حسب آخر تحديث';
  }

  /// v3.0.3 item 5 — "ملل": genre sheet → "فاجئني" → one random
  /// movie from that genre, opened in the movie detail screen
  /// (same navigation as a grid tap). Xtream path: pre-randomized
  /// candidates from the DB ([DbLibrary.randomVods]) + panel genres
  /// via [RatingsService.panelGenreFor]; M3U path: the old
  /// in-memory category-name match over [_all]. The session set
  /// excludes already-suggested movies until the pool is exhausted.
  Future<void> _onRandomPressed() async {
    if (_loading) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('لسا عم نحمل الأفلام...')),
      );
      return;
    }
    final genre = await showRandomGenreSheet(context);
    if (genre == null || !mounted) return;
    final db = widget.dbLibrary;
    Movie? pick;
    if (db != null) {
      final candidates = await db.randomVods();
      if (!mounted) return;
      pick = await pickRandomPanelTitle<Movie>(
        candidates: candidates,
        idOf: movieKey,
        genre: genre,
        genreOf: (m) async {
          final ratings = widget.ratings;
          if (ratings == null) return null;
          return ratings.panelGenreFor(
            kind: 'movie',
            itemId: m.streamId.toString(),
          );
        },
        recentIds: _recentRandomIds,
      );
    } else {
      pick = pickRandomSession(
        moviesOfGenre(_all, genre),
        idOf: movieKey,
        recentIds: _recentRandomIds,
      );
    }
    if (pick == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            genre == randomAnyGenre
                ? 'جرّب مرة تانية'
                : 'ما في أفلام بتصنيف $genre',
          ),
        ),
      );
      return;
    }
    widget.onOpenMovie(pick);
  }

  @override
  Widget build(BuildContext context) {
    final items = _filtered;
    // v3.0.4 — the full-DB list when the shell loaded it; the
    // top-500 fallback only on M3U / before the load lands.
    // v3.0.6 — DB path: _all stays empty (results live in
    // _dbItems); with an empty filter _dbItems IS the full catalog,
    // so this fallback still yields full-DB years.
    final years = widget.allYears.isNotEmpty
        ? widget.allYears
        : distinctYears(_filtered.map((m) => m.name));
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
            child: Row(
              children: [
                Expanded(
                  child: V3SearchBox(
                    controller: _searchCtrl,
                    hint: 'ابحث بالأفلام...',
                    onChanged: (v) => _updateFilter(
                      _filter.copyWith(query: v.trim()),
                      debounce: true,
                    ),
                    onClear: () {
                      _searchCtrl.clear();
                      _updateFilter(_filter.copyWith(query: ''));
                    },
                  ),
                ),
                // v3.0.2 item 3 — the SAME morph button as Home
                // (gear → Settings, hamburger → drawer, 14 px gap).
                const SizedBox(width: 14),
                MorphButton(
                  hamburger: widget.morphHamburger,
                  onTap: widget.onMorphTap,
                ),
                // v3.0.2 item 5 — "ملل" (dice), 10 px past the morph.
                const SizedBox(width: 10),
                V3RandomButton(onTap: _onRandomPressed),
              ],
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              children: [
                for (final (rating, label) in [
                  (RatingFilter.all, 'الكل'),
                  (RatingFilter.ninePlus, '★ 9+'),
                  (RatingFilter.eightPlus, '★ 8+'),
                  (RatingFilter.sevenPlus, '★ 7+'),
                ])
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: V3Chip(
                      label: label,
                      selected: _filter.rating == rating,
                      onTap: () => _updateFilter(
                        _filter.copyWith(rating: rating),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: SizedBox(
                    width: 130,
                    child: _YearSelect(
                      value: _filter.year,
                      years: years,
                      onChanged: (y) =>
                          _updateFilter(_filter.copyWith(year: y ?? 0)),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          ChipsRow(
            labels: imdbGenres,
            selected: _filter.genre,
            onSelected: (g) => _updateFilter(_filter.copyWith(genre: g)),
          ),
          // v3.0.4 — M3U titles carry no rating (0), so the ★ chips
          // above can never match: say so instead of showing an
          // empty grid with no explanation.
          if (widget.dbLibrary == null)
            const Padding(
              padding: EdgeInsets.fromLTRB(18, 2, 18, 0),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  'التقييمات غير متوفرة على مصادر M3U',
                  style: TextStyle(color: NetColors.subtext, fontSize: 12),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                _countText(),
                style: const TextStyle(
                  color: NetColors.subtext,
                  fontSize: 13,
                ),
              ),
            ),
          ),
          Expanded(
            child: _loading
                ? Center(
                    child: CircularProgressIndicator(
                      color: NetColors.accent,
                    ),
                  )
                : items.isEmpty
                    ? const V3EmptyState(
                        icon: Icons.movie_rounded,
                        message: 'لا توجد أفلام مطابقة',
                      )
                    : GridView.builder(
                        // v3.0.3 — no viewInsets read here: the
                        // trailing spacer owns the keyboard
                        // clearance (v3.0.2 keyboard regression).
                        padding: const EdgeInsets.fromLTRB(18, 8, 18, 8),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 14,
                          crossAxisSpacing: 10,
                          childAspectRatio: 0.55,
                        ),
                        itemCount: items.length + 1,
                        itemBuilder: (context, i) {
                          if (i == items.length) {
                            return const V3KeyboardBottomSpacer(base: 96);
                          }
                          final m = items[i];
                          return _GridCell(
                            name: m.name,
                            posterUrl: m.logo,
                            panelRating: m.rating,
                            year: releaseYearFromTitle(m.name),
                            fallbackIcon: Icons.movie_rounded,
                            onTap: () => widget.onOpenMovie(m),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}

class SeriesTab extends StatefulWidget {
  final LazyLibrary? library;
  final DbLibrary? dbLibrary;
  final ValueChanged<SeriesItem> onOpenSeries;
  final ValueChanged<LazyCategory>? onOpenCategory;
  final void Function(XtreamCategory, CategoryKind)? onOpenDbCategory;
  final RatingsService? ratings;
  final FavoritesRepository? favorites;

  /// Morph button state (owned by the shell's scroll listener —
  /// same as Home, v3.0.2 item 3).
  final bool morphHamburger;
  final VoidCallback onMorphTap;

  /// v3.0.4 — full-DB year list from the shell ([DbLibrary]
  /// distinctYears). Empty on M3U / before the shell loads it:
  /// the tab then falls back to years parsed from the loaded
  /// titles.
  final List<int> allYears;

  const SeriesTab({
    super.key,
    this.library,
    this.dbLibrary,
    required this.onOpenSeries,
    this.onOpenCategory,
    this.onOpenDbCategory,
    this.ratings,
    this.favorites,
    required this.morphHamburger,
    required this.onMorphTap,
    this.allYears = const [],
  });

  @override
  State<SeriesTab> createState() => _SeriesTabState();
}

class _SeriesTabState extends State<SeriesTab> {
  final _searchCtrl = TextEditingController();
  TabFilter _filter = const TabFilter();
  List<SeriesItem> _all = [];

  /// v3.0.6 (B2/B3) — DB-path results: the SQL full-DB filter
  /// output for [_filter]. M3U keeps using [_all] + in-memory
  /// [_filtered]; the DB path never reads [_all].
  List<SeriesItem> _dbItems = [];
  int _filterSeq = 0;
  Timer? _debounce;

  bool _loading = true;

  /// v3.0.2 item 5 — ids already suggested by "ملل" this session,
  /// so the same series is never suggested twice in a row.
  final Set<Object> _recentRandomIds = {};

  /// v3.0.3 item 7 — last DB total seen; the listener reloads
  /// only when the total actually changes, so a sync progress tick
  /// can never loop a reload.
  int _lastSeenTotal = 0;

  @override
  void initState() {
    super.initState();
    _loadAll();
    widget.library?.addListener(_loadAll);
    final db = widget.dbLibrary;
    if (db != null) {
      _lastSeenTotal = db.totalSeries;
      db.addListener(_onDbTotalsChanged);
    }
  }

  void _onDbTotalsChanged() {
    final total = widget.dbLibrary?.totalSeries ?? 0;
    if (total != _lastSeenTotal) {
      _lastSeenTotal = total;
      _loadAll();
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _debounce?.cancel();
    widget.library?.removeListener(_loadAll);
    widget.dbLibrary?.removeListener(_onDbTotalsChanged);
    super.dispose();
  }

  Future<void> _loadAll() async {
    final db = widget.dbLibrary;
    if (db != null) {
      // v3.0.6 (B2/B3) — DB path: the grid IS the filter query
      // over the whole table (no 500-cap). The totals listener
      // re-runs it when a sync lands new rows.
      await _reloadFiltered();
      return;
    }
    final lib = widget.library!;
    final items = [for (final c in lib.seriesCategories) ...c.series];
    if (!mounted) return;
    setState(() {
      _all = items;
      _loading = false;
    });
  }

  /// v3.0.6 (B2/B3) — runs [DbLibrary.filterSeries] for the current
  /// filter. Out-of-order completions are dropped via [_filterSeq];
  /// previous results stay visible while a query runs (no spinner
  /// flash per keystroke).
  Future<void> _reloadFiltered() async {
    final db = widget.dbLibrary;
    if (db == null) return;
    final seq = ++_filterSeq;
    final filter = _filter;
    final items = await db.filterSeries(filter);
    if (!mounted || seq != _filterSeq) return;
    setState(() {
      _dbItems = items;
      _loading = false;
    });
  }

  /// v3.0.6 (B2/B3) — applies a filter change. M3U: plain setState
  /// (in-memory [_filtered] re-evaluates). DB: text edits are
  /// debounced 250 ms (same as the Search tab); chip/select taps
  /// re-query immediately.
  void _updateFilter(TabFilter f, {bool debounce = false}) {
    final db = widget.dbLibrary;
    if (db == null) {
      setState(() => _filter = f);
      return;
    }
    _debounce?.cancel();
    setState(() => _filter = f);
    if (debounce) {
      _debounce = Timer(
        const Duration(milliseconds: 250),
        _reloadFiltered,
      );
    } else {
      _reloadFiltered();
    }
  }

  List<SeriesItem> get _filtered {
    if (widget.dbLibrary != null) return _dbItems;
    return _all
        .where((s) => tabFilterMatches(
              _filter,
              name: s.name,
              group: s.group,
              panelRating: s.rating,
            ))
        .toList();
  }

  /// v3.0.3 item 7 — count line above the grid: the series total
  /// (series, not episodes) from the SQLite DB per the latest sync
  /// (Xtream) or the loaded list (M3U). An active filter shows the
  /// filtered count against the total.
  String _countText() {
    if (_loading) return 'عم نحمل المسلسلات...';
    final total = widget.dbLibrary?.totalSeries ?? _all.length;
    if (total == 0) return 'لا توجد مسلسلات بعد';
    final totalText = _formatCount(total);
    if (_filter.isEmpty) return '$totalText مسلسل • حسب آخر تحديث';
    return '${_formatCount(_filtered.length)} من $totalText مسلسل • حسب آخر تحديث';
  }

  /// v3.0.3 item 5 — "ملل": genre sheet → "فاجئني" → one random
  /// series from that genre, opened in the series detail screen
  /// (same navigation as a grid tap). Xtream path: pre-randomized
  /// candidates from the DB ([DbLibrary.randomSeries]) + panel
  /// genres via [RatingsService.panelGenreFor]; M3U path: the old
  /// in-memory category-name match over [_all]. The session set
  /// excludes already-suggested series until the pool is exhausted.
  Future<void> _onRandomPressed() async {
    if (_loading) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('لسا عم نحمل المسلسلات...')),
      );
      return;
    }
    final genre = await showRandomGenreSheet(context);
    if (genre == null || !mounted) return;
    final db = widget.dbLibrary;
    SeriesItem? pick;
    if (db != null) {
      final candidates = await db.randomSeries();
      if (!mounted) return;
      pick = await pickRandomPanelTitle<SeriesItem>(
        candidates: candidates,
        idOf: seriesKey,
        genre: genre,
        genreOf: (s) async {
          final ratings = widget.ratings;
          if (ratings == null) return null;
          return ratings.panelGenreFor(
            kind: 'series',
            itemId: s.seriesId ?? '',
            seriesItem: s,
          );
        },
        recentIds: _recentRandomIds,
      );
    } else {
      pick = pickRandomSession(
        seriesOfGenre(_all, genre),
        idOf: seriesKey,
        recentIds: _recentRandomIds,
      );
    }
    if (pick == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            genre == randomAnyGenre
                ? 'جرّب مرة تانية'
                : 'ما في مسلسلات بتصنيف $genre',
          ),
        ),
      );
      return;
    }
    widget.onOpenSeries(pick);
  }

  @override
  Widget build(BuildContext context) {
    final items = _filtered;
    // v3.0.4 — the full-DB list when the shell loaded it; the
    // top-500 fallback only on M3U / before the load lands.
    // v3.0.6 — DB path: _all stays empty (results live in
    // _dbItems); with an empty filter _dbItems IS the full catalog,
    // so this fallback still yields full-DB years.
    final years = widget.allYears.isNotEmpty
        ? widget.allYears
        : distinctYears(_filtered.map((s) => s.name));
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
            child: Row(
              children: [
                Expanded(
                  child: V3SearchBox(
                    controller: _searchCtrl,
                    hint: 'ابحث بالمسلسلات...',
                    onChanged: (v) => _updateFilter(
                      _filter.copyWith(query: v.trim()),
                      debounce: true,
                    ),
                    onClear: () {
                      _searchCtrl.clear();
                      _updateFilter(_filter.copyWith(query: ''));
                    },
                  ),
                ),
                // v3.0.2 item 3 — the SAME morph button as Home
                // (gear → Settings, hamburger → drawer, 14 px gap).
                const SizedBox(width: 14),
                MorphButton(
                  hamburger: widget.morphHamburger,
                  onTap: widget.onMorphTap,
                ),
                // v3.0.2 item 5 — "ملل" (dice), 10 px past the morph.
                const SizedBox(width: 10),
                V3RandomButton(onTap: _onRandomPressed),
              ],
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              children: [
                for (final (rating, label) in [
                  (RatingFilter.all, 'الكل'),
                  (RatingFilter.ninePlus, '★ 9+'),
                  (RatingFilter.eightPlus, '★ 8+'),
                  (RatingFilter.sevenPlus, '★ 7+'),
                ])
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: V3Chip(
                      label: label,
                      selected: _filter.rating == rating,
                      onTap: () => _updateFilter(
                        _filter.copyWith(rating: rating),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: SizedBox(
                    width: 130,
                    child: _YearSelect(
                      value: _filter.year,
                      years: years,
                      onChanged: (y) =>
                          _updateFilter(_filter.copyWith(year: y ?? 0)),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          ChipsRow(
            labels: imdbGenres,
            selected: _filter.genre,
            onSelected: (g) => _updateFilter(_filter.copyWith(genre: g)),
          ),
          // v3.0.4 — M3U titles carry no rating (0), so the ★ chips
          // above can never match: say so instead of showing an
          // empty grid with no explanation.
          if (widget.dbLibrary == null)
            const Padding(
              padding: EdgeInsets.fromLTRB(18, 2, 18, 0),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  'التقييمات غير متوفرة على مصادر M3U',
                  style: TextStyle(color: NetColors.subtext, fontSize: 12),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                _countText(),
                style: const TextStyle(
                  color: NetColors.subtext,
                  fontSize: 13,
                ),
              ),
            ),
          ),
          Expanded(
            child: _loading
                ? Center(
                    child: CircularProgressIndicator(
                      color: NetColors.accent,
                    ),
                  )
                : items.isEmpty
                    ? const V3EmptyState(
                        icon: Icons.tv_rounded,
                        message: 'لا توجد مسلسلات مطابقة',
                      )
                    : GridView.builder(
                        // v3.0.3 — no viewInsets read here: the
                        // trailing spacer owns the keyboard
                        // clearance (v3.0.2 keyboard regression).
                        padding: const EdgeInsets.fromLTRB(18, 8, 18, 8),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 14,
                          crossAxisSpacing: 10,
                          childAspectRatio: 0.55,
                        ),
                        itemCount: items.length + 1,
                        itemBuilder: (context, i) {
                          if (i == items.length) {
                            return const V3KeyboardBottomSpacer(base: 96);
                          }
                          final s = items[i];
                          return _GridCell(
                            name: s.name,
                            posterUrl: s.logo,
                            panelRating: s.rating,
                            year: releaseYearFromTitle(s.name),
                            fallbackIcon: Icons.tv_rounded,
                            onTap: () => widget.onOpenSeries(s),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}

/// One 3-column grid cell (v3.0, prototype rounds 6–7): poster
/// fills the equal-width cell (2:3), title 13 px, rating • year.
/// The panel rating is shown as-is (hidden when >= 9.5); OMDb
/// fetches are deliberately NOT fired per grid cell — the grid can
/// hold hundreds of items and would burn the 1,000/day budget.
/// OMDb ratings show on the hero, the detail screens and search
/// rows instead.
class _GridCell extends StatelessWidget {
  final String name;
  final String posterUrl;
  final double panelRating;
  final int year;
  final IconData fallbackIcon;
  final VoidCallback onTap;

  const _GridCell({
    required this.name,
    required this.posterUrl,
    required this.panelRating,
    required this.year,
    required this.fallbackIcon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final rating = displayRating(panelRating: panelRating);
    final parts = <String>[];
    if (rating != null) parts.add('★ ${rating.toStringAsFixed(1)}');
    if (year > 0) parts.add('$year');
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        return InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PosterImage(
                url: posterUrl,
                width: w,
                height: w * 1.5,
                fallbackIcon: fallbackIcon,
                dark: true,
              ),
              const SizedBox(height: 8),
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: NetColors.text,
                ),
              ),
              if (parts.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    parts.join(' • '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: NetColors.subtext,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Channels tab — live TV (v3.0): search box filtering by name +
// groups. Logos come from the panel URLs as-is (http is fine in
// Flutter — the weserv proxy in the HTML prototype is viewer-only
// and is NOT used here). Xtream groups load their channels from
// the DB on expand (no network); M3U groups open the category
// screen (lazy per-category loading, unchanged from v1.8).
// ---------------------------------------------------------------------------

class LiveTab extends StatefulWidget {
  final LazyLibrary? library;
  final DbLibrary? dbLibrary;
  final ValueChanged<PlayableItem> onPlay;
  final ValueChanged<LazyCategory>? onOpenCategory;
  final void Function(XtreamCategory, CategoryKind)? onOpenDbCategory;

  /// v3.0.2 item 4d — fullscreen from the channel panel: the tab
  /// stops/closes the panel first, then the shell opens the full
  /// player for [channel] with its resolved EPG id.
  final void Function(Channel channel, String epgChannelId)?
      onOpenChannelFullscreen;

  /// Stream format for the panel mini player (same setting as the
  /// full player).
  final StreamFormat format;

  /// Whether this tab is currently the visible one (the shell
  /// passes `_tabIndex == 4`). When the tab is left while the
  /// panel is open, the panel closes — disposing its player.
  final bool visible;

  /// Test seam: builds the mini-player video surface for [channel].
  /// Production passes null (a real [ChannelMiniPlayer]); tests
  /// inject a placeholder so no native libmpv is needed. The
  /// callback opens the full player for the channel.
  final Widget Function(Channel channel, VoidCallback onFullscreen)?
      videoBuilder;

  /// Morph button state (owned by the shell's scroll listener —
  /// same as Home, v3.0.2 item 3).
  final bool morphHamburger;
  final VoidCallback onMorphTap;

  const LiveTab({
    super.key,
    this.library,
    this.dbLibrary,
    required this.onPlay,
    this.onOpenCategory,
    this.onOpenDbCategory,
    this.onOpenChannelFullscreen,
    this.format = StreamFormat.auto,
    this.visible = true,
    this.videoBuilder,
    required this.morphHamburger,
    required this.onMorphTap,
  });

  @override
  State<LiveTab> createState() => _LiveTabState();
}

class _LiveTabState extends State<LiveTab> {
  final _searchCtrl = TextEditingController();
  String _query = '';
  Timer? _debounce;
  int _searchSeq = 0;
  bool _searching = false;
  List<Channel> _foundChannels = [];

  /// Xtream: channels per group, loaded from the DB on expand.
  final Map<String, List<Channel>> _channelsByCat = {};

  /// v3.0.2 item 4 — the channel EPG panel: the channel currently
  /// playing in the mini player (null = panel closed) + its
  /// resolved EPG channel id ('' = no EPG data for this channel).
  Channel? _panelChannel;
  String _panelEpgId = '';

  @override
  void didUpdateWidget(LiveTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The tab was left while the panel was open: close the panel
    // so its player is disposed instead of playing in the
    // background behind another tab.
    if (oldWidget.visible && !widget.visible && _panelChannel != null) {
      setState(() {
        _panelChannel = null;
        _panelEpgId = '';
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onQueryChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      _runSearch(v.trim());
    });
    setState(() => _query = v.trim());
  }

  Future<void> _runSearch(String q) async {
    if (q.isEmpty) {
      if (mounted) {
        setState(() {
          _searching = false;
          _foundChannels = [];
        });
      }
      return;
    }
    final seq = ++_searchSeq;
    setState(() => _searching = true);
    final db = widget.dbLibrary;
    List<Channel> found;
    if (db != null) {
      found = await db.searchLive(q);
    } else {
      final lib = widget.library!;
      final lower = q.toLowerCase();
      found = [
        for (final c in lib.liveCategories)
          ...c.channels.where((ch) => ch.name.toLowerCase().contains(lower)),
      ];
    }
    if (!mounted || seq != _searchSeq) return;
    setState(() {
      _searching = false;
      _foundChannels = found;
    });
  }

  Future<void> _loadGroup(String categoryId) async {
    if (_channelsByCat.containsKey(categoryId)) return;
    final db = widget.dbLibrary;
    if (db == null) return;
    final channels = await db.liveInCategory(categoryId);
    if (!mounted) return;
    setState(() => _channelsByCat[categoryId] = channels);
  }

  /// Resolves the EPG channel id for [channel]: the stored panel
  /// id when the row has one, else the NAME fallback against the
  /// local EPG channels (see [AppDatabase.resolveEpgChannelIdFor]).
  /// M3U accounts have no EPG database — the stored id (usually
  /// '') is returned as-is. Never throws: a failed lookup reads as
  /// "no EPG" ('') and playback is never blocked by it.
  Future<String> _resolvePanelEpgId(Channel channel) async {
    final db = widget.dbLibrary;
    if (db == null) return channel.epgChannelId;
    try {
      return await db.db.resolveEpgChannelIdFor(channel) ?? '';
    } catch (_) {
      return channel.epgChannelId;
    }
  }

  /// v3.0.2 item 4b — first tap on a channel: open the compact
  /// panel (mini player + EPG box) on the left side of the list.
  /// Tapping the channel that is already in the panel is a no-op;
  /// tapping ANOTHER channel switches the mini player + EPG to it
  /// (the mini player stops the old stream before opening the new
  /// one; the EPG box reloads under its new key).
  Future<void> _openPanel(Channel channel) async {
    if (_panelChannel?.url == channel.url) return;
    final epgId = await _resolvePanelEpgId(channel);
    if (!mounted) return;
    setState(() {
      _panelChannel = channel;
      _panelEpgId = epgId;
    });
  }

  void _closePanel() {
    if (_panelChannel == null) return;
    setState(() {
      _panelChannel = null;
      _panelEpgId = '';
    });
  }

  /// v3.0.2 item 4d — fullscreen from the mini player: close the
  /// panel FIRST (its player is disposed with it — the single
  /// connection is free before the full player opens), then hand
  /// the channel + resolved EPG id to the shell. The one-frame
  /// wait guarantees the dispose ran before the player opens.
  Future<void> _openPanelFullscreen() async {
    final channel = _panelChannel;
    if (channel == null) return;
    final epgId = _panelEpgId;
    setState(() {
      _panelChannel = null;
      _panelEpgId = '';
    });
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    widget.onOpenChannelFullscreen?.call(channel, epgId);
  }

  /// The playlist source for the mini player: the Xtream account
  /// (DB path) or the M3U playlist (legacy path).
  PlaylistSource get _panelSource =>
      widget.dbLibrary?.account ?? widget.library!.source;

  /// How the panel fetches EPG programmes: the real DB query for
  /// Xtream accounts, an empty query for M3U (no EPG data).
  EpgQuery get _panelEpgQuery => widget.dbLibrary != null
      ? dbEpgQuery(widget.dbLibrary!.db)
      : emptyEpgQuery;

  /// v3.0.2 item 5 — "ملل" on Channels: picks a completely random
  /// channel and opens it in the EPG panel (same as tapping its
  /// row) — NOT the full player.
  Future<void> _openRandomChannel() async {
    final channels = await _loadAllChannels();
    if (!mounted) return;
    if (channels.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ما في قنوات متاحة هلأ')),
      );
      return;
    }
    final pick = pickRandom(channels, idOf: channelKey);
    if (pick != null) _openPanel(pick);
  }

  /// All channels in memory: every live category from the DB
  /// (Xtream, local SQLite queries only) or the already-loaded
  /// categories (M3U — categories load their channels lazily, so
  /// only opened ones are in memory here).
  Future<List<Channel>> _loadAllChannels() async {
    final db = widget.dbLibrary;
    if (db != null) {
      final all = <Channel>[];
      for (final cat in db.liveCategories) {
        all.addAll(await db.liveInCategory(cat.id));
      }
      return all;
    }
    final lib = widget.library!;
    return [for (final c in lib.liveCategories) ...c.channels];
  }

  @override
  Widget build(BuildContext context) {
    final searching = _query.isNotEmpty;
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
            child: Row(
              children: [
                Expanded(
                  child: V3SearchBox(
                    controller: _searchCtrl,
                    hint: 'ابحث بالقنوات...',
                    onChanged: _onQueryChanged,
                    onClear: () {
                      _searchCtrl.clear();
                      _onQueryChanged('');
                    },
                  ),
                ),
                // v3.0.2 item 3 — the SAME morph button as Home
                // (gear → Settings, hamburger → drawer, 14 px gap).
                const SizedBox(width: 14),
                MorphButton(
                  hamburger: widget.morphHamburger,
                  onTap: widget.onMorphTap,
                ),
                // v3.0.2 item 5 — "ملل" (dice), 10 px past the morph.
                const SizedBox(width: 10),
                V3RandomButton(onTap: _openRandomChannel),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                searching
                    ? (_searching
                        ? 'عم نبحث...'
                        : '${_foundChannels.length} قناة')
                    : 'كل القنوات',
                style: const TextStyle(
                  color: NetColors.subtext,
                  fontSize: 13,
                ),
              ),
            ),
          ),
          Expanded(
            // v3.0.2 item 4b — the channel panel overlays the LEFT
            // ~half of the list area; the channel list stays visible
            // (and scrollable/tappable) on the right.
            child: Stack(
              children: [
                searching
                    ? _foundChannels.isEmpty && !_searching
                        ? const V3EmptyState(
                            icon: Icons.live_tv_rounded,
                            message: 'ما في قنوات مطابقة',
                          )
                        : ListView.builder(
                            // v3.0.3 — no viewInsets read here: the
                            // trailing spacer owns the keyboard
                            // clearance (v3.0.2 keyboard regression).
                            padding:
                                const EdgeInsets.fromLTRB(12, 4, 12, 0),
                            itemCount: _foundChannels.length + 1,
                            itemBuilder: (context, i) =>
                                i == _foundChannels.length
                                    ? const V3KeyboardBottomSpacer(base: 96)
                                    : _ChannelRow(
                                        channel: _foundChannels[i],
                                        onTap: () =>
                                            _openPanel(_foundChannels[i]),
                                      ),
                          )
                    : _groupList(),
                if (_panelChannel != null)
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    child: SizedBox(
                      width: MediaQuery.sizeOf(context).width * 0.52,
                      child: ChannelEpgPanel(
                        channel: _panelChannel!,
                        epgChannelId: _panelEpgId,
                        queryProgrammes: _panelEpgQuery,
                        video: widget.videoBuilder?.call(
                              _panelChannel!,
                              _openPanelFullscreen,
                            ) ??
                            ChannelMiniPlayer(
                              channel: _panelChannel!,
                              source: _panelSource,
                              format: widget.format,
                              onFullscreen: _openPanelFullscreen,
                            ),
                        onClose: _closePanel,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _groupList() {
    final db = widget.dbLibrary;
    if (db != null) {
      final cats = db.liveCategories;
      if (cats.isEmpty) {
        return const V3EmptyState(
          icon: Icons.live_tv_rounded,
          message: 'ما في قنوات بعد',
        );
      }
      return ListView.builder(
        // v3.0.3 — no viewInsets read here: the trailing spacer
        // owns the keyboard clearance (v3.0.2 keyboard regression).
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
        itemCount: cats.length + 1,
        itemBuilder: (context, i) {
          if (i == cats.length) {
            return const V3KeyboardBottomSpacer(base: 96);
          }
          final cat = cats[i];
          final channels = _channelsByCat[cat.id];
          return Card(
            margin: const EdgeInsets.symmetric(vertical: 4),
            elevation: 0,
            color: NetColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: const BorderSide(color: NetColors.border),
            ),
            child: ExpansionTile(
              title: Text(
                cat.name,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  color: NetColors.text,
                ),
              ),
              subtitle: channels == null
                  ? const Text(
                      'اضغط لعرض القنوات',
                      style: TextStyle(
                        color: NetColors.subtext,
                        fontSize: 12,
                      ),
                    )
                  : Text(
                      '${channels.length} قناة',
                      style: const TextStyle(
                        color: NetColors.subtext,
                        fontSize: 12,
                      ),
                    ),
              iconColor: NetColors.accent,
              collapsedIconColor: NetColors.subtext,
              onExpansionChanged: (open) {
                if (open) _loadGroup(cat.id);
              },
              children: [
                if (channels == null)
                  Padding(
                    padding: EdgeInsets.all(16),
                    child: CircularProgressIndicator(
                      color: NetColors.accent,
                    ),
                  )
                else if (channels.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'ما في قنوات بهالتصنيف',
                      style: TextStyle(color: NetColors.subtext),
                    ),
                  )
                else
                  for (final ch in channels)
                    _ChannelRow(
                      channel: ch,
                      onTap: () => _openPanel(ch),
                    ),
              ],
            ),
          );
        },
      );
    }
    // M3U path: groups open the category screen (lazy loading).
    final lib = widget.library!;
    final cats = lib.liveCategories;
    if (cats.isEmpty) {
      return const V3EmptyState(
        icon: Icons.live_tv_rounded,
        message: 'ما في قنوات بعد',
      );
    }
    return ListView.builder(
      // v3.0.3 — no viewInsets read here: the trailing spacer
      // owns the keyboard clearance (v3.0.2 keyboard regression).
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      itemCount: cats.length + 1,
      itemBuilder: (context, i) {
        if (i == cats.length) {
          return const V3KeyboardBottomSpacer(base: 96);
        }
        final cat = cats[i];
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 4),
          elevation: 0,
          color: NetColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: NetColors.border),
          ),
          child: ListTile(
            leading: Icon(
              Icons.live_tv_rounded,
              color: NetColors.accent,
            ),
            title: Text(
              cat.category.name,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: NetColors.text,
              ),
            ),
            subtitle: Text(
              '${cat.itemCount} قناة',
              style: const TextStyle(
                color: NetColors.subtext,
                fontSize: 12,
              ),
            ),
            trailing: Icon(
              Icons.arrow_back_ios_new_rounded,
              color: NetColors.accent,
              size: 18,
            ),
            onTap: () => widget.onOpenCategory?.call(cat),
          ),
        );
      },
    );
  }
}

/// One channel row: panel logo as-is (http is fine in Flutter),
/// name, play on tap. The logo falls back to a static icon.
class _ChannelRow extends StatelessWidget {
  final Channel channel;
  final VoidCallback onTap;

  const _ChannelRow({required this.channel, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      elevation: 0,
      color: NetColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: NetColors.border),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 4,
        ),
        leading: SizedBox(
          width: 52,
          height: 36,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: PosterImage(
              url: channel.logo,
              width: 52,
              height: 36,
              fallbackIcon: Icons.live_tv_rounded,
              dark: true,
            ),
          ),
        ),
        title: Text(
          channel.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontWeight: FontWeight.w600,
            color: NetColors.text,
          ),
        ),
        subtitle: Text(
          channel.group,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: NetColors.subtext,
            fontSize: 12,
          ),
        ),
        // v3.0.2 item 4a — NO play icon on channel rows: tapping
        // the row itself opens the channel (the panel).
        onTap: onTap,
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Favorites tab — 3-column grid of favorited movies/series (the
// heart on the detail screens adds them; the grid taps back into
// the detail screens). Session-only for M3U accounts.
// ---------------------------------------------------------------------------

class FavoritesTab extends StatefulWidget {
  final FavoritesRepository? favorites;
  final ValueChanged<Movie> onOpenMovie;
  final ValueChanged<SeriesItem> onOpenSeries;
  final RatingsService? ratings;

  const FavoritesTab({
    super.key,
    required this.favorites,
    required this.onOpenMovie,
    required this.onOpenSeries,
    this.ratings,
  });

  @override
  State<FavoritesTab> createState() => _FavoritesTabState();
}

class _FavoritesTabState extends State<FavoritesTab> {
  @override
  Widget build(BuildContext context) {
    final repo = widget.favorites;
    if (repo == null) {
      return const V3EmptyState(
        icon: Icons.favorite_border_rounded,
        message: 'المفضلة لسه مو جاهزة — استنى شوي',
      );
    }
    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(18, 16, 18, 4),
            child: Text(
              'المفضلة',
              style: TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w900,
                color: NetColors.text,
              ),
            ),
          ),
          Expanded(
            child: FutureBuilder<List<FavoriteItem>>(
              // Fresh future per build: the list changes when the
              // user comes back from a detail screen.
              future: repo.list(),
              builder: (context, snap) {
                final items = snap.data ?? const <FavoriteItem>[];
                if (snap.connectionState == ConnectionState.waiting &&
                    items.isEmpty) {
                  return Center(
                    child: CircularProgressIndicator(
                      color: NetColors.accent,
                    ),
                  );
                }
                if (items.isEmpty) {
                  return const V3EmptyState(
                    icon: Icons.favorite_border_rounded,
                    message:
                        'ما في مفضلة بعد — اضغط القلب بأي فيلم أو مسلسل',
                  );
                }
                // v3.0.3 — CustomScrollView + trailing spacer own
                // the keyboard clearance; the old GridView read
                // MediaQuery inside the FutureBuilder, re-running
                // the DB query + grid rebuild on every keyboard
                // frame (v3.0.2 keyboard regression).
                return CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
                      sliver: SliverGrid(
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 14,
                          crossAxisSpacing: 10,
                          childAspectRatio: 0.55,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (context, i) {
                            final f = items[i];
                            return _GridCell(
                              name: f.name,
                              posterUrl: f.cover,
                              panelRating: f.rating,
                              year: releaseYearFromTitle(f.name),
                              fallbackIcon: f.kind == 'series'
                                  ? Icons.tv_rounded
                                  : Icons.movie_rounded,
                              onTap: () {
                                if (f.kind == 'series') {
                                  widget.onOpenSeries(
                                    SeriesItem(
                                      name: f.name,
                                      group: '',
                                      logo: f.cover,
                                      episodes: const [],
                                      seriesId:
                                          f.itemId.startsWith('name|')
                                              ? null
                                              : f.itemId,
                                      rating: f.rating,
                                      added: f.added,
                                      categoryId: f.categoryId,
                                    ),
                                  );
                                } else {
                                  widget.onOpenMovie(
                                    Movie(
                                      name: f.name,
                                      group: '',
                                      logo: f.cover,
                                      url: f.url,
                                      rating: f.rating,
                                      added: f.added,
                                      categoryId: f.categoryId,
                                    ),
                                  );
                                }
                              },
                            );
                          },
                          childCount: items.length,
                        ),
                      ),
                    ),
                    const SliverToBoxAdapter(
                      child: V3KeyboardBottomSpacer(base: 96),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Category screen — one category's streams, loaded lazily on open
// (v1.5, M3U path only). The Xtream path uses [DbCategoryScreen]
// below instead.
// ---------------------------------------------------------------------------

class CategoryScreen extends StatefulWidget {
  final LazyLibrary library;
  final LazyCategory category;
  final ValueChanged<PlayableItem> onPlay;

  /// v3.0.2 item 4 — channel taps go through this instead of
  /// [onPlay] when provided, so the full player gets the channel
  /// + its EPG id (the M3U path hands over the stored id as-is,
  /// usually ''). Null keeps the old [onPlay] behaviour.
  final void Function(Channel channel, String epgChannelId)? onPlayChannel;
  final ValueChanged<SeriesItem> onOpenSeries;
  final ValueChanged<Movie>? onOpenMovie;

  const CategoryScreen({
    super.key,
    required this.library,
    required this.category,
    required this.onPlay,
    this.onPlayChannel,
    required this.onOpenSeries,
    this.onOpenMovie,
  });

  @override
  State<CategoryScreen> createState() => _CategoryScreenState();
}

class _CategoryScreenState extends State<CategoryScreen> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    widget.library.addListener(_onLibraryChanged);
    // Opening the category is what triggers its ONE request.
    widget.library.loadCategory(widget.category);
  }

  @override
  void dispose() {
    widget.library.removeListener(_onLibraryChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onLibraryChanged() {
    if (mounted) setState(() {});
  }

  /// v3.0.2 item 4 — channel tap: hand the channel + its stored
  /// EPG id to [onPlayChannel] (M3U has no EPG database, so the
  /// stored id is passed as-is); without it, fall back to the old
  /// [onPlay] path. Movies/series are unaffected.
  void _playChannel(Channel ch) {
    final playChannel = widget.onPlayChannel;
    if (playChannel == null) {
      widget.onPlay(ch.toPlayableItem());
      return;
    }
    playChannel(ch, ch.epgChannelId);
  }

  String get _kindLabel => switch (widget.category.kind) {
        CategoryKind.live => 'قناة',
        CategoryKind.vod => 'فيلم',
        CategoryKind.series => 'مسلسل',
      };

  @override
  Widget build(BuildContext context) {
    final cat = widget.category;
    return Scaffold(
      backgroundColor: NetColors.background,
      // v3.0.2 (fix 5 everywhere) — same as the shell: the keyboard
      // overlays the body instead of resizing it, so the heavy
      // category list does not re-layout mid-animation; the list
      // ends with a V3KeyboardBottomSpacer instead ([_itemsView]).
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        backgroundColor: NetColors.background,
        foregroundColor: NetColors.text,
        title: Text(
          cat.category.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          // List/grid toggle (v1.6).
          IconButton(
            icon: Icon(
              ItemViewPref.current == ItemView.grid
                  ? Icons.view_list_rounded
                  : Icons.grid_view_rounded,
            ),
            tooltip: ItemViewPref.current == ItemView.grid
                ? 'عرض قائمة'
                : 'عرض شبكي',
            onPressed: () => setState(ItemViewPref.toggle),
          ),
          if (!cat.isLegacy)
            IconButton(
              icon: const Icon(Icons.refresh_rounded),
              tooltip: 'تحديث هاد التصنيف',
              onPressed: cat.state == CategoryLoadState.loading
                  ? null
                  : () => widget.library.reloadCategory(cat),
            ),
        ],
      ),
      body: switch (cat.state) {
        CategoryLoadState.loading => _pendingSectionView(
            'جارٍ تحميل ${cat.category.name}...',
          ),
        CategoryLoadState.failed => _failedSectionView(
            'ما تحمل هاد التصنيف — السيرفر ما عم يرد حالياً',
            () => widget.library.loadCategory(cat),
          ),
        CategoryLoadState.loaded => _itemsList(cat),
        CategoryLoadState.notLoaded => _pendingSectionView(
            'جارٍ تحميل ${cat.category.name}...',
          ),
      },
    );
  }

  Widget _itemsList(LazyCategory cat) {
    final q = _query.trim().toLowerCase();
    return Column(
      children: [
        _searchField(
          controller: _searchCtrl,
          hint: 'ابحث ضمن هاد التصنيف...',
          hasQuery: _query.isNotEmpty,
          onChanged: (v) => setState(() => _query = v),
          onClear: () {
            _searchCtrl.clear();
            setState(() => _query = '');
          },
        ),
        _countLabel('${cat.itemCount} $_kindLabel'),
        const SizedBox(height: 4),
        Expanded(
          child: switch (cat.kind) {
            CategoryKind.live => _liveList(cat, q),
            CategoryKind.vod => _movieList(cat, q),
            CategoryKind.series => _seriesList(cat, q),
          },
        ),
      ],
    );
  }

  List<Channel> _filterLive(LazyCategory cat, String q) => q.isEmpty
      ? cat.channels
      : cat.channels.where((c) => c.name.toLowerCase().contains(q)).toList();

  List<Movie> _filterMovies(LazyCategory cat, String q) => q.isEmpty
      ? cat.movies
      : cat.movies.where((m) => m.name.toLowerCase().contains(q)).toList();

  List<SeriesItem> _filterSeries(LazyCategory cat, String q) => q.isEmpty
      ? cat.series
      : cat.series.where((s) => s.name.toLowerCase().contains(q)).toList();

  Widget _liveList(LazyCategory cat, String q) {
    final items = _filterLive(cat, q);
    return _itemsView<Channel>(
      items: items,
      tile: (ch) => Card(
        margin: const EdgeInsets.symmetric(vertical: 4),
        elevation: 0,
        color: NetColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: NetColors.border),
        ),
        child: ListTile(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          leading: _logoBox(ch.logo),
          title: Text(
            ch.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontWeight: FontWeight.w600,
              color: NetColors.text,
            ),
          ),
          // v3.0.2 item 4a — no play icon on channel rows.
          onTap: () => _playChannel(ch),
        ),
      ),
      gridTile: (ch) => _gridCell(
        name: ch.name,
        icon: Icons.live_tv_rounded,
        onTap: () => _playChannel(ch),
      ),
      empty: const Center(
        child: Text(
          'ما في قنوات مطابقة',
          style: TextStyle(color: NetColors.subtext),
        ),
      ),
    );
  }

  Widget _movieList(LazyCategory cat, String q) {
    final items = _filterMovies(cat, q);
    return _itemsView<Movie>(
      items: items,
      tile: (movie) => _posterTile(
        name: movie.name,
        group: movie.group,
        posterUrl: movie.logo,
        rating: movie.rating,
        icon: Icons.movie_rounded,
        onTap: () => widget.onOpenMovie != null
                      ? widget.onOpenMovie!(movie)
                      : widget.onPlay(movie.toPlayableItem()),
      ),
      gridTile: (movie) => _posterGridCell(
        name: movie.name,
        posterUrl: movie.logo,
        rating: movie.rating,
        icon: Icons.movie_rounded,
        onTap: () => widget.onOpenMovie != null
                      ? widget.onOpenMovie!(movie)
                      : widget.onPlay(movie.toPlayableItem()),
      ),
      empty: const Center(
        child: Text(
          'ما في أفلام مطابقة',
          style: TextStyle(color: NetColors.subtext),
        ),
      ),
    );
  }

  Widget _seriesList(LazyCategory cat, String q) {
    final items = _filterSeries(cat, q);
    return _itemsView<SeriesItem>(
      items: items,
      tile: (s) => _posterTile(
        name: s.name,
        group: s.group,
        posterUrl: s.logo,
        rating: s.rating,
        icon: Icons.tv_rounded,
        onTap: () => widget.onOpenSeries(s),
        trailing: Icon(
          Icons.arrow_back_ios_new_rounded,
          color: NetColors.accent,
          size: 18,
        ),
      ),
      gridTile: (s) => _posterGridCell(
        name: s.name,
        posterUrl: s.logo,
        rating: s.rating,
        icon: Icons.tv_rounded,
        onTap: () => widget.onOpenSeries(s),
      ),
      empty: const Center(
        child: Text(
          'ما في مسلسلات مطابقة',
          style: TextStyle(color: NetColors.subtext),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Category screen — Xtream path (v2.0). One category's items come
// from a single async DB query ([DbLibrary.liveInCategory] /
// [vodsInCategory] / [seriesInCategory]); no network is involved
// here at all. Search-inside-category filters the loaded items in
// memory. The refresh button just re-runs the DB query.
// ---------------------------------------------------------------------------

class DbCategoryScreen extends StatefulWidget {
  final DbLibrary dbLibrary;
  final XtreamCategory category;
  final CategoryKind kind;
  final ValueChanged<PlayableItem> onPlay;

  /// v3.0.2 item 4 — channel taps go through this instead of
  /// [onPlay] when provided, so the full player gets the channel
  /// + its resolved EPG id (stored id, else the name fallback
  /// against the local EPG channels). Null keeps the old [onPlay]
  /// behaviour.
  final void Function(Channel channel, String epgChannelId)? onPlayChannel;
  final ValueChanged<SeriesItem> onOpenSeries;
  final ValueChanged<Movie>? onOpenMovie;

  const DbCategoryScreen({
    super.key,
    required this.dbLibrary,
    required this.category,
    required this.kind,
    required this.onPlay,
    this.onPlayChannel,
    required this.onOpenSeries,
    this.onOpenMovie,
  });

  @override
  State<DbCategoryScreen> createState() => _DbCategoryScreenState();
}

class _DbCategoryScreenState extends State<DbCategoryScreen> {
  final _searchCtrl = TextEditingController();
  String _query = '';
  List<Channel> _channels = [];
  List<Movie> _movies = [];
  List<SeriesItem> _series = [];
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final db = widget.dbLibrary;
      final channels = widget.kind == CategoryKind.live
          ? await db.liveInCategory(widget.category.id)
          : <Channel>[];
      final movies = widget.kind == CategoryKind.vod
          ? await db.vodsInCategory(widget.category.id)
          : <Movie>[];
      final series = widget.kind == CategoryKind.series
          ? await db.seriesInCategory(widget.category.id)
          : <SeriesItem>[];
      if (!mounted) return;
      setState(() {
        _channels = channels;
        _movies = movies;
        _series = series;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  String get _kindLabel => switch (widget.kind) {
        CategoryKind.live => 'قناة',
        CategoryKind.vod => 'فيلم',
        CategoryKind.series => 'مسلسل',
      };

  /// v3.0.2 item 4 — channel tap: resolve the EPG id against the
  /// local database ([DbLibrary.resolvePanelEpgId]: stored id,
  /// else name fallback, '' when there is none) and hand the
  /// channel + id to [onPlayChannel]; without it, fall back to
  /// the old [onPlay] path. Playback is never blocked by the
  /// lookup. Movies/series are unaffected.
  Future<void> _playChannel(Channel ch) async {
    final playChannel = widget.onPlayChannel;
    if (playChannel == null) {
      widget.onPlay(ch.toPlayableItem());
      return;
    }
    final epgId = await widget.dbLibrary.resolvePanelEpgId(ch);
    if (!mounted) return;
    playChannel(ch, epgId);
  }

  int get _itemCount => switch (widget.kind) {
        CategoryKind.live => _channels.length,
        CategoryKind.vod => _movies.length,
        CategoryKind.series => _series.length,
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NetColors.background,
      // v3.0.2 (fix 5 everywhere) — same as the shell: the keyboard
      // overlays the body instead of resizing it, so the heavy
      // category list does not re-layout mid-animation; the list
      // ends with a V3KeyboardBottomSpacer instead ([_itemsView]).
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        backgroundColor: NetColors.background,
        foregroundColor: NetColors.text,
        title: Text(
          widget.category.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          // List/grid toggle (v1.6).
          IconButton(
            icon: Icon(
              ItemViewPref.current == ItemView.grid
                  ? Icons.view_list_rounded
                  : Icons.grid_view_rounded,
            ),
            tooltip: ItemViewPref.current == ItemView.grid
                ? 'عرض قائمة'
                : 'عرض شبكي',
            onPressed: () => setState(ItemViewPref.toggle),
          ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'تحديث هاد التصنيف',
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: _loading
          ? _pendingSectionView('جارٍ تحميل ${widget.category.name}...')
          : _failed
              ? _failedSectionView(
                  'ما تحمل هاد التصنيف — جرّب بعد شوي',
                  _load,
                )
              : _itemsList(),
    );
  }

  Widget _itemsList() {
    final q = _query.trim().toLowerCase();
    return Column(
      children: [
        _searchField(
          controller: _searchCtrl,
          hint: 'ابحث ضمن هاد التصنيف...',
          hasQuery: _query.isNotEmpty,
          onChanged: (v) => setState(() => _query = v),
          onClear: () {
            _searchCtrl.clear();
            setState(() => _query = '');
          },
        ),
        _countLabel('$_itemCount $_kindLabel'),
        const SizedBox(height: 4),
        Expanded(
          child: switch (widget.kind) {
            CategoryKind.live => _liveList(q),
            CategoryKind.vod => _movieList(q),
            CategoryKind.series => _seriesList(q),
          },
        ),
      ],
    );
  }

  List<Channel> _filterLive(String q) => q.isEmpty
      ? _channels
      : _channels.where((c) => c.name.toLowerCase().contains(q)).toList();

  List<Movie> _filterMovies(String q) => q.isEmpty
      ? _movies
      : _movies.where((m) => m.name.toLowerCase().contains(q)).toList();

  List<SeriesItem> _filterSeries(String q) => q.isEmpty
      ? _series
      : _series.where((s) => s.name.toLowerCase().contains(q)).toList();

  Widget _liveList(String q) {
    final items = _filterLive(q);
    return _itemsView<Channel>(
      items: items,
      tile: (ch) => Card(
        margin: const EdgeInsets.symmetric(vertical: 4),
        elevation: 0,
        color: NetColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: NetColors.border),
        ),
        child: ListTile(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          leading: _logoBox(ch.logo),
          title: Text(
            ch.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontWeight: FontWeight.w600,
              color: NetColors.text,
            ),
          ),
          // v3.0.2 item 4a — no play icon on channel rows.
          onTap: () => _playChannel(ch),
        ),
      ),
      gridTile: (ch) => _gridCell(
        name: ch.name,
        icon: Icons.live_tv_rounded,
        onTap: () => _playChannel(ch),
      ),
      empty: const Center(
        child: Text(
          'ما في قنوات مطابقة',
          style: TextStyle(color: NetColors.subtext),
        ),
      ),
    );
  }

  Widget _movieList(String q) {
    final items = _filterMovies(q);
    return _itemsView<Movie>(
      items: items,
      tile: (movie) => _posterTile(
        name: movie.name,
        group: movie.group,
        posterUrl: movie.logo,
        rating: movie.rating,
        icon: Icons.movie_rounded,
        onTap: () => widget.onOpenMovie != null
                      ? widget.onOpenMovie!(movie)
                      : widget.onPlay(movie.toPlayableItem()),
      ),
      gridTile: (movie) => _posterGridCell(
        name: movie.name,
        posterUrl: movie.logo,
        rating: movie.rating,
        icon: Icons.movie_rounded,
        onTap: () => widget.onOpenMovie != null
                      ? widget.onOpenMovie!(movie)
                      : widget.onPlay(movie.toPlayableItem()),
      ),
      empty: const Center(
        child: Text(
          'ما في أفلام مطابقة',
          style: TextStyle(color: NetColors.subtext),
        ),
      ),
    );
  }

  Widget _seriesList(String q) {
    final items = _filterSeries(q);
    return _itemsView<SeriesItem>(
      items: items,
      tile: (s) => _posterTile(
        name: s.name,
        group: s.group,
        posterUrl: s.logo,
        rating: s.rating,
        icon: Icons.tv_rounded,
        onTap: () => widget.onOpenSeries(s),
        trailing: Icon(
          Icons.arrow_back_ios_new_rounded,
          color: NetColors.accent,
          size: 18,
        ),
      ),
      gridTile: (s) => _posterGridCell(
        name: s.name,
        posterUrl: s.logo,
        rating: s.rating,
        icon: Icons.tv_rounded,
        onTap: () => widget.onOpenSeries(s),
      ),
      empty: const Center(
        child: Text(
          'ما في مسلسلات مطابقة',
          style: TextStyle(color: NetColors.subtext),
        ),
      ),
    );
  }
}

