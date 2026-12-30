// ASCII Cloudscapes engine, ported from the user-provided
// "Lostcloud ASCII_Cloudscapes.html" (Gemini-generated). The noise generator,
// theme palettes, character sets and per-theme density algorithms are kept
// verbatim so the ready themes look identical in the player.

import { CHAR_SETS, THEMES } from './cloudscape/themes.js';
import { getCloudDensity } from './cloudscape/density.js';

export * from './cloudscape/themes.js';
export { getCloudDensity, sampleAdaptiveDensity } from './cloudscape/density.js';

const STAR_CHARS = ['✦', '✧', '★', '°', '.', '+', '*'];
const ORIG_BG_TOP = [24, 24, 26];
const ORIG_BG_BOTTOM = [40, 40, 44];
const FONT_FAMILY = "'Fira Code', 'Courier New', monospace";
const BODY_STEPS = 100;
const EDGE_T_STEPS = 32;
const EDGE_A_STEPS = 50;
const STAR_ALPHA_STEPS = 100;

function formatLerpRgba(a, b, t, alphaStr) {
  const clampT = t < 0 ? 0 : t > 1 ? 1 : t;
  const r = Math.round(a[0] + (b[0] - a[0]) * clampT);
  const g = Math.round(a[1] + (b[1] - a[1]) * clampT);
  const bl = Math.round(a[2] + (b[2] - a[2]) * clampT);
  return `rgba(${r}, ${g}, ${bl}, ${alphaStr})`;
}

// Quantize beat-scaled font sizes to 0.25px steps so the browser's glyph atlas
// stays warm instead of rasterizing a fresh fractional font size every frame.
export function quantizeFontSize(baseFontSize, scale) {
  const raw = Math.max(6, Math.min(30, baseFontSize * scale));
  return Math.round(raw * 4) / 4;
}

// Precompute quantized colour strings per theme so the hot ASCII cell loop does
// zero [r, g, b] array or rgba() string allocations.
function createThemePalette(theme, backdrop) {
  const bgTop = backdrop ? ORIG_BG_TOP : theme.bgTop;
  const bgBottom = backdrop ? ORIG_BG_BOTTOM : theme.bgBottom;
  const darkBgTop = [bgTop[0] * 0.7, bgTop[1] * 0.7, bgTop[2] * 0.7];

  const body = new Array(BODY_STEPS + 1);
  for (let i = 0; i <= BODY_STEPS; i++) {
    const normD = i / BODY_STEPS;
    const alphaStr = Math.min(1, normD * 1.4).toFixed(2);
    if (normD > 0.5) {
      body[i] = formatLerpRgba(theme.shadow, theme.mid, (normD - 0.5) * 2, alphaStr);
    } else {
      body[i] = formatLerpRgba(darkBgTop, theme.shadow, normD * 2, alphaStr);
    }
  }

  const star = new Array(STAR_ALPHA_STEPS + 1);
  const hlPrefix = `rgba(${theme.highlight[0]}, ${theme.highlight[1]}, ${theme.highlight[2]}, `;
  for (let i = 0; i <= STAR_ALPHA_STEPS; i++) {
    star[i] = `${hlPrefix}${(i / STAR_ALPHA_STEPS).toFixed(2)})`;
  }

  return {
    bgTopRgb: `rgb(${bgTop[0]},${bgTop[1]},${bgTop[2]})`,
    bgBottomRgb: `rgb(${bgBottom[0]},${bgBottom[1]},${bgBottom[2]})`,
    glowPrefix: `rgba(${theme.glowColor[0]},${theme.glowColor[1]},${theme.glowColor[2]}, `,
    glowZero: `rgba(${theme.glowColor[0]},${theme.glowColor[1]},${theme.glowColor[2]}, 0)`,
    mid: theme.mid,
    highlight: theme.highlight,
    body,
    star,
    edge: new Array((EDGE_T_STEPS + 1) * (EDGE_A_STEPS + 1)),
  };
}

function getCellFillStyle(palette, normD, edgeHighlight) {
  if (edgeHighlight > 0.35) {
    const t = Math.min(1, (edgeHighlight - 0.35) * 2);
    const alpha = Math.min(1, normD * 1.4);
    const ti = (t * EDGE_T_STEPS + 0.5) | 0;
    const ai = (alpha * EDGE_A_STEPS + 0.5) | 0;
    const idx = ti * (EDGE_A_STEPS + 1) + ai;
    let fill = palette.edge[idx];
    if (fill === undefined) {
      fill = formatLerpRgba(
        palette.mid,
        palette.highlight,
        ti / EDGE_T_STEPS,
        (ai / EDGE_A_STEPS).toFixed(2),
      );
      palette.edge[idx] = fill;
    }
    return fill;
  }
  return palette.body[(normD * BODY_STEPS + 0.5) | 0];
}

