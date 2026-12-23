import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models.dart';
import '../netflix_theme.dart';
import '../widgets/epg_box.dart';
import '../xtream_service.dart';

/// v3.0.2 — portrait lift for media_kit's bottom controls cluster
/// (seek bar + time + fullscreen button).
///
/// media_kit's default NON-fullscreen theme puts the seek bar at
/// the very bottom edge of the [Video] widget (seekBarMargin and
/// bottomButtonBarMargin both have bottom 0), so in portrait the
/// bar sat flush on the Android system navigation buttons. The
/// lift is the system bottom inset ([MediaQuery.viewPadding.bottom])
/// plus [_portraitControlsMargin] of clearance. In fullscreen
/// (landscape, immersive — the system bar is hidden) the lift is
/// exactly 0, so landscape stays byte-for-byte as-is.
const double _portraitControlsMargin = 10.0;

/// Pure helper behind the portrait lift above — unit-tested in
/// test/v302_player_test.dart. Returns the extra bottom margin
/// (logical pixels) for media_kit's seek bar + bottom button bar.
double portraitControlsBottomLift({
  required bool isFullscreen,
  required double systemBottomInset,
}) {
  if (isFullscreen) return 0.0;
  return systemBottomInset + _portraitControlsMargin;
}

/// Height of the raised portrait controls cluster (v3.0.3 item 2):
/// the seek bar + bottom button bar that the portrait lift raises
/// above the system navigation buttons. Together with
/// [_portraitControlsMargin] it sets how far the title row must
/// float above the bottom edge so it never sits on the seek bar.
const double _portraitControlsClusterHeight = 76.0;

/// Bottom offset of the portrait title row (v3.0.3 item 2): the
/// title floats ABOVE the raised seek-bar cluster (margin +
/// cluster height + system bottom inset) instead of at `bottom: 12`
/// on top of the bar, where it ate every drag.
double portraitTitleBottom({required double systemBottomInset}) =>
    _portraitControlsMargin + _portraitControlsClusterHeight + systemBottomInset;

/// Playback speeds offered in the player (v1.8).
const List<double> playbackRates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

/// Aspect-ratio cycle for the video fit (v1.8): fit (whole frame,
/// black bars) → fill (crop to screen) → stretch (fill, may
/// distort) → fit...
BoxFit cycleAspectFit(BoxFit fit) => switch (fit) {
      BoxFit.contain => BoxFit.cover,
      BoxFit.cover => BoxFit.fill,
      _ => BoxFit.contain,
    };

String aspectFitLabel(BoxFit fit) => switch (fit) {
      BoxFit.contain => 'ملاءمة',
      BoxFit.cover => 'ملء',
      _ => 'تمديد',
    };

/// The EPG button in the full-player top bar (v3.0.2). A tiny
/// public widget so the button itself is widget-testable without
/// pumping the whole player (which needs native libmpv, unavailable
/// in `flutter test` on this host). Shows the programme guide for
/// the playing channel; playback keeps running behind the sheet.
class PlayerEpgButton extends StatelessWidget {
  final VoidCallback onPressed;

  const PlayerEpgButton({super.key, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: const Icon(Icons.tv_rounded, color: Colors.white, size: 26),
      tooltip: 'دليل البرامج',
      onPressed: onPressed,
    );
  }
}

