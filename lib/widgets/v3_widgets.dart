import 'package:flutter/material.dart';

import '../curated.dart';
import '../filters.dart';
import '../hero.dart';
import '../models.dart';
import '../netflix_theme.dart';
import '../random_pick.dart';
import '../ratings.dart';
import '../resume.dart';
import 'poster.dart';

/// Shared v3.0 widgets — the agreed design prototype, in Flutter.
///
/// Sizes/colors come straight from `Aras-IPTV-Design.css`:
/// background #0A0A0A, cards #161616, orange #FF7A00, gold #FFC107,
/// radius 16, rail cards 112 px wide / 168 px tall, grid 3 columns,
/// hero card 76% wide, aspect 3/4.15, morph button 44 px.

// --- Morph button -----------------------------------------------------

/// ONE button (v3.1.3: ALWAYS the 3-line hamburger, opening the
/// drawer — the old gear ↔ hamburger scroll morph is gone by user
/// request, and Settings is reached only via the drawer, where it
/// is the last item). The [hamburger] parameter is kept so the five
/// tab headers need no changes; it is ignored.
class MorphButton extends StatelessWidget {
  /// Kept for call-site compatibility; ignored since v3.1.3
  /// (the button always shows the hamburger).
  final bool hamburger;
  final VoidCallback onTap;

  const MorphButton({
    super.key,
    required this.hamburger,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 44,
      height: 44,
      child: Material(
        color: const Color(0x8C0A0A0A),
        shape: CircleBorder(
          side: BorderSide(
            color: NetColors.accent.withValues(alpha: 0.9),
            width: 1.5,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _burgerLine(scaleX: 1),
                const SizedBox(height: 5),
                _burgerLine(scaleX: 1),
                const SizedBox(height: 5),
                _burgerLine(scaleX: 1),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _burgerLine({required double scaleX}) {
    return Transform.scale(
      scaleX: scaleX,
      child: Container(
        width: 20,
        height: 2.2,
        decoration: BoxDecoration(
          color: NetColors.accent,
          borderRadius: BorderRadius.circular(99),
        ),
      ),
    );
  }
}

// --- IMDb rating --------------------------------------------------------

/// The IMDb rating as ONE structured unit (design round 2): star +
/// number together first, then "IMDb", then duration, then year —
/// never one text run (RTL bidi reordering put the star at the
/// wrong end). Missing parts are skipped, never invented.
///
/// The rating itself is resolved through [RatingsService] when one
/// is provided (OMDb first, panel fallback, >= 9.5 hidden); with
/// no service the panel rating is shown (still hidden >= 9.5).
class MetaLine extends StatelessWidget {
  final String title;
  final double panelRating;
  final Duration? duration;
  final int year;
  final RatingsService? ratings;
  final double fontSize;

  const MetaLine({
    super.key,
    required this.title,
    this.panelRating = 0,
    this.duration,
    this.year = 0,
    this.ratings,
    this.fontSize = 14,
  });

  @override
  Widget build(BuildContext context) {
    final ratingFuture = ratings?.ratingFor(
      title: title,
      panelRating: panelRating,
    );
    final durationFuture = ratings?.runtimeFor(title: title);
    return FutureBuilder<double?>(
      future: ratingFuture,
      initialData: displayRating(panelRating: panelRating),
      builder: (context, ratingSnap) {
        final rating = ratingSnap.data;
        return FutureBuilder<Duration?>(
          future: durationFuture,
          initialData: duration,
          builder: (context, durSnap) {
            final dur = durSnap.data ?? duration;
            final parts = <Widget>[];
            if (rating != null) {
              parts.add(_RatingUnit(rating: rating, fontSize: fontSize));
              parts.add(_dot(fontSize));
              parts.add(Text(
                'IMDb',
                style: TextStyle(
                  fontSize: fontSize,
                  fontWeight: FontWeight.w600,
                  color: const Color(0xFFE8E8E8),
                ),
              ));
            }
            if (dur != null) {
              if (parts.isNotEmpty) parts.add(_dot(fontSize));
              parts.add(Text(
                formatDurationHHMM(dur),
                style: TextStyle(
                  fontSize: fontSize,
                  fontWeight: FontWeight.w600,
                  color: const Color(0xFFE8E8E8),
                ),
              ));
            }
            if (year > 0) {
              if (parts.isNotEmpty) parts.add(_dot(fontSize));
              parts.add(Text(
                '$year',
                style: TextStyle(
                  fontSize: fontSize,
                  fontWeight: FontWeight.w600,
                  color: const Color(0xFFE8E8E8),
                ),
              ));
            }
            if (parts.isEmpty) return const SizedBox.shrink();
            return Wrap(
              spacing: 8,
              runSpacing: 2,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: parts,
            );
          },
        );
      },
    );
  }

  Widget _dot(double fontSize) => Text(
        '•',
        style: TextStyle(
          fontSize: fontSize,
          color: Colors.white.withValues(alpha: 0.55),
        ),
      );
}

class _RatingUnit extends StatelessWidget {
  final double rating;
  final double fontSize;

  const _RatingUnit({required this.rating, required this.fontSize});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.star_rounded, color: NetColors.star, size: fontSize + 2),
        const SizedBox(width: 4),
        Text(
          rating.toStringAsFixed(1),
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
        ),
      ],
    );
  }
}

// --- Poster cards ------------------------------------------------------

/// A rail/grid poster card (prototype `.card`): poster 2:3, title
/// below, rating + year under it, heart button top-left when
/// [onToggleFavorite] is given. Tap opens the detail screen —
/// never plays directly (hero cards have NO play button either).
class V3PosterCard extends StatelessWidget {
  final String name;
  final String posterUrl;
  final double panelRating;
  final int year;
  final bool isFavorite;
  final VoidCallback? onToggleFavorite;
  final VoidCallback onTap;
  final RatingsService? ratings;
  final double width;

