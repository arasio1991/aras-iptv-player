/// Downloads (v3.1.0) — pure logic, no I/O, no Flutter imports.
///
/// The actual download engine lives in the native Android foreground
/// service ([DownloadService.kt]) so a queue keeps running for hours
/// with the app closed. This file holds everything both sides agree
/// on: filename rules, quality discovery from panel data, resume
/// math, URL guards, and the queue-status model the UI renders.
///
/// QUALITY DISCOVERY — READ FIRST, because it is the honest limit
/// of the feature: Xtream's `get_vod_info` has NO quality-variants
/// list, and each movie is ONE stream id + ONE container file.
/// The panel therefore exposes "multiple qualities" for a title
/// only by listing the same title more than once with a quality
/// tag in the stream name (e.g. "Dune 2021 1080p" beside
/// "Dune 2021 720p"). [qualityOptions] groups exactly those real
/// entries and NEVER invents a quality: a title with one file
/// offers exactly one option (its tagged quality, or the untagged
/// "original file" option). A 360/480/720/1080 ladder is shown
/// only when the panel actually lists those variants.
library;

/// Download queue statuses (native service ↔ Dart UI contract).
enum DownloadStatus {
  /// In line, not started yet (includes waiting-for-Wi-Fi: see
  /// [DownloadItem.reason] == 'wifi').
  queued,

  /// Currently downloading (the one active item — the queue is
  /// strictly sequential).
  downloading,

  /// Paused by the user, or by a network loss (reason 'network').
  /// The partial file + byte offset are kept, so a resume costs
  /// no re-downloaded bytes.
  paused,

  /// Finished: clean stream close and (when the server provided
  /// one) size == expected total. Only then is the file published
  /// to its final location and playable.
  completed,

  /// Failed and needs a manual retry (HTTP error, size mismatch,
  /// storage error). The partial file is kept when one exists so
  /// a retry can resume instead of restarting.
  error;

  static DownloadStatus fromString(String? raw) => switch (raw) {
        'downloading' => DownloadStatus.downloading,
        'paused' => DownloadStatus.paused,
        'completed' => DownloadStatus.completed,
        'error' => DownloadStatus.error,
        _ => DownloadStatus.queued,
      };

  String get key => name;
}

/// One queue row, as reported by the native service (the service
/// NEVER sends the download URL back to Dart — it contains the
/// account credentials, so it stays native-side only).
class DownloadItem {
  final String id;
  final String mediaKey;
  final String kind; // 'movie' | 'episode'
  final String title;
  final String fileName;
  final DownloadStatus status;

  /// Pause/wait detail: 'user' | 'network' | 'wifi' | ''.
  final String reason;

  /// Bytes already on disk (staged partial for active items).
  final int downloaded;

  /// Expected total bytes, 0 when the server did not provide one.
  final int total;

  final int enqueuedAtMs;

  /// Local playback URI for completed items (content:// or file
  /// path). Null unless [status] == completed.
  final String? localUri;

  final String seriesTitle;
  final int season;
  final int episode;

  const DownloadItem({
    required this.id,
    required this.mediaKey,
    required this.kind,
    required this.title,
    required this.fileName,
    required this.status,
    this.reason = '',
    this.downloaded = 0,
    this.total = 0,
    this.enqueuedAtMs = 0,
    this.localUri,
    this.seriesTitle = '',
    this.season = 0,
    this.episode = 0,
  });

  factory DownloadItem.fromJson(Map<String, dynamic> json) {
    int asInt(dynamic v) {
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v) ?? 0;
      return 0;
    }

