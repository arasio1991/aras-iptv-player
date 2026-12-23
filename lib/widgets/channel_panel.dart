import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../db.dart';
import '../models.dart';
import '../netflix_theme.dart';
import '../xtream_service.dart';
import 'epg_box.dart';

/// Channel EPG panel (v3.0.2 item 4) — the compact panel that opens
/// on the LEFT side of the Channels tab on first tap: a mini player
/// on top, the shared [EpgBox] directly below it.
///
/// - The mini player ([ChannelMiniPlayer]) owns its own media_kit
///   [Player] and follows the same single-connection discipline as
///   the full player: the previous channel's stream is STOPPED
///   before a new one opens (never two live connections), one
///   attempt per URL variant, one TS→HLS switch, no retry loops.
///   The panel player is disposed when the panel closes (the widget
///   leaves the tree) or when the tab is left (the tab closes the
///   panel — see LiveTab).
/// - The EPG box reuses [EpgBox]/[EpgQuery] from epg_box.dart —
///   nothing about EPG display is reimplemented here. A channel
///   with no EPG data shows the standard no-data line and playback
///   is never blocked by it.
///
/// The panel takes its video surface as a [Widget] ([ChannelEpgPanel.video])
/// so the panel UI stays widget-testable without native libmpv
/// (which `flutter test` on this host cannot load — see
/// test/v302_player_test.dart): production passes a
/// [ChannelMiniPlayer], tests pass a placeholder.

/// Empty EPG query: no database, no programmes — the box shows the
/// standard no-data line. Used for M3U accounts (no EPG sync).
Future<List<Map<String, Object?>>> emptyEpgQuery(
  String _,
  int _,
  int _,
) async =>
    const [];

/// TS-style per the XCIPTV rule (same as the full player): the URL
/// ends in .ts, or it has no extension at all on a live stream.
/// VOD/container URLs (.mp4, .mkv, ...) are never TS-style and are
/// never switched. The query string is ignored.
bool isTsStyleStreamUrl(String url, PlayableKind kind) {
  final path = Uri.tryParse(url)?.path ?? url;
  if (path.endsWith('.ts')) return true;
  if (path.endsWith('.m3u8')) return false;
  final last = path.split('/').last;
  return kind == PlayableKind.live && !last.contains('.');
}

/// Switch ordering, extracted so it is unit-testable without libmpv:
/// switching streams stops the old one BEFORE opening the new one —
/// the single-connection discipline. The widget passes the real
/// Player calls; tests pass recording fakes and assert the order.
Future<void> switchMiniPlayerStream({
  required Future<void> Function() stop,
  required Future<void> Function() open,
}) async {
  await stop();
  await open();
}

/// Pure session state for the mini player (unit-testable without
/// libmpv): which URLs are in play, which one is open, and whether
/// the one TS→HLS switch has already been used.
class MiniPlayerSession {
  List<String> urls = const [];
  String? currentUrl;
  bool typeSwitched = false;

  void begin(List<String> newUrls, String firstUrl) {
    urls = newUrls;
    currentUrl = firstUrl;
    typeSwitched = false;
  }

  void clear() {
    urls = const [];
    currentUrl = null;
    typeSwitched = false;
  }

  /// The .m3u8 switch target for the one TS→HLS switch, or null
  /// when no switch applies (already switched, not TS-style, or no
  /// .m3u8 form in the URL list).
  String? hlsTarget() {
    final current = currentUrl;
    if (typeSwitched || current == null) return null;
    if (!isTsStyleStreamUrl(current, PlayableKind.live)) return null;
    for (final u in urls) {
      if (u.endsWith('.m3u8') && u != current) return u;
    }
    return null;
  }

  void markSwitched(String url) {
    typeSwitched = true;
    currentUrl = url;
  }
}