/// Plays any [PlayableItem] (live channel, movie, or series episode).
///
/// v1.6 — the player NEVER hammers the server. The account allows a
/// single connection, and the old retry loop (3 variants × 2 attempts
/// + a 12s stall-watchdog restart) opened up to 6 connections in
/// ~35s: with max_connections=1 the first attempt's connection still
/// counted server-side when the second opened, so every further
/// attempt got a 401 and re-poisoned the slot. Now:
/// - BEFORE opening, the slot is checked; if it is busy the player
///   waits (polling account info every 10s, up to ~2 min) instead of
///   opening, and only then opens exactly once.
/// - ONE attempt per URL variant, in order (auto: url, url.ts,
///   url.m3u8). A variant that is still buffering gets 25s for its
///   first frame — slow buffering shows "الاتصال بطيء" instead of
///   failing fast, and a buffering connection is never stopped and
///   reopened.
/// - No custom User-Agent header (the verified working test used a
///   stock UA).
/// - After all variants fail, a busy slot says so explicitly
///   ("مستخدم ثاني عالخساب — جرّب بعد شوي", v1.7) instead of a
///   generic error.
///
/// v2.0 — one TS→HLS type-switch (XCIPTV binary behavior, REA):
/// if the stream errors AFTER playback started and the current URL
/// is TS-style (ends .ts, or has no extension on a live stream),
/// the SAME stream is rebuilt forced as .m3u8 exactly once and
/// resumed at the same position. An already-HLS stream is never
/// switched, and if the switched stream also fails the existing
/// error state is shown — no loop, no retry of the same URL, no
/// URL form beyond the playbackUrls() list. Opening errors are
/// still handled by the variant loop above (which already tries
/// .m3u8 as a variant); the switch only covers mid-stream errors.
///
/// v3.0 — Continue Watching: the player accepts an optional
/// [startPosition] (resume from an exact stop point — VOD only,
/// never live) and reports its position through [onPosition] every
/// 10 s while playing + once on exit, so the caller can save the
/// resume row. Reporting never blocks playback and never touches
/// the network; live channels report nothing.
class PlayerScreen extends StatefulWidget {
  final PlayableItem item;

  /// The playlist source (null for M3U accounts is not possible here —
  /// the source is always passed; variants are disabled for M3U).
  final PlaylistSource source;
  final StreamFormat format;

  /// Resume from this position (VOD only). Zero = start from the
  /// beginning. Ignored for live channels.
  final Duration startPosition;

  /// Called with (position, duration) every 10 s while playing and
  /// once when the player is left. VOD only — never called for
  /// live channels.
  final void Function(Duration position, Duration duration)? onPosition;

  /// EPG channel id for the playing live channel (v3.0.2 — the id
  /// in `epg_programmes`, as the panel's xmltv uses it). Optional:
  /// when absent, the EPG button still shows the standard
  /// no-data line instead of blocking anything. Ignored for
  /// movies/episodes (the button is live-only).
  final String? epgChannelId;

  /// How EPG programmes are fetched (v3.0.2 — see [EpgQuery];
  /// pass [dbEpgQuery] for the real database). Optional, same
  /// fallback as [epgChannelId] when absent.
  final EpgQuery? epgQuery;

  /// v3.0.5 — TV mode: starts fullscreen, skips the portrait
  /// orientation reset, Back exits to details directly (no
  /// fullscreen-exit step), and remote keys are handled
  /// ([_tvPlayerKey]). False keeps phone behavior identical.
  final bool tvMode;

  /// v3.1.0 — local file playback (downloaded movie/episode):
  /// when set, the player opens this URI directly — no panel
  /// slot check (no server connection is used), no URL variants,
  /// no TS→HLS switch. [item.url] is still shown in the UI.
  final String? localUri;

  const PlayerScreen({
    super.key,
    required this.item,
    required this.source,
    this.format = StreamFormat.auto,
    this.startPosition = Duration.zero,
    this.onPosition,
    this.epgChannelId,
    this.epgQuery,
    this.tvMode = false,
    this.localUri,
  });

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late final Player _player;
  late final VideoController _controller;
  bool _showControls = true;
  bool _isFullscreen = false;
  bool _isPlaying = false;
  bool _isBuffering = true;
  String? _error;

  // Opening bookkeeping.
  int _epoch = 0;
  bool _hadError = false;
  bool _waitingForSlot = false;
  bool _slowBuffering = false;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _bufferingSub;
  StreamSubscription<String>? _errorSub;