// Builds a renderer bound to one canvas. The React component drives it.
export function createCloudscape(canvas) {
  const ctx = canvas.getContext('2d');
  const state = {
    fontSize: 11,
    baseFontSize: 11,
    fontString: `11px ${FONT_FAMILY}`,
    charWidth: 6.6,
    charHeight: 11,
    cols: 0,
    rows: 0,
    width: 300,
    height: 90,
    speed: 1.0,
    themeKey: 'original',
    customTheme: null,
    charsetKey: 'auto',
    // Explicit ramp for a generated theme (variant or fixed-theme glyphs).
    ramp: null,
    signature: null,
    time: Math.random() * 100,
    stars: [],
  };

  // Reused previous-row density cache so each cell computes getCloudDensity once
  // instead of recomputing (c, r - 1) on the next row.
  let prevRow = new Float32Array(0);
  let initialized = false;
  let lastFont = '';
  let lastTextBaseline = '';
  let cachedPalette = null;
  let cachedPaletteTheme = null;
  let cachedPaletteBackdrop = false;
  let cachedBgGrad = null;
  let cachedBgPalette = null;
  let cachedBgHeight = 0;
  let cachedGlowGrad = null;
  let cachedGlowPalette = null;
  let cachedGlowWidth = 0;
  let cachedGlowHeight = 0;
  let cachedGlowAlpha = '';

  function initStars() {
    for (let i = 0; i < 45; i++) {
      state.stars.push({
        x: Math.random(),
        y: Math.random() * 0.75,
        char: STAR_CHARS[Math.floor(Math.random() * STAR_CHARS.length)],
        phase: Math.random() * Math.PI * 2,
        speed: 0.02 + Math.random() * 0.04,
      });
    }
  }
  initStars();

  function applyMetrics() {
    state.charWidth = state.fontSize * 0.6;
    state.charHeight = state.fontSize * 1.0;
    state.cols = Math.max(4, Math.floor(state.width / state.charWidth));
    state.rows = Math.max(4, Math.floor(state.height / state.charHeight));
    state.fontString = `${state.fontSize}px ${FONT_FAMILY}`;
    if (prevRow.length < state.cols) {
      prevRow = new Float32Array(state.cols);
    }
  }

  function resize(nextWidth, nextHeight) {
    const dpr = (typeof window !== 'undefined' && window.devicePixelRatio) || 1;
    const w = nextWidth || canvas.clientWidth || state.width;
    const h = nextHeight || canvas.clientHeight || state.height;
    const backingWidth = Math.max(1, Math.round(w * dpr));
    const backingHeight = Math.max(1, Math.round(h * dpr));
    if (
      initialized &&
      canvas.width === backingWidth &&
      canvas.height === backingHeight &&
      state.width === w &&
      state.height === h
    ) {
      return;
    }
    canvas.width = backingWidth;
    canvas.height = backingHeight;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    state.width = w;
    state.height = h;
    initialized = true;
    lastFont = '';
    lastTextBaseline = '';
    cachedBgGrad = null;
    cachedGlowGrad = null;
    applyMetrics();
  }

  function getPalette(theme, backdrop) {
    if (!cachedPalette || cachedPaletteTheme !== theme || cachedPaletteBackdrop !== backdrop) {
      cachedPalette = createThemePalette(theme, backdrop);
      cachedPaletteTheme = theme;
      cachedPaletteBackdrop = backdrop;
    }
    return cachedPalette;
  }

  function render(level = 0.6, tempo = 1) {
    const generated = state.themeKey === 'adaptive' && state.customTheme;
    const theme = generated ? state.customTheme : THEMES[state.themeKey] || THEMES.original;
    // Variants on a fixed theme keep that theme's own character ramps.
    const ramp = generated ? state.ramp || theme.ramp : theme.ramp;
    // The original look keeps its charcoal backdrop; every variant animates
    // on top of it so the glyphs carry the colours of the cover.
    const backdrop = theme.base === 'original';
    const chars = state.charsetKey === 'auto' ? ramp : CHAR_SETS[state.charsetKey] || ramp;
    const charCount = chars.length;
    const palette = getPalette(theme, backdrop);

    // tempo is a per-frame beat multiplier; speed stays the track's base wind.
    state.time += 0.008 * state.speed * Math.max(0, Math.min(20, tempo)) * (0.45 + level * 1.1);
    const time = state.time;
    const width = state.width;
    const height = state.height;

    // 1. Background gradient
    if (!cachedBgGrad || cachedBgPalette !== palette || cachedBgHeight !== height) {
      const bgGrad = ctx.createLinearGradient(0, 0, 0, height);
      bgGrad.addColorStop(0, palette.bgTopRgb);
      bgGrad.addColorStop(1, palette.bgBottomRgb);
      cachedBgGrad = bgGrad;
      cachedBgPalette = palette;
      cachedBgHeight = height;
    }
    ctx.fillStyle = cachedBgGrad;
    ctx.fillRect(0, 0, width, height);

    // Theme glow (brightens with the audio level)
    const glowAlpha = (0.2 + level * 0.3).toFixed(3);
    if (
      !cachedGlowGrad ||
      cachedGlowPalette !== palette ||
      cachedGlowWidth !== width ||
      cachedGlowHeight !== height ||
      cachedGlowAlpha !== glowAlpha
    ) {
      const glowGrad = ctx.createRadialGradient(
        width * 0.85,
        height * 0.35,
        10,
        width * 0.85,
        height * 0.35,
        width * 0.5,
      );
      glowGrad.addColorStop(0, `${palette.glowPrefix}${glowAlpha})`);
      glowGrad.addColorStop(1, palette.glowZero);
      cachedGlowGrad = glowGrad;
      cachedGlowPalette = palette;
      cachedGlowWidth = width;
      cachedGlowHeight = height;
      cachedGlowAlpha = glowAlpha;
    }
    ctx.fillStyle = cachedGlowGrad;
    ctx.fillRect(0, 0, width, height);

    // 2. Text setup (avoid re-assigning ctx.font / textBaseline when unchanged)
    if (state.fontString !== lastFont) {
      ctx.font = state.fontString;
      lastFont = state.fontString;
    }
    if (lastTextBaseline !== 'top') {
      ctx.textBaseline = 'top';
      lastTextBaseline = 'top';
    }

    let lastFillStyle = '';

    // 3. Stars
    const starColors = palette.star;
    for (let i = 0; i < state.stars.length; i++) {
      const star = state.stars[i];
      const alpha = 0.4 + 0.5 * Math.sin(time * 3 + star.phase);
      if (alpha <= 0) continue;
      const sx = (star.x * width + time * star.speed * 20) % width;
      const sy = star.y * height;
      const fill = starColors[(alpha * STAR_ALPHA_STEPS + 0.5) | 0];
      if (fill !== lastFillStyle) {
        ctx.fillStyle = fill;
        lastFillStyle = fill;
      }
      ctx.fillText(star.char, sx, sy);
    }

    // 4. ASCII grid (row-cached densities: computes each (c, r) once)
    const cols = state.cols;
    const rows = state.rows;
    const charWidth = state.charWidth;
    const charHeight = state.charHeight;
    const themeKey = state.themeKey;
    const customTheme = state.customTheme;
    if (prevRow.length < cols) {
      prevRow = new Float32Array(cols);
    }

    for (let r = 0; r < rows; r++) {
      const yPos = r * charHeight;
      for (let c = 0; c < cols; c++) {
        const d = getCloudDensity(c, r, time, themeKey, cols, rows, customTheme);
        let dAbove;
        if (r === 0) {
          prevRow[c] = d;
          if (d < -0.15) continue;
          dAbove = getCloudDensity(c, -1, time, themeKey, cols, rows, customTheme);
        } else {
          dAbove = prevRow[c];
          prevRow[c] = d;
          if (d < -0.15) continue;
        }

        const edgeHighlight = Math.max(0, (d - dAbove) * 2.2);

        const normD = Math.max(0, Math.min(1, (d + 0.15) / 0.85));
        let charIdx = Math.floor(normD * (charCount - 1));
        if (edgeHighlight > 0.35 && charIdx < charCount - 1) {
          charIdx = Math.min(charCount - 1, charIdx + 2);
        }
        const char = chars[charIdx];
        if (!char || char === ' ') continue;

        const fill = getCellFillStyle(palette, normD, edgeHighlight);
        if (fill !== lastFillStyle) {
          ctx.fillStyle = fill;
          lastFillStyle = fill;
        }
        ctx.fillText(char, c * charWidth, yPos);
      }
    }
  }

  resize();

  return {
    resize,
    render,
    // key: a theme name, or a generated theme object. options:
    //   base  — 'original' reuses the original look's charcoal backdrop,
    //   ramp  — glyph ramp to use instead of the variant's own,
    //   colors — { shadow, mid, highlight } palette for a fixed theme.
    setTheme(key, options = {}) {
      if (key && typeof key === 'object') {
        const themed = {
          ...key,
          ...(options.colors || {}),
          base: options.base || null,
        };
        const signature = `${themed.variant}:${themed.effects.phase.toFixed(3)}:${(themed.mid || []).join(',')}`;
        const same = state.signature === signature;
        state.customTheme = themed;
        state.themeKey = 'adaptive';
        state.ramp = options.ramp || themed.ramp || null;
        state.signature = signature;
        cachedPalette = null;
        if (!same) {
          state.time = Math.random() * 100;
          state.stars = [];
          initStars();
        }
      } else if (THEMES[key]) {
        state.customTheme = null;
        state.ramp = null;
        state.signature = null;
        state.themeKey = key === 'orig' ? 'original' : key;
        cachedPalette = null;
      }
    },
    setCharset(key) {
      if (key === 'auto' || CHAR_SETS[key]) state.charsetKey = key;
    },
    setDetail(px) {
      state.baseFontSize = Math.max(6, Math.min(24, Math.round(px)));
      state.fontSize = state.baseFontSize;
      applyMetrics();
    },
    // Beat zoom: scales the glyph grid in quantized 0.25px steps without
    // touching the canvas backing store or thrashing the glyph cache.
    setFontScale(scale) {
      const nextFontSize = quantizeFontSize(state.baseFontSize, scale);
      if (nextFontSize !== state.fontSize) {
        state.fontSize = nextFontSize;
        applyMetrics();
      }
    },
    setSpeed(x) {
      state.speed = Math.max(0, Math.min(3, x));
    },
  };
}