/// Mini player: one live channel playing inside the channel panel,
/// with its own media_kit [Player].
///
/// Opens exactly like the full player (single attempt per URL
/// variant from [playbackUrls], 25 s for the first frame, slow
/// note after 8 s, slot wait for Xtream accounts), plus the one
/// TS→HLS type-switch on a mid-stream error. Switching channels
/// ([didUpdateWidget]) stops the old stream before opening the new
/// one — never two live connections.
class ChannelMiniPlayer extends StatefulWidget {
  final Channel channel;
  final PlaylistSource source;
  final StreamFormat format;
  final VoidCallback onFullscreen;

  const ChannelMiniPlayer({
    super.key,
    required this.channel,
    required this.source,
    this.format = StreamFormat.auto,
    required this.onFullscreen,
  });

  @override
  State<ChannelMiniPlayer> createState() => _ChannelMiniPlayerState();
}

class _ChannelMiniPlayerState extends State<ChannelMiniPlayer> {
  late final Player _player;
  late final VideoController _controller;
  final _session = MiniPlayerSession();

  bool _isPlaying = false;
  bool _isBuffering = true;
  String? _error;
  bool _waitingForSlot = false;
  bool _slowBuffering = false;

  int _epoch = 0;
  bool _hadError = false;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _bufferingSub;
  StreamSubscription<String>? _errorSub;