  // v2.0 — one TS→HLS type-switch per playback session (XCIPTV).
  // [_currentUrl] is the URL currently open; [_urls] is the
  // playbackUrls() list for this item, whose .m3u8 entry is the
  // only switch target — no new URL form is ever invented.
  bool _typeSwitched = false;
  String? _currentUrl;
  List<String> _urls = const [];

  // v3.0 — Continue Watching: periodic position reporting (VOD
  // only). [_resumed] guards the one-time resume seek.
  Timer? _resumeTimer;
  bool _resumed = false;

  // Playback options (v1.8).
  double _rate = 1.0;
  BoxFit _fit = BoxFit.contain;
  List<AudioTrack> _audioTracks = const [];
  List<SubtitleTrack> _subtitleTracks = const [];
  String _currentAudioId = '';
  String _currentSubtitleId = '';
  StreamSubscription<Tracks>? _tracksSub;
  StreamSubscription<Track>? _trackSub;

  @override
  void initState() {
    super.initState();
    // v3.0.5 — TV starts fullscreen (landscape-only device).
    if (widget.tvMode) _isFullscreen = true;
    _player = Player();
    _controller = VideoController(_player);
    _playingSub = _player.stream.playing.listen((playing) {
      if (mounted) setState(() => _isPlaying = playing);
    });
    _bufferingSub = _player.stream.buffering.listen((buffering) {
      if (!mounted) return;
      setState(() => _isBuffering = buffering);
    });
    _errorSub = _player.stream.error.listen((message) async {
      if (!mounted || message.isEmpty) return;
      _hadError = true;
      // Only surface the error if playback had already started (a
      // mid-stream failure). During opening, the open loop below
      // handles it and shows the error only after all variants fail.
      if (_isPlaying) {
        // v2.0: try the one TS→HLS type-switch first; only if no
        // switch applies (already HLS, already switched, or no
        // .m3u8 form in the URL list) show the error state.
        final switched = await _tryTypeSwitch();
        if (!switched && mounted) {
          setState(() => _error = 'تعذّر تشغيل القناة');
        }
      }
    });
    // Audio/subtitle track lists (v1.8): media_kit reports them
    // once the stream opens; the sheet is only offered when there
    // is something to choose.
    _tracksSub = _player.stream.tracks.listen((tracks) {
      if (!mounted) return;
      setState(() {
        _audioTracks = tracks.audio;
        _subtitleTracks = tracks.subtitle;
      });
    });
    _trackSub = _player.stream.track.listen((track) {
      if (!mounted) return;
      setState(() {
        _currentAudioId = track.audio.id;
        _currentSubtitleId = track.subtitle.id;
      });
    });
    _open();
    // v3.0 — report the position every 10 s while playing (VOD
    // only; live channels never resume, so they never report).
    if (widget.item.kind != PlayableKind.live &&
        widget.onPosition != null) {
      _resumeTimer = Timer.periodic(
        const Duration(seconds: 10),
        (_) => _reportPosition(),
      );
    }
  }

  /// v3.0 — reports the current position to [PlayerScreen.onPosition]
  /// when playback is actually running with a known duration. Never
  /// throws, never blocks: the caller saves the row fire-and-forget.
  void _reportPosition() {
    if (widget.item.kind == PlayableKind.live) return;
    final cb = widget.onPosition;
    if (cb == null) return;
    if (!_isPlaying) return;
    final position = _player.state.position;
    final duration = _player.state.duration;
    if (position.inMilliseconds <= 0) return;
    if (duration.inMilliseconds <= 0) return;
    cb(position, duration);
  }

