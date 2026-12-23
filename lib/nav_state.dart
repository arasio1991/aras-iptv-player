// Scroll-driven navigation state (v3.0) — pure helpers, unit-tested.
//
// These are the exact thresholds from the agreed design prototype
// (rounds 2, 9–12):
// - The morph button (gear → hamburger) flips at scroll > 50 px.
// - The bottom nav hides when scrolling DOWN past ~90 px and
//   returns when scrolling UP or near the top — with a fade.
// The home screen owns a [ScrollController] and feeds these
// helpers; the helpers decide, the widgets animate.

/// Scroll offset (px) past which the morph button shows the
/// hamburger instead of the gear.
const double morphScrollThreshold = 50;

/// Scroll offset (px) past which the bottom nav may hide on a
/// downward scroll.
const double navHideScrollThreshold = 90;

/// True when the morph button must show the hamburger (drawer)
/// state instead of the gear (settings) state.
bool morphShowsHamburger(double scrollOffset) =>
    scrollOffset > morphScrollThreshold;

/// True when a scroll event should HIDE the bottom nav: the user is
/// scrolling down past the threshold with more than a 4 px step
/// (the prototype's deadband — tiny jitters never hide the nav).
bool navShouldHide({
  required double offset,
  required double previousOffset,
}) =>
    offset > navHideScrollThreshold &&
    offset > previousOffset + 4;

/// True when a scroll event should SHOW the bottom nav again: the
/// user scrolled up by more than 4 px, or is back near the top.
bool navShouldShow({
  required double offset,
  required double previousOffset,
}) =>
    offset <= navHideScrollThreshold || offset < previousOffset - 4;
