import 'package:flutter/material.dart';

import '../db.dart';
import '../netflix_theme.dart';

/// Shared EPG (electronic programme guide) widget — v3.0.2.
///
/// Used in two places:
/// - the full player ([PlayerScreen] EPG button), as a bottom sheet
///   over the still-playing video (see [showEpgSheet]);
/// - the channel panel (mini player + EPG box), inline.
///
/// Display-only: it reads programmes that are already in the local
/// SQLite database (see [AppDatabase.epgForChannel]) and never
/// downloads anything, never syncs, never writes. When a channel
/// has no EPG data it shows the standard line
/// "لا يوجد دليل برامج لهذه القناة حالياً" and nothing is blocked.
///
/// The widget takes a [channelId] and a [queryProgrammes] function
/// instead of a database handle, so it stays unit/widget-testable
/// without FFI SQLite (which cannot run inside a testWidgets zone)
/// and so any caller can supply the query. The ready-made adapter
/// for the real database is [dbEpgQuery].
///
/// Layout note: the programme list is a [ListView] with
/// [ListView.shrinkWrap] — embed it in a bounded height
/// ([SizedBox]/[Expanded], or the sheet below) so it can scroll
/// when the list is long.

/// Query function for EPG programmes: the rows of
/// `epg_programmes` for [channelId] whose window overlaps
/// [fromSeconds]..[toSeconds] (epoch seconds), ordered by `start`
/// ascending — exactly what [AppDatabase.epgForChannel] returns.
/// Row columns: id, channel_id, start, stop, title, description.
typedef EpgQuery = Future<List<Map<String, Object?>>> Function(
  String channelId,
  int fromSeconds,
  int toSeconds,
);

/// Adapter: turns [AppDatabase.epgForChannel] into an [EpgQuery].
EpgQuery dbEpgQuery(AppDatabase db) =>
    (channelId, fromSeconds, toSeconds) =>
        db.epgForChannel(channelId, fromSeconds, toSeconds);

/// One programme from `epg_programmes`. Times are epoch SECONDS.
class EpgProgramme {
  final String channelId;
  final int start;
  final int stop;
  final String title;
  final String description;

  const EpgProgramme({
    required this.channelId,
    required this.start,
    required this.stop,
    this.title = '',
    this.description = '',
  });

  /// Builds a programme from an `epg_programmes` row. Numeric
  /// columns are read leniently (`num` → `int`) so rows built by
  /// hand in tests behave the same as rows read from SQLite.
  factory EpgProgramme.fromRow(Map<String, Object?> row) {
    int asInt(Object? value) =>
        value is num ? value.toInt() : int.tryParse('$value') ?? 0;
    return EpgProgramme(
      channelId: '${row['channel_id'] ?? ''}',
      start: asInt(row['start']),
      stop: asInt(row['stop']),
      title: '${row['title'] ?? ''}',
      description: '${row['description'] ?? ''}',
    );
  }

  DateTime get startTime =>
      DateTime.fromMillisecondsSinceEpoch(start * 1000);
  DateTime get stopTime => DateTime.fromMillisecondsSinceEpoch(stop * 1000);
}

/// Result of [resolveEpgNowNext]: the programme on air at `now`
/// ([current], null in a gap between programmes), the next
/// programme to start ([next], null when nothing is scheduled
/// after `now`), and the programmes after that ([upcoming]).
class EpgNowNext {
  final EpgProgramme? current;
  final EpgProgramme? next;
  final List<EpgProgramme> upcoming;

  const EpgNowNext({
    this.current,
    this.next,
    this.upcoming = const [],
  });

  bool get isEmpty => current == null && next == null;
}

/// Pure, unit-testable now/next computation: given programme rows
/// (start ascending, as [AppDatabase.epgForChannel] returns) and
/// `now` in epoch seconds, returns the programme on air, the next
/// one, and the ones after it. Programmes that already ended are
/// ignored; a gap between programmes yields `current == null`
/// with `next` set to the next programme to start.
EpgNowNext resolveEpgNowNext(
  List<EpgProgramme> programmes,
  int nowSeconds,
) {
  EpgProgramme? current;
  EpgProgramme? next;
  final upcoming = <EpgProgramme>[];
  for (final p in programmes) {
    if (p.start <= nowSeconds && nowSeconds < p.stop) {
      current = p;
    } else if (p.start > nowSeconds) {
      if (next == null) {
        next = p;
      } else {
        upcoming.add(p);
      }
    }
    // p.stop <= nowSeconds: already over, ignored.
  }
  return EpgNowNext(current: current, next: next, upcoming: upcoming);
}

/// The exact line shown when a channel has no EPG data — also used
/// when the query fails, so a missing/failed guide never blocks
/// playback or the panel.
const String noEpgMessage = 'لا يوجد دليل برامج لهذه القناة حالياً';