    return DownloadItem(
      id: json['id']?.toString() ?? '',
      mediaKey: json['mediaKey']?.toString() ?? '',
      kind: json['kind']?.toString() ?? 'movie',
      title: json['title']?.toString() ?? '',
      fileName: json['fileName']?.toString() ?? '',
      status: DownloadStatus.fromString(json['status']?.toString()),
      reason: json['reason']?.toString() ?? '',
      downloaded: asInt(json['downloaded']),
      total: asInt(json['total']),
      enqueuedAtMs: asInt(json['enqueuedAt']),
      localUri: json['localUri']?.toString(),
      seriesTitle: json['seriesTitle']?.toString() ?? '',
      season: asInt(json['season']),
      episode: asInt(json['episode']),
    );
  }

  /// 0.0–1.0 when the total is known, -1 (indeterminate) otherwise.
  double get progress =>
      total > 0 ? (downloaded / total).clamp(0.0, 1.0) : -1;

  bool get isActive => status == DownloadStatus.downloading;
  bool get isWaiting => status == DownloadStatus.queued;
  bool get isPaused => status == DownloadStatus.paused;
  bool get isCompleted =>
      status == DownloadStatus.completed && localUri != null;
  bool get isError => status == DownloadStatus.error;

  String get statusLabel => switch (status) {
        DownloadStatus.downloading => 'جارٍ التحميل',
        DownloadStatus.queued =>
          reason == 'wifi' ? 'بانتظار Wi-Fi' : 'في الانتظار',
        DownloadStatus.paused =>
          reason == 'network' ? 'متوقف — بانتظار النت' : 'متوقف مؤقتاً',
        DownloadStatus.completed => 'مكتمل',
        DownloadStatus.error => 'فشل — اضغط لإعادة المحاولة',
      };
}

/// Short Arabic explanation of a queue row's stored error reason
/// (v3.1.4) — shown under error rows so a failure is diagnosable
/// instead of a bare "فشل". The reason is the code the native
/// service stored at failure time ("storage", "size_mismatch",
/// "http_<code>", "error", "folder_permission"). Pure function,
/// unit-tested.
String downloadErrorText(String reason) {
  if (reason.startsWith('http_')) {
    return 'خطأ شبكة (${reason.substring(5)})';
  }
  // v3.1.7: the v3.1.6 native-detail suffix is removed (downloads
  // confirmed working) — generic messages again.
  return switch (reason) {
    'folder_permission' => 'إذن المجلد مفقود — أعد اختيار المجلد',
    'storage' => 'تعذر حفظ الملف — تحقق من المجلد أو المساحة',
    'size_mismatch' => 'حجم الملف غير مكتمل',
    'error' => 'خطأ غير معروف',
    _ => reason,
  };
}

/// First queued item by enqueue order — the next to start when
/// the active slot frees. Pure helper, unit-tested.
DownloadItem? nextWaiting(List<DownloadItem> items) {
  DownloadItem? best;
  for (final item in items) {
    if (item.status != DownloadStatus.queued) continue;
    if (best == null || item.enqueuedAtMs < best.enqueuedAtMs) {
      best = item;
    }
  }
  return best;
}

// ------------------------------------------------------------------
// Filenames
// ------------------------------------------------------------------

/// Characters Android filesystems (and MediaStore/SAF) reject.
final _illegalFileChars = RegExp(r'[/\\:*?"<>|]');

/// Control characters + trailing dots/spaces (Windows-unsafe and
/// trimmed by some file managers).
final _trailingDotsSpaces = RegExp(r'[.\s]+$');

/// A quality tag inside a stream name: 2160p/4K, 1080p, 720p,
/// 480p, 360p — or the bare number as a standalone token.
final _qualityTag = RegExp(
  r'\b(2160p|4k|1080p|720p|480p|360p|2160|1080|720|480|360)\b',
  caseSensitive: false,
);

/// "(1995)" anywhere, or a bare year at the very end.
final _parenYear = RegExp(r'\(\s*(?:19|20)\d{2}\s*\)');
final _trailingYear = RegExp(r'\b(?:19|20)\d{2}\s*$');

