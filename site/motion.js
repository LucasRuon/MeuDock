// Motion of the dock, ported from the app: PanelOpening.swift and DockView.swift. Pure functions only.
(function (root) {
  'use strict';

  // DockMetrics and the default icon sizes of the app.
  const ICON = 64;
  const MAGNIFIED = 72;
  const RANGE = 2.4; // Icon sizes from the pointer to where magnification ends.
  const SPACING = 4;
  const PADDING = 8;
  const SEPARATOR = 14;
  const ENTER = 0.23;
  const LEAVE = 0.2;

  // PanelOpening.liquid: instant, width and height as fractions of the finished panel.
  const KEYFRAMES = [[0, 0.3, 0], [0.17, 0.34, 0.22], [0.33, 0.4, 0.35], [0.5, 0.52, 0.51],
    [0.67, 0.68, 0.65], [0.83, 0.9, 0.86], [1, 1, 1]];
  const DURATION = 0.75;
  const CONTENT_DELAY = 0.6; // Fraction of the duration.
  const CONTENT_FADE = 0.25; // Fraction of the duration.
  const WINDOW_FADE = 0.05;
  const REDUCED_FADE = 0.12;
  const CLOSING = 0.09;
  const CLOSED_WIDTH = 0.9;
  const CLOSED_HEIGHT = 0.6;
  const FOOT = 16;
  const LIP = 2;
  const PANEL_RADIUS = 24;

  const clamp = (value, low, high) => Math.min(Math.max(value, low), high);
  const lerp = (a, b, f) => a + (b - a) * f;

  // How much an icon grows with the pointer `distance` away from its resting center.
  function scale(distance, icon = ICON) {
    const range = icon * RANGE;
    const away = Math.abs(distance);
    if (away >= range) return 1;
    return 1 + (MAGNIFIED / ICON - 1) * (Math.cos(Math.PI * away / range) + 1) / 2;
  }

  // Width and height at instant `t` (0 to 1) of the opening, straight between the keyframes.
  function liquidSize(t) {
    const next = KEYFRAMES.findIndex((frame) => frame[0] >= t);
    if (next <= 0) {
      const edge = t <= 0 ? KEYFRAMES[0] : KEYFRAMES[KEYFRAMES.length - 1];
      return { width: edge[1], height: edge[2] };
    }
    const a = KEYFRAMES[next - 1];
    const b = KEYFRAMES[next];
    const f = (t - a[0]) / (b[0] - a[0]);
    return { width: lerp(a[1], b[1], f), height: lerp(a[2], b[2], f) };
  }

  // The top is a dome until 65% of the time and from there closes, in a straight line, to the theme radius.
  function topRadius(t, half, height, foot, theme) {
    const dome = Math.max(Math.min(half, height - foot), 0);
    const flat = clamp((t - 0.65) / 0.35, 0, 1);
    return dome + (theme - dome) * flat;
  }

  // Foot on each side: negative flares outward (joined to the bar), positive rounds the corner.
  function fittedFoot(half, height, foot) {
    const wide = Math.max(half, 1);
    const tall = Math.max(height, 2);
    return Math.max(Math.min(foot, wide, tall / 2), -tall / 2);
  }

  // SVG path of the outline. `point` maps (u along the bar, v away from it) to drawing coordinates.
  // When open, the side on the bar is not drawn.
  function outlinePath(outline, center, point, closed) {
    const half = Math.max(outline.half, 1);
    const height = Math.max(outline.height, 2);
    const foot = fittedFoot(outline.half, outline.height, outline.foot);
    const rise = Math.abs(foot);
    const radius = Math.max(Math.min(outline.radius, half, height - rise), 0);
    const left = center - half;
    const right = center + half;
    const at = (u, v) => point(u, v).map((n) => Math.round(n * 100) / 100).join(' ');
    let path = 'M' + at(left + foot, 0)
      + 'Q' + at(left, 0) + ' ' + at(left, rise)
      + 'L' + at(left, height - radius)
      + 'Q' + at(left, height) + ' ' + at(left + radius, height)
      + 'L' + at(right - radius, height)
      + 'Q' + at(right, height) + ' ' + at(right, height - radius)
      + 'L' + at(right, rise)
      + 'Q' + at(right, 0) + ' ' + at(right - foot, 0);
    if (closed) path += 'Z';
    return path;
  }

  // The border line runs half a point inside the outline.
  function lineOutline(outline) {
    return { half: outline.half - 0.5, height: outline.height - 1, radius: outline.radius - 0.5, foot: outline.foot };
  }

  // Where the outline touches the bar, from one foot tip to the other.
  function base(outline, center) {
    const reach = Math.max(outline.half, 1) - fittedFoot(outline.half, outline.height, outline.foot);
    return [center - reach, center + reach];
  }

  // Closing only shrinks the outline from where it is.
  function closedOutline(outline) {
    return { half: outline.half * CLOSED_WIDTH, height: outline.height * CLOSED_HEIGHT,
      radius: outline.radius, foot: outline.foot };
  }

  function mixOutline(a, b, f) {
    return { half: lerp(a.half, b.half, f), height: lerp(a.height, b.height, f),
      radius: lerp(a.radius, b.radius, f), foot: lerp(a.foot, b.foot, f) };
  }

  // Cubic Bezier timing curve: progress at fraction `x` of the time.
  function bezier(x1, y1, x2, y2) {
    const axis = (s, a, b) => 3 * (1 - s) * (1 - s) * s * a + 3 * (1 - s) * s * s * b + s * s * s;
    return function (x) {
      if (x <= 0) return 0;
      if (x >= 1) return 1;
      let low = 0;
      let high = 1;
      for (let i = 0; i < 30; i++) {
        const s = (low + high) / 2;
        if (axis(s, x1, x2) < x) low = s; else high = s;
      }
      return axis((low + high) / 2, y1, y2);
    };
  }

  root.MeuDockMotion = Object.freeze({
    ICON, MAGNIFIED, RANGE, SPACING, PADDING, SEPARATOR, ENTER, LEAVE,
    KEYFRAMES, DURATION, CONTENT_DELAY, CONTENT_FADE, WINDOW_FADE, REDUCED_FADE, CLOSING,
    CLOSED_WIDTH, CLOSED_HEIGHT, FOOT, LIP, PANEL_RADIUS,
    clamp, scale, liquidSize, topRadius, fittedFoot, outlinePath, lineOutline, base, closedOutline, mixOutline,
    easeOut: bezier(0, 0, 0.58, 1),
    easeIn: bezier(0.42, 0, 1, 1),
  });
}(window));