/// How far back the query looks (to catch a programme that started
/// earlier and is still on air) and how far ahead (upcoming
/// programmes shown after the next one).
const Duration epgLookback = Duration(hours: 12);
const Duration epgLookahead = Duration(hours: 6);

/// Maximum upcoming programmes listed after the "next" one.
const int maxUpcomingProgrammes = 5;

String _hhmm(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Shows the EPG for [channelId] as a bottom sheet over whatever
/// is on screen. The video underneath keeps playing: the sheet is
/// a plain overlay and nothing here pauses or stops the player.
Future<void> showEpgSheet(
  BuildContext context, {
  required String channelId,
  required EpgQuery queryProgrammes,
  String? channelName,
  DateTime Function()? now,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF1F1F1F),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (context) => SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.65,
        child: EpgBox(
          channelId: channelId,
          queryProgrammes: queryProgrammes,
          channelName: channelName,
          now: now,
        ),
      ),
    ),
  );
}

/// EPG box: now playing + what's next + upcoming programmes for
/// one channel, from the local DB via [queryProgrammes].
class EpgBox extends StatefulWidget {
  final String channelId;

  /// How programmes are fetched (see [EpgQuery]; use [dbEpgQuery]
  /// for the real database, a fake in tests).
  final EpgQuery queryProgrammes;

  /// Channel display name for the header (optional).
  final String? channelName;

  /// Clock seam for tests — defaults to [DateTime.now].
  final DateTime Function()? now;

  const EpgBox({
    super.key,
    required this.channelId,
    required this.queryProgrammes,
    this.channelName,
    this.now,
  });

  @override
  State<EpgBox> createState() => _EpgBoxState();
}

class _EpgBoxState extends State<EpgBox> {
  late final Future<EpgNowNext> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<EpgNowNext> _load() async {
    final nowSeconds =
        ((widget.now ?? DateTime.now)()).millisecondsSinceEpoch ~/ 1000;
    final rows = await widget.queryProgrammes(
      widget.channelId,
      nowSeconds - epgLookback.inSeconds,
      nowSeconds + epgLookahead.inSeconds,
    );
    final programmes =
        rows.map(EpgProgramme.fromRow).toList(growable: false);
    return resolveEpgNowNext(programmes, nowSeconds);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<EpgNowNext>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(
            child: CircularProgressIndicator(color: Colors.white),
          );
        }
        // A failed query reads as "no EPG": the guide is
        // display-only and must never block playback or the panel.
        final resolved = snapshot.data;
        if (resolved == null || resolved.isEmpty) {
          return const Padding(
            padding: EdgeInsets.all(24),
            child: Center(
              child: Text(
                noEpgMessage,
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70, fontSize: 15),
              ),
            ),
          );
        }
        final current = resolved.current;
        final next = resolved.next;
        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          children: [
            Text(
              widget.channelName == null || widget.channelName!.isEmpty
                  ? 'دليل البرامج'
                  : 'دليل البرامج — ${widget.channelName}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 12),
            if (current != null) ...[
              _programmeTile(
                badge: 'الآن',
                badgeColor: NetColors.accent,
                programme: current,
                showDescription: true,
                showProgress: true,
                nowSeconds:
                    ((widget.now ?? DateTime.now)()).millisecondsSinceEpoch ~/
                        1000,
              ),
              const SizedBox(height: 12),
            ],
            if (next != null) ...[
              _programmeTile(
                badge: 'التالي',
                badgeColor: Colors.white54,
                programme: next,
                showDescription: false,
                showProgress: false,
              ),
              const SizedBox(height: 8),
            ],
            for (final p
                in resolved.upcoming.take(maxUpcomingProgrammes))
              _programmeTile(
                badge: null,
                badgeColor: Colors.white54,
                programme: p,
                showDescription: false,
                showProgress: false,
              ),
          ],
        );
      },
    );
  }

  Widget _programmeTile({
    required String? badge,
    required Color badgeColor,
    required EpgProgramme programme,
    required bool showDescription,
    required bool showProgress,
    int? nowSeconds,
  }) {
    final progress = showProgress && nowSeconds != null
        ? ((nowSeconds - programme.start) /
                (programme.stop - programme.start))
            .clamp(0.0, 1.0)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (badge != null)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: badgeColor,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  badge,
                  style: TextStyle(
                    color: NetColors.onAccent,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            if (badge != null) const SizedBox(width: 8),
            Expanded(
              child: Text(
                programme.title.isEmpty ? '—' : programme.title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${_hhmm(programme.startTime)} - ${_hhmm(programme.stopTime)}',
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ],
        ),
        if (showDescription && programme.description.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            programme.description,
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
        ],
        if (progress != null) ...[
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: progress,
            backgroundColor: Colors.white24,
            color: NetColors.accent,
          ),
        ],
      ],
    );
  }
}