  /// Opens the item once, gently (v1.6):
  /// 1. Xtream accounts: wait for the single stream slot to free up
  ///    (polling account info) instead of opening into a 401.
  /// 2. One attempt per URL variant, 25s each for the first frame.
  ///    A buffering connection is never stopped/reopened.
  Future<void> _open() async {
    final epoch = ++_epoch;
    // A fresh open is a new playback session: the one type-switch
    // is available again.
    _typeSwitched = false;
    _currentUrl = null;
    if (mounted) {
      setState(() {
        _error = null;
        _isBuffering = true;
        _waitingForSlot = false;
        _slowBuffering = false;
      });
    }
    // Step 1 — slot check (Xtream only; M3U accounts have no
    // account info to check). Opening while the slot is busy would
    // get a 401 AND keep the slot poisoned, so wait instead.
    // v3.1.0 — skipped for local files: no server connection.
    if (widget.localUri == null && widget.source is XtreamAccount) {
      final free = await XtreamService().waitForFreeSlot(
        widget.source as XtreamAccount,
        onBusy: () {
          if (mounted && epoch == _epoch) {
            setState(() => _waitingForSlot = true);
          }
        },
      );
      if (!mounted || epoch != _epoch) return;
      if (!free) {
        setState(() {
          _error = busyStillMessage;
          _isBuffering = false;
          _waitingForSlot = false;
        });
        return;
      }
      if (mounted) setState(() => _waitingForSlot = false);
    }
    // Step 2 — one attempt per URL variant, in preference order
    // (v1.4). M3U sources get the listed URL only — no variants.
    // v3.1.0 — a local file is its own single URL.
    final localUri = widget.localUri;
    final urls = localUri != null
        ? [localUri]
        : playbackUrls(
            widget.item,
            widget.format,
            allowVariants: widget.source.isXtream,
          );
    _urls = urls;
    for (final url in urls) {
      _hadError = false;
      _currentUrl = url;
      if (mounted) setState(() => _slowBuffering = false);
      try {
        await _player.stop();
      } catch (_) {
        // The player may not have a stream yet; ignore.
      }
      if (!mounted || epoch != _epoch) return;
      try {
        // No custom User-Agent (v1.6): the verified working test
        // used the library default.
        await _player.open(Media(url));
      } catch (_) {
        // Errors also arrive via the error stream; handled below.
      }
      final started = await _waitForStart(epoch, const Duration(seconds: 25));
      if (started || !mounted || epoch != _epoch) {
        // v3.0 — first successful start: resume at the saved
        // position (VOD only, once per session). A failed seek must
        // never break playback — it is best-effort.
        if (started &&
            mounted &&
            epoch == _epoch &&
            !_resumed &&
            widget.item.kind != PlayableKind.live &&
            widget.startPosition > Duration.zero) {
          _resumed = true;
          try {
            await _player.seek(widget.startPosition);
          } catch (_) {}
        }
        return;
      }
      // Variant failed: move to the next one. NEVER retry the same
      // URL — its connection may still count server-side.
    }
    // Every variant failed: is another stream using the single
    // allowed connection? Best-effort check, short timeout; any
    // failure of the check itself just falls back to the generic text.
    final busy = await _isConnectionBusy();
    if (mounted && epoch == _epoch) {
      setState(() {
        _error = busy
            ? busyStillMessage
            : 'تعذّر تشغيل القناة — حاول مرة تانية';
        _isBuffering = false;
      });
    }
  }

  /// TS-style per the XCIPTV rule: the URL ends in .ts, or it has
  /// no extension at all on a live stream (the verified primary
  /// live form). VOD/container URLs (.mp4, .mkv, ...) are not
  /// TS-style and are never switched. The query string is ignored
  /// (only the path is examined).
  bool _isTsStyleUrl(String url) {
    final path = Uri.tryParse(url)?.path ?? url;
    if (path.endsWith('.ts')) return true;
    if (path.endsWith('.m3u8')) return false;
    final last = path.split('/').last;
    return widget.item.kind == PlayableKind.live && !last.contains('.');
  }