  const V3PosterCard({
    super.key,
    required this.name,
    required this.posterUrl,
    this.panelRating = 0,
    this.year = 0,
    this.isFavorite = false,
    this.onToggleFavorite,
    required this.onTap,
    this.ratings,
    this.width = 112,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              children: [
                PosterImage(
                  url: posterUrl,
                  width: width,
                  height: width * 1.5,
                  fallbackIcon: Icons.movie_rounded,
                  dark: true,
                ),
                if (onToggleFavorite != null)
                  PositionedDirectional(
                    top: 8,
                    start: 8,
                    child: _FavButton(
                      isFavorite: isFavorite,
                      onTap: onToggleFavorite!,
                    ),
                  ),
              ],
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
            const SizedBox(height: 2),
            _CardSub(
              title: name,
              panelRating: panelRating,
              year: year,
              ratings: ratings,
            ),
          ],
        ),
      ),
    );
  }
}

class _FavButton extends StatelessWidget {
  final bool isFavorite;
  final VoidCallback onTap;

  const _FavButton({required this.isFavorite, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 30,
      height: 30,
      child: Material(
        color: Colors.black.withValues(alpha: 0.55),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: Icon(
            isFavorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            size: 16,
            color: isFavorite ? NetColors.accent : Colors.white,
          ),
        ),
      ),
    );
  }
}

/// Small "★ 8.8 • 2010" line under a card title (prototype
/// `.card .sub`). Rating resolved via OMDb when available.
class _CardSub extends StatelessWidget {
  final String title;
  final double panelRating;
  final int year;
  final RatingsService? ratings;

  const _CardSub({
    required this.title,
    required this.panelRating,
    required this.year,
    required this.ratings,
  });

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<double?>(
      future: ratings?.ratingFor(title: title, panelRating: panelRating),
      initialData: displayRating(panelRating: panelRating),
      builder: (context, snap) {
        final rating = snap.data;
        final parts = <String>[];
        if (rating != null) parts.add('★ ${rating.toStringAsFixed(1)}');
        if (year > 0) parts.add('$year');
        if (parts.isEmpty) return const SizedBox.shrink();
        return Text(
          parts.join(' • '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: NetColors.subtext,
          ),
        );
      },
    );
  }
}

// --- Hero carousel -----------------------------------------------------

/// The home hero carousel (design round 1): 10 movies/series, one
/// big card (76% wide, 3:4.15), poster + scrim + title + meta,
/// NEW badge for recently-added, dots below. No play button — tap
/// opens the detail screen. Scrolling the carousel updates the
/// dots; the carousel itself scrolls horizontally, the page
/// scrolls vertically.
class HeroCarousel extends StatefulWidget {
  final List<CuratedEntry> entries;
  final RatingsService? ratings;
  final void Function(CuratedEntry entry) onOpen;

  const HeroCarousel({
    super.key,
    required this.entries,
    required this.onOpen,
    this.ratings,
  });

  @override
  State<HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<HeroCarousel> {
  final _pageCtrl = PageController(viewportFraction: 0.78);
  int _page = 0;

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.entries.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: _heroHeight(context),
          child: PageView.builder(
            controller: _pageCtrl,
            itemCount: widget.entries.length,
            onPageChanged: (i) => setState(() => _page = i),
            itemBuilder: (context, index) {
              final entry = widget.entries[index];
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 7),
                child: _HeroCard(
                  entry: entry,
                  ratings: widget.ratings,
                  onTap: () => widget.onOpen(entry),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < widget.entries.length; i++)
              AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                width: i == _page ? 18 : 6,
                height: 6,
                margin: const EdgeInsets.symmetric(horizontal: 3),
                decoration: BoxDecoration(
                  color: i == _page
                      ? NetColors.accent
                      : const Color(0xFF3A3A3A),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
          ],
        ),
      ],
    );
  }

  double _heroHeight(BuildContext context) {
    final cardWidth = MediaQuery.sizeOf(context).width * 0.78 - 14;
    return cardWidth * 4.15 / 3;
  }
}