/// Strips everything a filename must not carry: illegal chars,
/// control chars, quality tags, year markers, extra whitespace.
/// Never returns an empty string.
String sanitizeFileName(String raw) {
  var s = raw.replaceAll(_illegalFileChars, ' ');
  s = s.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '');
  s = s.replaceAll(_qualityTag, ' ');
  s = s.replaceAll(_parenYear, ' ');
  s = s.replaceAll(_trailingYear, ' ');
  s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  s = s.replaceAll(_trailingDotsSpaces, '').trim();
  if (s.isEmpty) return 'untitled';
  // Keep filenames safely below filesystem limits.
  if (s.length > 120) s = s.substring(0, 120).trim();
  if (s.isEmpty) return 'untitled';
  return s;
}

/// Title as it should appear in a filename: sanitized, without
/// the year (the year is appended separately for movies).
String cleanTitleForFile(String title) => sanitizeFileName(title);

/// Movie filename: "{Title} {Year}.{ext}", or "{Title}.{ext}"
/// when no year is known. The extension comes from the stream
/// URL ([extensionFromUrl]), default mp4.
String movieFileName(String title, int year, String ext) {
  final clean = cleanTitleForFile(title);
  final e = ext.isEmpty ? 'mp4' : ext;
  if (year > 0) return '$clean $year.$e';
  return '$clean.$e';
}

/// Series filename: "{Series} S{SS}E{EE}.{ext}" (zero-padded).
String seriesFileName(
  String series,
  int season,
  int episode,
  String ext,
) {
  final clean = cleanTitleForFile(series);
  final e = ext.isEmpty ? 'mp4' : ext;
  final s = season.toString().padLeft(2, '0');
  final ep = episode.toString().padLeft(2, '0');
  return '$clean S${s}E$ep.$e';
}

// ------------------------------------------------------------------
// Quality discovery (see the header comment — never invent).
// ------------------------------------------------------------------

/// Quality in p-lines parsed from a stream name, or null when the
/// name carries no tag. '4k' maps to 2160.
int? extractQualityTag(String name) {
  final m = _qualityTag.firstMatch(name);
  if (m == null) return null;
  final tag = m.group(1)!.toLowerCase();
  if (tag == '4k') return 2160;
  return int.tryParse(tag.replaceAll('p', ''));
}

/// "1080p" style label for a quality value.
String qualityLabel(int quality) => '${quality}p';

/// Normalized title for grouping duplicate listings of the same
/// film: lowercased, quality tags + punctuation stripped,
/// whitespace collapsed — with the year canonicalized as a
/// suffix (`dune|2021`), so "Dune 2021 720p" groups with
/// "Dune (2021) 1080p" while "Blade Runner 2049" stays apart
/// from "Blade Runner". Two entries group together only when
/// this matches exactly.
String normalizeTitleForGrouping(String name) {
  var s = name.toLowerCase();
  // The year, wherever it sits (parens, or a standalone token
  // before a quality tag), becomes a canonical suffix.
  var year = '';
  final paren = _parenYear.firstMatch(s);
  if (paren != null) {
    year = paren.group(0)!.replaceAll(RegExp(r'[^0-9]'), '');
  } else {
    final token = RegExp(r'\b((?:19|20)\d{2})\b').firstMatch(s);
    if (token != null) year = token.group(1)!;
  }
  s = s.replaceAll(_parenYear, ' ');
  s = s.replaceAll(RegExp(r'\b(?:19|20)\d{2}\b'), ' ');
  s = s.replaceAll(_qualityTag, ' ');
  s = s.replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ');
  s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return year.isEmpty ? s : '$s|$year';
}

/// One real download choice for a movie: either a tagged quality
/// variant (a separate panel entry) or the untagged original file.
class DownloadQualityOption {
  /// Quality in p-lines, or null for the untagged original file.
  final int? quality;

  /// The panel entry to download for this option.
  final String streamUrl;

  final int streamId;

  const DownloadQualityOption({
    required this.quality,
    required this.streamUrl,
    required this.streamId,
  });

  String get label =>
      quality == null ? 'الجودة الأصلية' : qualityLabel(quality!);
}