  /// v2.0 — one TS→HLS type-switch (XCIPTV binary behavior): when
  /// the current stream errors mid-playback and it is TS-style,
  /// rebuild the SAME stream forced as .m3u8 exactly once and
  /// resume at the same position.
  ///
  /// Returns true when a switch was started (the error is being
  /// handled by the switch, so the caller must NOT show the error
  /// state yet); false when no switch applies and the caller
  /// should show the existing error state. The .m3u8 URL comes
  /// from the same playbackUrls() list the open loop used — no new
  /// URL form is invented, and M3U sources (whose list holds only
  /// the listed URL) never switch. If the switched stream also
  /// fails, its error reaches the same listener, but
  /// [_typeSwitched] is already true, so the error state is shown
  /// and nothing loops. No slot re-check: this is the same session
  /// continuing, not a new connection.
  Future<bool> _tryTypeSwitch() async {
    // v3.1.0 — never switch a local file: it has no .m3u8 form.
    if (widget.localUri != null) return false;
    final current = _currentUrl;
    if (_typeSwitched || current == null) return false;
    if (!_isTsStyleUrl(current)) return false;
    final hls = _urls.firstWhere(
      (u) => u.endsWith('.m3u8'),
      orElse: () => '',
    );
    if (hls.isEmpty || hls == current) return false;
    _typeSwitched = true;
    final epoch = _epoch;
    final position = _player.state.position;
    if (mounted) {
      setState(() {
        _error = null;
        _isBuffering = true;
        _slowBuffering = false;
      });
    }
    try {
      // open() replaces the current media; no stop/reopen of a
      // buffering connection — the old one already errored.
      await _player.open(Media(hls));
    } catch (_) {
      // Errors also arrive via the error stream and are handled
      // there; if none arrives, do not leave a stuck spinner.
      if (mounted && epoch == _epoch) {
        setState(() {
          _error = 'تعذّر تشغيل القناة';
          _isBuffering = false;
        });
      }
      return true;
    }
    if (!mounted || epoch != _epoch) return true;
    _currentUrl = hls;
    // Resume at the same position. Live streams may ignore the
    // seek; a failed seek must never break the switch.
    try {
      await _player.seek(position);
    } catch (_) {}
    return true;
  }

  /// Best-effort account check: true when the account's single
  /// allowed connection is already in use by another stream.
  /// Uses the shared slot helper (v1.6): a failed check reads as
  /// "not busy" so playback is never blocked by the check itself.
  Future<bool> _isConnectionBusy() async {
    final source = widget.source;
    if (source is! XtreamAccount) return false;
    try {
      return await XtreamService()
          .isSlotBusy(source)
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      return false;
    }
  }

  /// Waits until playback starts, an error arrives, or the timeout
  /// hits. Returns true when playback started (or this open was
  /// superseded). After 8s of buffering with no first frame yet, the
  /// "slow connection" note is shown (v1.6) — the wait continues to
  /// the full 25s instead of failing fast.
  Future<bool> _waitForStart(int epoch, Duration timeout) async {
    final startedAt = DateTime.now();
    final deadline = startedAt.add(timeout);
    var slowShown = false;
    while (DateTime.now().isBefore(deadline)) {
      if (!mounted || epoch != _epoch) return true;
      if (_isPlaying) return true;
      if (_hadError) return false;
      if (!slowShown &&
          DateTime.now().difference(startedAt) >
              const Duration(seconds: 8)) {
        slowShown = true;
        if (mounted) setState(() => _slowBuffering = true);
      }
      await Future.delayed(const Duration(milliseconds: 200));
    }
    return _isPlaying;
  }