class _HeroCard extends StatelessWidget {
  final CuratedEntry entry;
  final RatingsService? ratings;
  final VoidCallback onTap;

  const _HeroCard({
    required this.entry,
    required this.ratings,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isNew = isRecentlyAdded(entry.added, DateTime.now());
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(24),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Stack(
          fit: StackFit.expand,
          children: [
            PosterImage(
              url: entry.posterUrl,
              width: 400,
              height: 550,
              fallbackIcon:
                  entry.isSeries ? Icons.tv_rounded : Icons.movie_rounded,
              dark: true,
              borderRadius: BorderRadius.zero,
            ),
            Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Color(0x47000000),
                    Color(0xF0000000),
                  ],
                  stops: [0.42, 0.64, 1.0],
                ),
              ),
            ),
            if (isNew)
              Positioned(
                top: 14,
                left: 14,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: NetColors.accent,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    'جديد',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: NetColors.onAccent,
                    ),
                  ),
                ),
              ),
            PositionedDirectional(
              start: 0,
              end: 0,
              bottom: 0,
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      entry.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                        height: 1.15,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 7),
                    MetaLine(
                      title: entry.name,
                      panelRating: entry.rating,
                      year: releaseYearFromTitle(entry.name),
                      ratings: ratings,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// --- Rails ---------------------------------------------------------------

/// A horizontal rail (prototype `.rail`): title row with an
/// optional "عرض الكل" link, then a horizontal list of cards.
class RailSection extends StatelessWidget {
  final String title;
  final VoidCallback? onShowAll;
  final List<Widget> cards;

  const RailSection({
    super.key,
    required this.title,
    required this.cards,
    this.onShowAll,
  });

  @override
  Widget build(BuildContext context) {
    if (cards.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: NetColors.text,
                  ),
                ),
                if (onShowAll != null)
                  GestureDetector(
                    onTap: onShowAll,
                    child: Text(
                      'عرض الكل',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: NetColors.accent,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 11),
          SizedBox(
            height: 240,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              itemCount: cards.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (_, i) => cards[i],
            ),
          ),
        ],
      ),
    );
  }
}

// --- Chips / search ------------------------------------------------------

/// One pill chip (prototype `.chip`): orange when selected.
class V3Chip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const V3Chip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? NetColors.accent : NetColors.surface,
          border: Border.all(
            color: selected ? NetColors.accent : NetColors.border,
          ),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: selected ? NetColors.onAccent : const Color(0xFFEDEDED),
          ),
        ),
      ),
    );
  }
}

/// Horizontal scrolling chip row (prototype `.chips`).
class ChipsRow extends StatelessWidget {
  final List<String> labels;
  final String selected;
  final ValueChanged<String> onSelected;

  const ChipsRow({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        itemCount: labels.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, i) => V3Chip(
          label: labels[i],
          selected: labels[i] == selected,
          onTap: () => onSelected(labels[i]),
        ),
      ),
    );
  }
}

/// Pill search box (prototype `.search-box`).
class V3SearchBox extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;
  final VoidCallback? onClear;

  const V3SearchBox({
    super.key,
    required this.controller,
    required this.hint,
    required this.onChanged,
    this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: NetColors.surface,
        border: Border.all(color: NetColors.border),
        borderRadius: BorderRadius.circular(999),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      child: Row(
        children: [
          const Icon(Icons.search_rounded, size: 20, color: NetColors.dim),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: controller,
              onChanged: onChanged,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: const TextStyle(color: NetColors.dim),
                border: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ),
          if (onClear != null && controller.text.isNotEmpty)
            GestureDetector(
              onTap: onClear,
              child: const Icon(
                Icons.close_rounded,
                size: 18,
                color: NetColors.dim,
              ),
            ),
        ],
      ),
    );
  }
}

/// Bottom spacer that absorbs the keyboard (v3.0.3, item 1).
///
/// The ONLY place on a screen allowed to depend on
/// `MediaQuery.viewInsets`: it reads ONLY `viewInsets.bottom` (+ the
/// static `padding.bottom`), so when the keyboard animates, ONLY
/// this leaf SizedBox rebuilds — the heavy scroll views above it
/// never subscribe to viewInsets and never rebuild. [base] is the
/// static clearance the screen needs even with the keyboard closed
/// (e.g. 96 px above the bottom nav).
class V3KeyboardBottomSpacer extends StatelessWidget {
  final double base;
  const V3KeyboardBottomSpacer({super.key, this.base = 0});
  @override
  Widget build(BuildContext context) => SizedBox(
        height: base +
            MediaQuery.of(context).padding.bottom +
            MediaQuery.of(context).viewInsets.bottom,
      );
}

