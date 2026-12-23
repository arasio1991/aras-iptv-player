import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../netflix_theme.dart';
import '../widgets/poster.dart';

/// Focusable building blocks for the Android TV UI (v3.0.5).
///
/// Every interactive TV element goes through [TvFocusItem]: a single
/// [Focus] node that draws a clearly visible accent border when
/// focused, activates on OK/Enter, and optionally intercepts
/// D-pad-LEFT on the physically leftmost column to open the drawer
/// (the shell passes [onLeftEdge] only for left-edge items — in this
/// RTL app the leftmost visual column of a full grid row is
/// `index % columns == columns - 1`, and the last item of a partial
/// row; horizontal rails use their last item).
///
/// No scale animations: old TCL sets (Android 9, limited RAM) stay
/// smooth with border + background changes only.

/// A focusable row/card wrapper: accent border + surface lighten
/// when focused, OK/Enter activates [onTap], D-pad-LEFT fires
/// [onLeftEdge] when provided.
class TvFocusItem extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLeftEdge;
  final bool autofocus;
  final EdgeInsetsGeometry padding;
  final double borderRadius;

  const TvFocusItem({
    super.key,
    required this.child,
    this.onTap,
    this.onLeftEdge,
    this.autofocus = false,
    this.padding = EdgeInsets.zero,
    this.borderRadius = 14,
  });

  @override
  State<TvFocusItem> createState() => _TvFocusItemState();
}

class _TvFocusItemState extends State<TvFocusItem> {
  late final FocusNode _node;

  @override
  void initState() {
    super.initState();
    _node = FocusNode();
    _node.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter) {
      widget.onTap?.call();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft && widget.onLeftEdge != null) {
      widget.onLeftEdge!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final focused = _node.hasFocus;
    return Focus(
      focusNode: _node,
      autofocus: widget.autofocus,
      onKeyEvent: _onKey,
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: widget.padding,
          decoration: BoxDecoration(
            color: focused
                ? Colors.white.withValues(alpha: 0.10)
                : Colors.transparent,
            border: Border.all(
              color: focused ? NetColors.accent : Colors.transparent,
              width: focused ? 3 : 1,
            ),
            borderRadius: BorderRadius.circular(widget.borderRadius),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// A poster card for TV grids and rails: poster + title + rating/year
/// line, all in 10-foot sizes. [width] is the poster width; height is
/// 1.5x (same poster ratio as the phone grid).
class TvPosterCard extends StatelessWidget {
  final String name;
  final String posterUrl;
  final double panelRating;
  final int year;
  final double width;
  final VoidCallback onTap;
  final VoidCallback? onLeftEdge;
  final bool autofocus;

  const TvPosterCard({
    super.key,
    required this.name,
    required this.posterUrl,
    required this.panelRating,
    required this.year,
    required this.width,
    required this.onTap,
    this.onLeftEdge,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) {
    final parts = <String>[];
    if (panelRating > 0) parts.add('★ ${panelRating.toStringAsFixed(1)}');
    if (year > 0) parts.add('$year');
    return TvFocusItem(
      onTap: onTap,
      onLeftEdge: onLeftEdge,
      autofocus: autofocus,
      padding: const EdgeInsets.all(6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PosterImage(
            url: posterUrl,
            width: width,
            height: width * 1.5,
            fallbackIcon: Icons.movie_rounded,
            dark: true,
          ),
          const SizedBox(height: 10),
          Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 20,
              color: NetColors.text,
            ),
          ),
          if (parts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                parts.join(' • '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: NetColors.subtext,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A focusable filter chip (category / genre / year / rating).
class TvChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool autofocus;

  const TvChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) {
    return TvFocusItem(
      onTap: onTap,
      autofocus: autofocus,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      borderRadius: 24,
      child: _ChipBody(selected: selected, label: label),
    );
  }
}

class _ChipBody extends StatelessWidget {
  final bool selected;
  final String label;

  const _ChipBody({required this.selected, required this.label});

  @override
  Widget build(BuildContext context) {
    // The selected state is painted by the chip itself (accent fill);
    // the focus border comes from the wrapping TvFocusItem.
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
      decoration: BoxDecoration(
        color: selected ? NetColors.accent : NetColors.surface,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w700,
          color: selected ? NetColors.onAccent : NetColors.text,
        ),
      ),
    );
  }
}

/// One drawer row: icon + label, accent-tinted when active.
class TvDrawerItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  final bool autofocus;

  const TvDrawerItem({
    super.key,
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) {
    return TvFocusItem(
      onTap: onTap,
      autofocus: autofocus,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: active
                  ? NetColors.accent.withValues(alpha: 0.25)
                  : NetColors.surface,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              icon,
              color: active ? NetColors.accent : NetColors.text,
              size: 26,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 22,
                fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                color: active ? NetColors.accent : NetColors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The TV drawer panel (left side, same 8 items in the same order as
/// the phone drawer). The shell owns open/close state and the
/// hamburger button; this widget is only the panel content.
class TvSidebar extends StatelessWidget {
  final int activeIndex;
  final ValueChanged<int> onNavigate;
  final VoidCallback onOpenContinue;
  final VoidCallback onOpenDownloads;
  final VoidCallback onOpenSettings;
  final VoidCallback onClose;

  const TvSidebar({
    super.key,
    required this.activeIndex,
    required this.onNavigate,
    required this.onOpenContinue,
    required this.onOpenDownloads,
    required this.onOpenSettings,
    required this.onClose,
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
    return Container(
      width: 380,
      color: const Color(0xF0111111),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 16, 12),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'القائمة',
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w900,
                        color: NetColors.text,
                      ),
                    ),
                  ),
                  TvFocusItem(
                    onTap: onClose,
                    padding: const EdgeInsets.all(10),
                    borderRadius: 24,
                    child: const Icon(
                      Icons.close_rounded,
                      color: NetColors.subtext,
                      size: 28,
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: NetColors.border),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                children: [
                  for (var i = 0; i < items.length; i++)
                    TvDrawerItem(
                      icon: items[i].$2,
                      label: items[i].$3,
                      active: activeIndex == items[i].$1,
                      autofocus: i == 0,
                      onTap: () => onNavigate(items[i].$1),
                    ),
                  TvDrawerItem(
                    icon: Icons.play_circle_fill_rounded,
                    label: 'أكمل المشاهدة',
                    active: false,
                    onTap: onOpenContinue,
                  ),
                  // v3.1.0 — Downloads, just before Settings.
                  TvDrawerItem(
                    icon: Icons.download_rounded,
                    label: 'التحميلات',
                    active: false,
                    onTap: onOpenDownloads,
                  ),
                  TvDrawerItem(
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