  Future<void> _toggleFullscreen() async {
    if (_isFullscreen) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      setState(() => _isFullscreen = false);
    } else {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      setState(() => _isFullscreen = true);
    }
  }

  /// ±10s seek (v1.8): jumps from the current position, clamped
  /// at zero. Works off the player's synchronous state — no extra
  /// stream subscription needed.
  Future<void> _seekBy(Duration delta) async {
    final target = _player.state.position + delta;
    await _player.seek(
      target < Duration.zero ? Duration.zero : target,
    );
  }

  Future<void> _setRate(double rate) async {
    setState(() => _rate = rate);
    await _player.setRate(rate);
  }

  void _cycleAspect() {
    setState(() => _fit = cycleAspectFit(_fit));
  }

  /// Audio/subtitle picker (v1.8): a bottom sheet listing the
  /// tracks media_kit found in this stream, plus "إيقاف الترجمة".
  /// Only offered when there is something to choose.
  bool get _hasTrackChoices =>
      _audioTracks.length > 1 || _subtitleTracks.isNotEmpty;

  String _trackLabel(String? title, String? language, String id) {
    if (title != null && title.isNotEmpty) return title;
    if (language != null && language.isNotEmpty) return language;
    return id;
  }

  Future<void> _showTrackSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1F1F1F),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'الصوت والترجمة',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              if (_audioTracks.length > 1) ...[
                const Text(
                  'الصوت',
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                ),
                for (final t in _audioTracks)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      _trackLabel(t.title, t.language, t.id),
                      style: const TextStyle(color: Colors.white),
                    ),
                    trailing: _currentAudioId == t.id
                        ? Icon(
                            Icons.check_rounded,
                            color: NetColors.accent,
                          )
                        : null,
                    onTap: () async {
                      await _player.setAudioTrack(t);
                      if (context.mounted) Navigator.of(context).pop();
                    },
                  ),
              ],
              if (_subtitleTracks.isNotEmpty) ...[
                const SizedBox(height: 4),
                const Text(
                  'الترجمة',
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'إيقاف الترجمة',
                    style: TextStyle(color: Colors.white),
                  ),
                  trailing: _currentSubtitleId == 'no'
                      ? Icon(
                          Icons.check_rounded,
                          color: NetColors.accent,
                        )
                      : null,
                  onTap: () async {
                    await _player.setSubtitleTrack(SubtitleTrack.no());
                    if (context.mounted) Navigator.of(context).pop();
                  },
                ),
                for (final t in _subtitleTracks)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      _trackLabel(t.title, t.language, t.id),
                      style: const TextStyle(color: Colors.white),
                    ),
                    trailing: _currentSubtitleId == t.id
                        ? Icon(
                            Icons.check_rounded,
                            color: NetColors.accent,
                          )
                        : null,
                    onTap: () async {
                      await _player.setSubtitleTrack(t);
                      if (context.mounted) Navigator.of(context).pop();
                    },
                  ),
              ],
              if (!_hasTrackChoices)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    'هاد البث ما فيه مسارات صوتية أو ترجمة إضافية',
                    style: TextStyle(color: Colors.white70),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// v3.0.2 — EPG for the playing channel, shown as a bottom sheet
  /// OVER the video. Playback is never paused or stopped: the
  /// sheet is a plain overlay and the player keeps running behind
  /// it. With no channel id / query wired (callers that predate
  /// the EPG wiring), the sheet shows the standard no-data line —
  /// never an error, never a block.
  static Future<List<Map<String, Object?>>> _emptyEpgQuery(
    String _,
    int _,
    int _,
  ) async =>
      const [];

  Future<void> _showEpg() async {
    await showEpgSheet(
      context,
      channelId: widget.epgChannelId ?? '',
      queryProgrammes: widget.epgQuery ?? _emptyEpgQuery,
      channelName: widget.item.name,
    );
  }

  @override
  void dispose() {
    _epoch++;
    // v3.0 — one last position report before the player goes away
    // (the user leaving mid-movie is exactly the resume case).
    _reportPosition();
    _resumeTimer?.cancel();
    _playingSub?.cancel();
    _bufferingSub?.cancel();
    _errorSub?.cancel();
    _tracksSub?.cancel();
    _trackSub?.cancel();
    // v3.0.5 — TV is landscape-only: never force portrait on exit.
    if (!widget.tvMode) {
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    }
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _player.dispose();
    super.dispose();
  }

  /// v3.0.5 — remote keys in TV mode. OK/Enter and the media
  /// play/pause keys toggle playback; Left/Right (and rewind /
  /// fast-forward keys) seek ±10 s — holding the key repeats the
  /// KeyDown on Android, which is the fast seek; Up/Down toggles
  /// the controls overlay. Back is NOT handled here: the PopScope
  /// above exits to details directly in TV mode.
  KeyEventResult _tvPlayerKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay) {
      if (_isPlaying) {
        _player.pause();
      } else {
        _player.play();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.mediaRewind) {
      _seekBy(const Duration(seconds: -10));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.mediaFastForward) {
      _seekBy(const Duration(seconds: 10));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      setState(() => _showControls = !_showControls);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // v3.0.5 — TV: Back exits to details directly (no
      // fullscreen-exit step — the player starts fullscreen and
      // stays that way).
      canPop: widget.tvMode ? true : !_isFullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _isFullscreen && !widget.tvMode) _toggleFullscreen();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          top: !_isFullscreen,
          bottom: !_isFullscreen,
          child: Focus(
            autofocus: widget.tvMode,
            onKeyEvent: widget.tvMode ? _tvPlayerKey : null,
            child: GestureDetector(
            onTap: () => setState(() => _showControls = !_showControls),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Center(
                  // v3.0.2 — portrait only: media_kit's default
                  // non-fullscreen theme puts the seek bar +
                  // bottom button bar at the very bottom edge of
                  // the Video widget, flush on the Android system
                  // navigation buttons. The normal theme is
                  // copied with both bottom margins raised by the
                  // system bottom inset + 10 px; the fullscreen
                  // theme is passed through untouched, and in
                  // landscape (_isFullscreen) the lift is 0, so
                  // fullscreen stays exactly as-is.
                  child: MaterialVideoControlsTheme(
                    normal: kDefaultMaterialVideoControlsThemeData.copyWith(
                      seekBarMargin: EdgeInsets.only(
                        left: 16,
                        right: 16,
                        bottom: portraitControlsBottomLift(
                          isFullscreen: _isFullscreen,
                          systemBottomInset:
                              MediaQuery.viewPaddingOf(context).bottom,
                        ),
                      ),
                      bottomButtonBarMargin: EdgeInsets.only(
                        left: 16,
                        right: 8,
                        bottom: portraitControlsBottomLift(
                          isFullscreen: _isFullscreen,
                          systemBottomInset:
                              MediaQuery.viewPaddingOf(context).bottom,
                        ),
                      ),
                    ),
                    fullscreen: kDefaultMaterialVideoControlsThemeDataFullscreen,
                    child: Video(
                      controller: _controller,
                      fit: _fit,
                    ),
                  ),
                ),
                if (_isBuffering && _error == null)
                  Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(color: Colors.white),
                        if (_waitingForSlot) ...[
                          const SizedBox(height: 12),
                          const Text(
                            busyWaitingMessage,
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.white, fontSize: 14),
                          ),
                        ] else if (_slowBuffering) ...[
                          const SizedBox(height: 12),
                          const Text(
                            'الاتصال بطيء — عم نستنى أول صورة...',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.white, fontSize: 14),
                          ),
                        ],
                      ],
                    ),
                  ),
                if (_error != null)
                  Center(
                    child: Container(
                      margin: const EdgeInsets.all(24),
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: Colors.black87,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.error_outline_rounded,
                            color: Colors.white,
                            size: 40,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            _error!,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                            ),
                          ),
                          const SizedBox(height: 16),
                          FilledButton(
                            onPressed: _open,
                            child: const Text('إعادة المحاولة'),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (_showControls && _error == null)
                  _controlsOverlay(),
              ],
            ),
          ),
          ),
        ),
      ),
    );
  }

  Widget _titleText() {
    return Text(
      widget.item.name,
      textAlign: TextAlign.center,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 16,
        fontWeight: FontWeight.bold,
      ),
    );
  }

  Widget _controlsOverlay() {
    return Stack(
      children: [
        IgnorePointer(
          child: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.black54, Colors.transparent, Colors.transparent, Colors.black54],
                stops: [0.0, 0.25, 0.75, 1.0],
              ),
            ),
          ),
        ),
        PositionedDirectional(
          top: 8,
          start: 8,
          child: IconButton(
            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white, size: 28),
            onPressed: () {
              if (_isFullscreen) {
                _toggleFullscreen();
              } else {
                Navigator.of(context).pop();
              }
            },
          ),
        ),
        PositionedDirectional(
          top: 8,
          end: 8,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Playback speed (v1.8).
              PopupMenuButton<double>(
                tooltip: 'سرعة التشغيل',
                icon: Text(
                  '${_rate == _rate.truncateToDouble() ? _rate.toInt() : _rate}x',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
                color: const Color(0xFF1F1F1F),
                onSelected: _setRate,
                itemBuilder: (context) => [
                  for (final r in playbackRates)
                    PopupMenuItem<double>(
                      value: r,
                      child: Text(
                        '${r == r.truncateToDouble() ? r.toInt() : r}x',
                        style: TextStyle(
                          color: r == _rate
                              ? NetColors.accent
                              : Colors.white,
                          fontWeight: r == _rate
                              ? FontWeight.bold
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                ],
              ),
              // Aspect ratio (v1.8): fit → fill → stretch.
              TextButton(
                onPressed: _cycleAspect,
                style: TextButton.styleFrom(
                  foregroundColor: Colors.white,
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  aspectFitLabel(_fit),
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
              ),
              // EPG (v3.0.2, live only): programme guide for the
              // playing channel, shown as a sheet over the video
              // — playback keeps running behind it.
              if (widget.item.kind == PlayableKind.live)
                PlayerEpgButton(onPressed: _showEpg),
              // Audio/subtitle tracks (v1.8): only when the stream
              // actually offers a choice.
              if (_hasTrackChoices)
                IconButton(
                  icon: const Icon(
                    Icons.closed_caption_rounded,
                    color: Colors.white,
                    size: 26,
                  ),
                  tooltip: 'الصوت والترجمة',
                  onPressed: _showTrackSheet,
                ),
              IconButton(
                icon: Icon(
                  _isFullscreen
                      ? Icons.fullscreen_exit_rounded
                      : Icons.fullscreen_rounded,
                  color: Colors.white,
                  size: 28,
                ),
                onPressed: _toggleFullscreen,
              ),
            ],
          ),
        ),
        Align(
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // -10s (v1.8).
              IconButton(
                icon: const Icon(
                  Icons.replay_10_rounded,
                  color: Colors.white,
                  size: 44,
                ),
                tooltip: 'رجّع 10 ثواني',
                onPressed: () => _seekBy(const Duration(seconds: -10)),
              ),
              const SizedBox(width: 8),
              IconButton(
                icon: Icon(
                  _isPlaying
                      ? Icons.pause_circle_filled_rounded
                      : Icons.play_circle_filled_rounded,
                  color: Colors.white,
                  size: 64,
                ),
                onPressed: () {
                  if (_isPlaying) {
                    _player.pause();
                  } else {
                    _player.play();
                  }
                },
              ),
              const SizedBox(width: 8),
              // +10s (v1.8).
              IconButton(
                icon: const Icon(
                  Icons.forward_10_rounded,
                  color: Colors.white,
                  size: 44,
                ),
                tooltip: 'قدّم 10 ثواني',
                onPressed: () => _seekBy(const Duration(seconds: 10)),
              ),
            ],
          ),
        ),
        // v3.0.3 item 2 (portrait only): the title floats ABOVE
        // the raised seek-bar cluster instead of at `bottom: 12`
        // on top of the bar, where it ate every drag — and it is
        // wrapped in IgnorePointer so taps pass through to the
        // seek bar below. Landscape (fullscreen) is untouched:
        // bottom 12, no IgnorePointer.
        PositionedDirectional(
          bottom: _isFullscreen
              ? 12
              : portraitTitleBottom(
                  systemBottomInset:
                      MediaQuery.viewPaddingOf(context).bottom,
                ),
          start: 16,
          end: 16,
          child: _isFullscreen
              ? _titleText()
              : IgnorePointer(child: _titleText()),
        ),
      ],
    );
  }
}