// --- Random ("ملل") button + genre sheet -------------------------------

/// The "ملل" button (v3.0.2): a 44 px-high pill with a dice icon
/// and the exact label "ملل", same dark fill + orange border as
/// the morph button, sitting in the top row beside the search box
/// (after the morph button, 10 px gap). Home / Movies / Series
/// open the genre sheet; Channels picks a random channel at once.
class V3RandomButton extends StatelessWidget {
  final VoidCallback onTap;

  const V3RandomButton({super.key, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: Material(
        color: const Color(0x8C0A0A0A),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
          side: BorderSide(
            color: NetColors.accent.withValues(alpha: 0.9),
            width: 1.5,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.casino_rounded,
                  size: 22,
                  color: NetColors.accent,
                ),
                SizedBox(width: 6),
                Text(
                  'ملل',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: NetColors.text,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The genre list for the "ملل" sheet: the full 23-chip IMDb list
/// in ENGLISH ONLY — no 'All' (a random pick needs a real genre).
List<String> get randomSheetGenres =>
    imdbGenres.where((g) => g != 'All').toList();

/// Opens the "ملل" genre sheet and returns the genre the user
/// picked, or null when the sheet was dismissed without picking.
/// The sheet itself only picks the genre; the caller then picks a
/// random title from that genre and opens its detail screen.
Future<String?> showRandomGenreSheet(BuildContext context) {
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: NetColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (context) => const RandomGenreSheet(),
  );
}

/// Bottom sheet for the "ملل" flow (v3.0.2): the first option is
/// "عشوائي" (any title, no genre dependency), then the 23 English
/// genre chips + one "فاجئني" button. The button stays disabled
/// until a genre (or "عشوائي") is picked; tapping it pops the sheet
/// with that choice.
class RandomGenreSheet extends StatefulWidget {
  const RandomGenreSheet({super.key});

  @override
  State<RandomGenreSheet> createState() => _RandomGenreSheetState();
}

class _RandomGenreSheetState extends State<RandomGenreSheet> {
  String? _genre;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          18,
          16,
          18,
          16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'اختار تصنيف',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: NetColors.text,
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                V3Chip(
                  label: randomAnyGenre,
                  selected: _genre == randomAnyGenre,
                  onTap: () => setState(() => _genre = randomAnyGenre),
                ),
                for (final genre in randomSheetGenres)
                  V3Chip(
                    label: genre,
                    selected: _genre == genre,
                    onTap: () => setState(() => _genre = genre),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _genre == null
                    ? null
                    : () => Navigator.of(context).pop(_genre),
                style: FilledButton.styleFrom(
                  backgroundColor: NetColors.accent,
                  foregroundColor: NetColors.onAccent,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                icon: const Icon(Icons.casino_rounded, size: 20),
                label: const Text(
                  'فاجئني',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// --- Continue Watching ---------------------------------------------------

/// One Continue Watching card: rail-sized poster + progress bar +
/// remaining time. Tap resumes from the saved position.
class ContinueWatchingCard extends StatelessWidget {
  final ResumeEntry entry;
  final VoidCallback onTap;

  const ContinueWatchingCard({
    super.key,
    required this.entry,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final remaining = entry.remaining;
    return SizedBox(
      width: 112,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            PosterImage(
              url: entry.cover,
              width: 112,
              height: 168,
              fallbackIcon:
                  entry.isSeries ? Icons.tv_rounded : Icons.movie_rounded,
              dark: true,
            ),
            const SizedBox(height: 8),
            Text(
              entry.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: NetColors.text,
              ),
            ),
            const SizedBox(height: 7),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: entry.progress,
                minHeight: 4,
                backgroundColor: const Color(0xFF2C2C2C),
                valueColor: AlwaysStoppedAnimation<Color>(
                  NetColors.accent,
                ),
              ),
            ),
            if (remaining != null) ...[
              const SizedBox(height: 5),
              Text(
                'متبقٍ ${formatRemainingHHMM(remaining)}',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: NetColors.subtext,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Empty state (prototype `.empty`): big icon + two lines.
class V3EmptyState extends StatelessWidget {
  final IconData icon;
  final String message;

  const V3EmptyState({
    super.key,
    required this.icon,
    required this.message,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 44, color: NetColors.dim),
          const SizedBox(height: 12),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 14,
              height: 1.8,
              color: NetColors.subtext,
            ),
          ),
        ],
      ),
    );
  }
}
