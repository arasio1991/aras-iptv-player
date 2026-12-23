import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../models.dart';
import '../netflix_theme.dart';

/// Decode size for a poster shown at [width]×[height] logical px
/// (v3.0.3 item 8, Glide-style): decode at the DISPLAYED size in
/// physical pixels, never the full file — a 500 px-wide file shown
/// at 110 px costs the decode + memory of 110 px, not 500.
({int width, int height}) posterDecodeSize({
  required double width,
  required double height,
  required double devicePixelRatio,
}) {
  final w = (width * devicePixelRatio).ceil().clamp(1, 4096);
  final h = (height * devicePixelRatio).ceil().clamp(1, 4096);
  return (width: w, height: h);
}

/// IMDb rating badge (v1.8): a small dark chip with an amber star
/// and the rating to one decimal ("★ 7.8"). Returns an empty box
/// when there is no rating — a missing rating is never invented.
class RatingBadge extends StatelessWidget {
  final double rating;

  const RatingBadge({super.key, required this.rating});

  @override
  Widget build(BuildContext context) {
    if (!hasRating(rating)) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.star_rounded,
            color: NetColors.star,
            size: 13,
          ),
          const SizedBox(width: 2),
          Text(
            ratingText(rating),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}

/// A movie/series poster (v1.7).
///
/// Server-protection rules (NON-NEGOTIABLE):
/// - LAZY: only widgets actually built by a scrolling list/rail
///   ever request their image — nothing preloads off-screen.
/// - DISK-CACHED: CachedNetworkImage stores each poster on disk, so
///   a poster downloads once, ever.
/// - BOUNDED: rails and grids only ever show a handful of posters
///   at once, so concurrent downloads stay in single digits.
/// - NO RETRY LOOP: a failed image shows the static placeholder
///   icon and never retries by itself.
/// - LIVE CHANNELS never use this widget: their logos stay static
///   icons (v1.6 rule) — panel-hosted logo bursts trip the flood
///   block.
class PosterImage extends StatelessWidget {
  final String url;
  final double width;
  final double height;
  final IconData fallbackIcon;
  final BorderRadius borderRadius;

  /// Dark placeholder (v1.8): the browsing screens are dark, so a
  /// missing/loading poster shows a dark tile with a light icon.
  /// Light screens keep the old light-blue placeholder.
  final bool dark;

  const PosterImage({
    super.key,
    required this.url,
    required this.width,
    required this.height,
    this.fallbackIcon = Icons.movie_rounded,
    this.borderRadius = const BorderRadius.all(Radius.circular(12)),
    this.dark = false,
  });

  @override
  Widget build(BuildContext context) {
    if (url.isEmpty) return _placeholder();
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final size = posterDecodeSize(
      width: width,
      height: height,
      devicePixelRatio: dpr,
    );
    return ClipRRect(
      borderRadius: borderRadius,
      child: CachedNetworkImage(
        imageUrl: url,
        width: width,
        height: height,
        fit: BoxFit.cover,
        // While loading: the same static placeholder — no spinner
        // storm, no extra requests.
        placeholder: (context, url) => _placeholder(),
        errorWidget: (context, url, error) => _placeholder(),
        // Decode at the displayed size in physical pixels (v3.0.3
        // item 8): a poster shown at ~110 px costs the decode +
        // memory of ~110 px, not the full file.
        memCacheWidth: size.width,
        memCacheHeight: size.height,
        fadeInDuration: const Duration(milliseconds: 150),
      ),
    );
  }

  Widget _placeholder() {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: dark ? NetColors.placeholder : const Color(0xFFE0F2FE),
        borderRadius: borderRadius,
      ),
      child: Icon(
        fallbackIcon,
        color: dark ? Colors.white70 : const Color(0xFF0284C7),
        size: 32,
      ),
    );
  }
}

/// A Netflix-style poster card: poster on top (with an IMDb rating
/// badge when the panel gave one), name below. Used for
/// movies/series in rails and grids.
class PosterCard extends StatelessWidget {
  final String name;
  final String posterUrl;
  final IconData fallbackIcon;
  final VoidCallback onTap;
  final double width;

  /// IMDb rating (0 = none — no badge is shown). v1.8.
  final double rating;

  /// Dark card (v1.8): browsing screens are dark.
  final bool dark;

  const PosterCard({
    super.key,
    required this.name,
    required this.posterUrl,
    required this.fallbackIcon,
    required this.onTap,
    this.width = 110,
    this.rating = 0,
    this.dark = false,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                PosterImage(
                  url: posterUrl,
                  width: width,
                  height: width * 1.5,
                  fallbackIcon: fallbackIcon,
                  dark: dark,
                ),
                if (hasRating(rating))
                  PositionedDirectional(
                    bottom: 6,
                    start: 6,
                    child: RatingBadge(rating: rating),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 12,
                color: dark ? NetColors.text : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
