// ASCII Cloudscapes engine, ported from the user-provided
// "Lostcloud ASCII_Cloudscapes.html" (Gemini-generated). The noise generator,
// theme palettes, character sets and per-theme density algorithms are kept
// verbatim so the ready themes look identical in the player.

import { CHAR_SETS, THEMES } from './cloudscape/themes.js';
import { getCloudDensity } from './cloudscape/density.js';

export * from './cloudscape/themes.js';
export { sampleAdaptiveDensity } from './cloudscape/density.js';

// --- Linear colour interpolation (RGB arrays) ---
function lerpColor(a, b, t) {
  const clampT = Math.max(0, Math.min(1, t));
  return [
    Math.round(a[0] + (b[0] - a[0]) * clampT),
    Math.round(a[1] + (b[1] - a[1]) * clampT),
    Math.round(a[2] + (b[2] - a[2]) * clampT),
  ];
}

const STAR_CHARS = ['✦', '✧', '★', '°', '.', '+', '*'];

// Builds a renderer bound to one canvas. The React component drives it.
export function createCloudscape(canvas) {
  const ctx = canvas.getContext('2d');
  const state = {
    fontSize: 11,
    baseFontSize: 11,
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
  }

  function resize() {
    const dpr = window.devicePixelRatio || 1;
    const w = canvas.clientWidth || state.width;
    const h = canvas.clientHeight || state.height;
    canvas.width = Math.max(1, Math.round(w * dpr));
    canvas.height = Math.max(1, Math.round(h * dpr));
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    state.width = w;
    state.height = h;
    applyMetrics();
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

    // tempo is a per-frame beat multiplier; speed stays the track's base wind.
    state.time += 0.008 * state.speed * Math.max(0, Math.min(20, tempo)) * (0.45 + level * 1.1);
    const time = state.time;
    const width = state.width;
    const height = state.height;

    // 1. Background gradient
    const bgTop = backdrop ? [24, 24, 26] : theme.bgTop;
    const bgBottom = backdrop ? [40, 40, 44] : theme.bgBottom;
    const bgGrad = ctx.createLinearGradient(0, 0, 0, height);
    bgGrad.addColorStop(0, `rgb(${bgTop.join(',')})`);
    bgGrad.addColorStop(1, `rgb(${bgBottom.join(',')})`);
    ctx.fillStyle = bgGrad;
    ctx.fillRect(0, 0, width, height);

    // Theme glow (brightens with the audio level)
    const glowGrad = ctx.createRadialGradient(
      width * 0.85,
      height * 0.35,
      10,
      width * 0.85,
      height * 0.35,
      width * 0.5,
    );
    glowGrad.addColorStop(
      0,
      `rgba(${theme.glowColor.join(',')}, ${(0.2 + level * 0.3).toFixed(3)})`,
    );
    glowGrad.addColorStop(1, `rgba(${theme.glowColor.join(',')}, 0)`);
    ctx.fillStyle = glowGrad;
    ctx.fillRect(0, 0, width, height);

    // 2. Text setup
    ctx.font = `${state.fontSize}px 'Fira Code', 'Courier New', monospace`;
    ctx.textBaseline = 'top';

    // 3. Stars
    for (let i = 0; i < state.stars.length; i++) {
      const star = state.stars[i];
      const sx = (star.x * width + time * star.speed * 20) % width;
      const sy = star.y * height;
      const alpha = 0.4 + 0.5 * Math.sin(time * 3 + star.phase);
      ctx.fillStyle = `rgba(${theme.highlight.join(',')}, ${alpha.toFixed(2)})`;
      ctx.fillText(star.char, sx, sy);
    }

    // 4. ASCII grid
    for (let r = 0; r < state.rows; r++) {
      const yPos = r * state.charHeight;
      for (let c = 0; c < state.cols; c++) {
        const xPos = c * state.charWidth;
        const d = getCloudDensity(
          c,
          r,
          time,
          state.themeKey,
          state.cols,
          state.rows,
          state.customTheme,
        );
        if (d < -0.15) continue;

        const dAbove = getCloudDensity(
          c,
          r - 1,
          time,
          state.themeKey,
          state.cols,
          state.rows,
          state.customTheme,
        );
        const edgeHighlight = Math.max(0, (d - dAbove) * 2.2);

        const normD = Math.max(0, Math.min(1, (d + 0.15) / 0.85));
        let charIdx = Math.floor(normD * (charCount - 1));
        if (edgeHighlight > 0.35 && charIdx < charCount - 1) {
          charIdx = Math.min(charCount - 1, charIdx + 2);
        }
        const char = chars[charIdx];
        if (!char || char === ' ') continue;

        let color;
        if (edgeHighlight > 0.35) {
          const t = Math.min(1, (edgeHighlight - 0.35) * 2);
          color = lerpColor(theme.mid, theme.highlight, t);
        } else if (normD > 0.5) {
          const t = (normD - 0.5) * 2;
          color = lerpColor(theme.shadow, theme.mid, t);
        } else {
          const t = normD * 2;
          color = lerpColor([bgTop[0] * 0.7, bgTop[1] * 0.7, bgTop[2] * 0.7], theme.shadow, t);
        }

        const alpha = Math.min(1, normD * 1.4);
        ctx.fillStyle = `rgba(${color[0]}, ${color[1]}, ${color[2]}, ${alpha.toFixed(2)})`;
        ctx.fillText(char, xPos, yPos);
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
      }
    },
    setCharset(key) {
      if (key === 'auto' || CHAR_SETS[key]) state.charsetKey = key;
    },
    setDetail(px) {
      state.baseFontSize = Math.max(6, Math.min(24, Math.round(px)));
      state.fontSize = state.baseFontSize;
      resize();
    },
    // Beat zoom: scales the glyph grid without touching the canvas backing
    // store, so it can change every frame without a resize/flicker.
    setFontScale(scale) {
      state.fontSize = Math.max(6, Math.min(30, state.baseFontSize * scale));
      applyMetrics();
    },
    setSpeed(x) {
      state.speed = Math.max(0, Math.min(3, x));
    },
  };
}