  @override
  void initState() {
    super.initState();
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
      if (_isPlaying) {
        final switched = await _tryTypeSwitch();
        if (!switched && mounted) {
          setState(() => _error = 'تعذّر تشغيل القناة');
        }
      }
    });
    _open();
  }

  @override
  void didUpdateWidget(ChannelMiniPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.channel.url != widget.channel.url) {
      _open();
    }
  }

  /// Opens (or re-opens after a channel switch): stop the previous
  /// stream FIRST, then run the variant loop for the new channel.
  /// [switchMiniPlayerStream] pins the stop-before-open order.
  Future<void> _open() async {
    final epoch = ++_epoch;
    _session.clear();
    await switchMiniPlayerStream(
      stop: _stopSafely,
      open: () => _openVariants(widget.channel, epoch),
    );
  }

  Future<void> _stopSafely() async {
    try {
      await _player.stop();
    } catch (_) {
      // The player may not have a stream yet; ignore.
    }
  }

  Future<void> _openVariants(Channel channel, int epoch) async {
    _hadError = false;
    if (mounted) {
      setState(() {
        _error = null;
        _isBuffering = true;
        _waitingForSlot = false;
        _slowBuffering = false;
      });
    }
    // Slot check (Xtream only — same as the full player): opening
    // while the slot is busy would get a 401 AND keep the slot
    // poisoned, so wait instead.
    if (widget.source is XtreamAccount) {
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
    final urls = playbackUrls(
      channel.toPlayableItem(),
      widget.format,
      allowVariants: widget.source.isXtream,
    );
    _session.begin(urls, urls.first);
    for (final url in urls) {
      _hadError = false;
      _session.currentUrl = url;
      if (mounted) setState(() => _slowBuffering = false);
      // A failed variant's connection may linger server-side:
      // stop before each attempt, never retry the same URL.
      await _stopSafely();
      if (!mounted || epoch != _epoch) return;
      try {
        await _player.open(Media(url));
      } catch (_) {
        // Errors also arrive via the error stream; handled below.
      }
      final started = await _waitForStart(epoch, const Duration(seconds: 25));
      if (started || !mounted || epoch != _epoch) return;
    }
    final busy = await _isConnectionBusy();
    if (mounted && epoch == _epoch) {
      setState(() {
        _error =
            busy ? busyStillMessage : 'تعذّر تشغيل القناة — حاول مرة تانية';
        _isBuffering = false;
      });
    }
  }

  /// One TS→HLS type-switch (same rule as the full player): when
  /// the current stream errors mid-playback and it is TS-style,
  /// rebuild the SAME stream forced as .m3u8 exactly once.
  Future<bool> _tryTypeSwitch() async {
    final target = _session.hlsTarget();
    if (target == null) return false;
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
      await _player.open(Media(target));
    } catch (_) {
      if (mounted && epoch == _epoch) {
        setState(() {
          _error = 'تعذّر تشغيل القناة';
          _isBuffering = false;
        });
      }
      return true;
    }
    if (!mounted || epoch != _epoch) return true;
    _session.markSwitched(target);
    try {
      await _player.seek(position);
    } catch (_) {}
    return true;
  }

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

  @override
  void dispose() {
    _epoch++;
    _playingSub?.cancel();
    _bufferingSub?.cancel();
    _errorSub?.cancel();
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            onTap: () {
              if (_isPlaying) {
                _player.pause();
              } else {
                _player.play();
              }
            },
            child: Video(
              controller: _controller,
              // No built-in controls: the panel draws its own
              // play/pause + fullscreen bar below.
              controls: NoVideoControls,
              fit: BoxFit.contain,
            ),
          ),
          if (_isBuffering && _error == null)
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(color: Colors.white),
                  if (_waitingForSlot) ...[
                    const SizedBox(height: 8),
                    const Text(
                      busyWaitingMessage,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ] else if (_slowBuffering) ...[
                    const SizedBox(height: 8),
                    const Text(
                      'الاتصال بطيء — عم نستنى أول صورة...',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
          if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                    ),
                    const SizedBox(height: 8),
                    FilledButton(
                      onPressed: _open,
                      child: const Text('إعادة المحاولة'),
                    ),
                  ],
                ),
              ),
            ),
          if (_error == null)
            PositionedDirectional(
              start: 0,
              end: 0,
              bottom: 0,
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Colors.black87],
                  ),
                ),
                child: Row(
                  children: [
                    IconButton(
                      icon: Icon(
                        _isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 26,
                      ),
                      tooltip: _isPlaying ? 'إيقاف مؤقت' : 'تشغيل',
                      onPressed: () {
                        if (_isPlaying) {
                          _player.pause();
                        } else {
                          _player.play();
                        }
                      },
                    ),
                    Expanded(
                      child: Text(
                        widget.channel.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(
                        Icons.fullscreen_rounded,
                        color: Colors.white,
                        size: 26,
                      ),
                      tooltip: 'ملء الشاشة',
                      onPressed: widget.onFullscreen,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The channel panel: mini player on top, EPG box below, in the
/// left-side area of the Channels tab. The channel list stays
/// visible on the right (the parent overlays this panel over the
/// left ~half of the list area).
class ChannelEpgPanel extends StatelessWidget {
  final Channel channel;

  /// Resolved EPG channel id (see [resolveEpgChannelId]) — '' when
  /// no id could be resolved; the box then shows the standard
  /// no-data line and playback is unaffected.
  final String epgChannelId;

  /// How programmes are fetched (see [EpgQuery]; [dbEpgQuery] for
  /// Xtream accounts, [emptyEpgQuery] for M3U).
  final EpgQuery queryProgrammes;

  /// The mini-player video surface — a [ChannelMiniPlayer] in
  /// production, a placeholder in tests (see the file doc comment).
  final Widget video;

  /// Closes the panel (stops the mini player).
  final VoidCallback onClose;

  /// Clock seam for tests — defaults to [DateTime.now].
  final DateTime Function()? now;

  const ChannelEpgPanel({
    super.key,
    required this.channel,
    required this.epgChannelId,
    required this.queryProgrammes,
    required this.video,
    required this.onClose,
    this.now,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.all(8),
      elevation: 0,
      color: NetColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: NetColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(
              start: 12,
              end: 4,
              top: 4,
              bottom: 0,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    channel.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: NetColors.text,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  color: NetColors.subtext,
                  tooltip: 'إغلاق',
                  onPressed: onClose,
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: video,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: EpgBox(
              // A new channel (or a newly resolved id) reloads the
              // box: it fetches in initState.
              key: ValueKey('epg-$epgChannelId-${channel.url}'),
              channelId: epgChannelId,
              queryProgrammes: queryProgrammes,
              channelName: channel.name,
              now: now,
            ),
          ),
        ],
      ),
    );
  }
}