/// Builds the quality picker options for [current] from [candidates]
/// (same-title panel entries, e.g. from a DB title search).
/// - Tagged variants of the same normalized title, one per
///   quality (first entry wins), highest first.
/// - The untagged original file is always offered when it is not
///   already covered by a tagged variant.
/// - A title with a single file yields exactly ONE option.
/// Never synthesizes a quality the panel does not list.
List<DownloadQualityOption> qualityOptions({
  required String currentUrl,
  required int currentStreamId,
  required String currentName,
  required List<({String url, int streamId, String name})> candidates,
}) {
  final base = normalizeTitleForGrouping(currentName);
  final byQuality = <int, DownloadQualityOption>{};
  var currentTagged = false;
  for (final c in candidates) {
    if (normalizeTitleForGrouping(c.name) != base) continue;
    final q = extractQualityTag(c.name);
    if (q == null) continue;
    byQuality.putIfAbsent(
      q,
      () => DownloadQualityOption(
        quality: q,
        streamUrl: c.url,
        streamId: c.streamId,
      ),
    );
    if (c.streamId == currentStreamId && c.url == currentUrl) {
      currentTagged = true;
    }
  }
  final options = byQuality.values.toList()
    ..sort((a, b) => b.quality!.compareTo(a.quality!));
  // The current file itself, when it carries no tag, is a real
  // variant of unknown quality — offer it as "original".
  if (!currentTagged) {
    options.add(
      DownloadQualityOption(
        quality: null,
        streamUrl: currentUrl,
        streamId: currentStreamId,
      ),
    );
  }
  // Defensive: never return an empty picker.
  if (options.isEmpty) {
    options.add(
      DownloadQualityOption(
        quality: null,
        streamUrl: currentUrl,
        streamId: currentStreamId,
      ),
    );
  }
  return options;
}

// ------------------------------------------------------------------
// URLs, extensions, resume math
// ------------------------------------------------------------------

/// True when a stream URL is a plain container file worth
/// downloading. HLS playlists (.m3u8) and raw TS segments are
/// live-style streams — downloading them would produce an
/// unplayable fragment, so they are refused.
bool isDownloadableUrl(String url) {
  final u = url.trim();
  if (u.isEmpty) return false;
  final path = u.split('?').first.split('#').first.toLowerCase();
  if (path.endsWith('.m3u8')) return false;
  if (path.endsWith('.ts')) return false;
  return true;
}

/// Container extension from a stream URL's path (mp4/mkv/avi/
/// mov/webm), or [fallback] when none is recognizable.
String extensionFromUrl(String url, [String fallback = 'mp4']) {
  final path = url.split('?').first.split('#').first;
  final dot = path.lastIndexOf('.');
  final slash = path.lastIndexOf('/');
  if (dot > slash && dot < path.length - 1) {
    final ext = path.substring(dot + 1).toLowerCase();
    if (const {'mp4', 'mkv', 'avi', 'mov', 'webm'}.contains(ext)) {
      return ext;
    }
  }
  return fallback;
}

/// HTTP Range header value for resuming at [offset] bytes.
String resumeRangeHeader(int offset) => 'bytes=$offset-';

/// Parses the total from a Content-Range header
/// ("bytes 100-199/12345" or "bytes */12345"). Null when the
/// header is absent or unparseable — the download then runs
/// without a known total (progress indeterminate).
int? parseContentRangeTotal(String? header) {
  if (header == null) return null;
  final m = RegExp(r'/(\d+)\s*$').firstMatch(header.trim());
  if (m == null) return null;
  return int.tryParse(m.group(1)!);
}

/// Human-readable size (e.g. "1.4 GB", "850 MB", "—" unknown).
String formatBytes(int bytes) {
  if (bytes <= 0) return '—';
  const units = ['B', 'KB', 'MB', 'GB'];
  var v = bytes.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  final text = v >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
  return '$text ${units[i]}';
}
