import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  THEMES,
  THEME_KEYS,
  createCloudscape,
  createVariantTheme,
  getCloudDensity,
  quantizeFontSize,
} from '../src/lib/ascii-cloudscapes.js';
import {
  ENVELOPE_CACHE_LIMIT,
  ENVELOPE_MAX_RETRIES,
  ENVELOPE_RETRY_BASE_MS,
  computeEnvelopePeak,
  createEnvelopeLoader,
  createLruCache,
  getEnvelopeRetryDelay,
} from '../src/lib/cloudscape/envelope.js';

function createMockCanvas(width = 240, height = 80) {
  let fontSets = 0;
  let fillStyleSets = 0;
  let glyphFillStyleSets = 0;
  let currentFont = '';
  let currentFillStyle = '';
  let currentBaseline = '';
  const drawn = [];
  let linearGradients = 0;
  let radialGradients = 0;

  const ctx = {
    setTransform() {},
    createLinearGradient() {
      linearGradients += 1;
      return { addColorStop() {} };
    },
    createRadialGradient() {
      radialGradients += 1;
      return { addColorStop() {} };
    },
    fillRect() {},
    fillText(char, x, y) {
      drawn.push({ char, x, y, fillStyle: currentFillStyle, font: currentFont });
    },
    get font() {
      return currentFont;
    },
    set font(value) {
      currentFont = value;
      fontSets += 1;
    },
    get fillStyle() {
      return currentFillStyle;
    },
    set fillStyle(value) {
      currentFillStyle = value;
      fillStyleSets += 1;
      if (typeof value === 'string') glyphFillStyleSets += 1;
    },
    get textBaseline() {
      return currentBaseline;
    },
    set textBaseline(value) {
      currentBaseline = value;
    },
  };

  const canvas = {
    clientWidth: width,
    clientHeight: height,
    width: 0,
    height: 0,
    getContext(kind) {
      assert.equal(kind, '2d');
      return ctx;
    },
  };

  return {
    canvas,
    drawn,
    stats() {
      return {
        fontSets,
        fillStyleSets,
        glyphFillStyleSets,
        linearGradients,
        radialGradients,
        drawCount: drawn.length,
      };
    },
    resetDrawn() {
      drawn.length = 0;
    },
  };
}

function parseRgba(value) {
  const match = /^rgba\((\d+),\s*(\d+),\s*(\d+),\s*([0-9.]+)\)$/.exec(value);
  assert.ok(match, `expected rgba() colour string, got: ${value}`);
  return [Number(match[1]), Number(match[2]), Number(match[3]), Number(match[4])];
}

function referenceRenderGrid({ cols, rows, charWidth, charHeight, time, themeKey, customTheme }) {
  const theme = themeKey === 'adaptive' ? customTheme : THEMES[themeKey];
  const chars = theme.ramp;
  const charCount = chars.length;
  const bgTop = theme.base === 'original' ? [24, 24, 26] : theme.bgTop;
  const cells = [];

  const lerp = (a, b, t) => {
    const clampT = Math.max(0, Math.min(1, t));
    return [
      Math.round(a[0] + (b[0] - a[0]) * clampT),
      Math.round(a[1] + (b[1] - a[1]) * clampT),
      Math.round(a[2] + (b[2] - a[2]) * clampT),
    ];
  };

  for (let r = 0; r < rows; r++) {
    const yPos = r * charHeight;
    for (let c = 0; c < cols; c++) {
      const d = getCloudDensity(c, r, time, themeKey, cols, rows, customTheme);
      if (d < -0.15) continue;
      const dAbove = getCloudDensity(c, r - 1, time, themeKey, cols, rows, customTheme);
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
        color = lerp(theme.mid, theme.highlight, Math.min(1, (edgeHighlight - 0.35) * 2));
      } else if (normD > 0.5) {
        color = lerp(theme.shadow, theme.mid, (normD - 0.5) * 2);
      } else {
        color = lerp([bgTop[0] * 0.7, bgTop[1] * 0.7, bgTop[2] * 0.7], theme.shadow, normD * 2);
      }
      const alpha = Number(Math.min(1, normD * 1.4).toFixed(2));
      cells.push({ char, x: c * charWidth, y: yPos, rgba: [...color, alpha] });
    }
  }
  return cells;
}

test('row-cached density pass matches reference output across fixed and adaptive themes', () => {
  const originalRandom = Math.random;
  Math.random = () => 0.5;
  try {
    const width = 180;
    const height = 72;
    const fontSize = 12;
    const charWidth = fontSize * 0.6;
    const charHeight = fontSize;
    const cols = Math.floor(width / charWidth);
    const rows = Math.floor(height / charHeight);

    const adaptiveTheme = createVariantTheme(
      [
        [30, 30, 35],
        [120, 140, 160],
        [230, 235, 240],
      ],
      42,
    );

    const cases = [
      ...THEME_KEYS.map((key) => ({ key, customTheme: null })),
      { key: 'adaptive', customTheme: adaptiveTheme },
    ];

    for (const { key, customTheme } of cases) {
      const mock = createMockCanvas(width, height);
      const engine = createCloudscape(mock.canvas);
      engine.setDetail(fontSize);
      engine.setSpeed(1.0);
      if (customTheme) engine.setTheme(customTheme);
      else engine.setTheme(key);

      // time starts at 50 (Math.random() = 0.5), advances by 0.008 * 1 * 1 * (0.45 + 0.6 * 1.1)
      const expectedTime = 50 + 0.008 * (0.45 + 0.6 * 1.1);
      engine.render(0.6, 1);

      // Stars are drawn before the grid; with Math.random() = 0.5 all 45 stars
      // have positive alpha at expectedTime (~50.00888).
      const starAlpha = 0.4 + 0.5 * Math.sin(expectedTime * 3 + Math.PI);
      const expectedStars = starAlpha > 0 ? 45 : 0;
      const gridDraws = mock.drawn.slice(expectedStars);
      const reference = referenceRenderGrid({
        cols,
        rows,
        charWidth,
        charHeight,
        time: expectedTime,
        themeKey: key,
        customTheme,
      });

      assert.equal(gridDraws.length, reference.length, `cell count mismatch for theme ${key}`);
      for (let i = 0; i < reference.length; i++) {
        assert.equal(gridDraws[i].char, reference[i].char, `glyph mismatch (${key}[${i}])`);
        assert.equal(gridDraws[i].x, reference[i].x, `x mismatch (${key}[${i}])`);
        assert.equal(gridDraws[i].y, reference[i].y, `y mismatch (${key}[${i}])`);

        const [r, g, b, a] = parseRgba(gridDraws[i].fillStyle);
        const [rr, rg, rb, ra] = reference[i].rgba;
        assert.ok(Math.abs(r - rr) <= 4, `R drift too large for ${key}: ${r} vs ${rr}`);
        assert.ok(Math.abs(g - rg) <= 4, `G drift too large for ${key}: ${g} vs ${rg}`);
        assert.ok(Math.abs(b - rb) <= 4, `B drift too large for ${key}: ${b} vs ${rb}`);
        assert.ok(Math.abs(a - ra) <= 0.025, `A drift too large for ${key}: ${a} vs ${ra}`);
      }
    }
  } finally {
    Math.random = originalRandom;
  }
});

test('quantized font scaling and fillStyle deduplication eliminate per-frame thrashing', () => {
  assert.equal(quantizeFontSize(11, 1), 11);
  assert.equal(quantizeFontSize(11, 1.001), 11);
  assert.equal(quantizeFontSize(11, 1.11), 12.25);
  assert.equal(quantizeFontSize(24, 1.5), 30);
  assert.equal(quantizeFontSize(6, 0.5), 6);

  const originalRandom = Math.random;
  Math.random = () => 0.42;
  try {
    const mock = createMockCanvas(240, 80);
    const engine = createCloudscape(mock.canvas);
    engine.setDetail(11);
    engine.setTheme('original');

    // Render 60 steady frames: ctx.font should only be set once, gradients cached.
    for (let i = 0; i < 60; i++) {
      engine.setFontScale(1 + 0.0005 * (i % 3));
      engine.render(0.5, 1);
    }
    const steady = mock.stats();
    assert.equal(
      steady.fontSets,
      1,
      'ctx.font must not be reassigned when quantized size is unchanged',
    );
    assert.equal(steady.linearGradients, 1, 'background gradient should be reused across frames');
    assert.equal(
      steady.radialGradients,
      1,
      'glow gradient should be reused when level is unchanged',
    );
    assert.ok(
      steady.glyphFillStyleSets < steady.drawCount,
      `expected glyph fillStyle deduplication (${steady.glyphFillStyleSets} < ${steady.drawCount})`,
    );

    // Beat pulse across 100 smooth frames stays within a small discrete set of font sizes.
    const distinctFonts = new Set();
    mock.resetDrawn();
    for (let i = 0; i < 100; i++) {
      const beat = 0.5 + 0.5 * Math.sin(i * 0.2);
      engine.setFontScale(1 + beat * 0.22);
      engine.render(0.5, 1);
    }
    for (const item of mock.drawn) distinctFonts.add(item.font);
    assert.ok(
      distinctFonts.size <= 12,
      `expected <= 12 quantized font sizes, got ${distinctFonts.size}`,
    );
  } finally {
    Math.random = originalRandom;
  }
});

test('O(N) 256-bin histogram produces exact same 98th percentile as Array.sort', () => {
  const referencePeak = (bytes) => {
    if (!bytes.length) return 0;
    const sorted = Array.from(bytes).sort((a, b) => a - b);
    return Math.max(1, sorted[Math.floor((sorted.length - 1) * 0.98)]);
  };

  // Edge cases
  assert.equal(computeEnvelopePeak(new Uint8Array(0)), 0);
  assert.equal(computeEnvelopePeak(new Uint8Array([0])), 1);
  assert.equal(computeEnvelopePeak(new Uint8Array([1])), 1);
  assert.equal(computeEnvelopePeak(new Uint8Array([255])), 255);
  assert.equal(computeEnvelopePeak(new Uint8Array(500).fill(0)), 1);
  assert.equal(computeEnvelopePeak(new Uint8Array(500).fill(255)), 255);

  // Small sizes 1..120
  let seed = 1337;
  const nextByte = () => {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    return seed >>> 24;
  };
  for (let size = 1; size <= 120; size++) {
    const buf = new Uint8Array(size);
    for (let i = 0; i < size; i++) buf[i] = nextByte();
    assert.equal(computeEnvelopePeak(buf), referencePeak(buf), `mismatch at size ${size}`);
  }

  // Realistic 90,000-sample envelope (~1 hour track at 25 Hz)
  const large = new Uint8Array(90_000);
  for (let i = 0; i < large.length; i++) {
    large[i] = i % 50 === 0 ? 200 + (nextByte() % 56) : nextByte() % 140;
  }
  assert.equal(computeEnvelopePeak(large), referencePeak(large));
});

test('LRU cache bounds size and refreshes recency on get()', () => {
  const cache = createLruCache(3);
  cache.set('a', 1);
  cache.set('b', 2);
  cache.set('c', 3);
  assert.equal(cache.size, 3);

  // Touch 'a' so 'b' becomes least-recently-used.
  assert.equal(cache.get('a'), 1);
  cache.set('d', 4);
  assert.equal(cache.size, 3);
  assert.equal(cache.has('b'), false);
  assert.deepEqual(cache.keys(), ['c', 'a', 'd']);

  // Updating an existing key keeps size bounded and refreshes recency.
  cache.set('c', 30);
  assert.equal(cache.size, 3);
  assert.equal(cache.get('c'), 30);
  assert.deepEqual(cache.keys(), ['a', 'd', 'c']);
});

test('envelope loader enforces LRU cap and exponential backoff retry limits', async () => {
  assert.equal(ENVELOPE_CACHE_LIMIT, 32);
  assert.equal(ENVELOPE_RETRY_BASE_MS, 2000);
  assert.equal(ENVELOPE_MAX_RETRIES, 3);
  assert.equal(getEnvelopeRetryDelay(0), null);
  assert.equal(getEnvelopeRetryDelay(1), 2000);
  assert.equal(getEnvelopeRetryDelay(2), 4000);
  assert.equal(getEnvelopeRetryDelay(3), 8000);
  assert.equal(getEnvelopeRetryDelay(4), null);

  // 1. Failing track backs off 2s -> 4s -> 8s -> stops after max retries.
  let fetchCalls = 0;
  const failingLoader = createEnvelopeLoader({
    urlForTrack: (id) => `/api/levels/${id}`,
    fetchImpl: async () => {
      fetchCalls += 1;
      return { ok: false, status: 404 };
    },
  });

  const delays = [];
  for (let attempt = 0; attempt < 6; attempt++) {
    const result = await failingLoader.load('missing-track');
    assert.equal(result, null);
    delays.push(failingLoader.nextRetryDelay('missing-track'));
  }
  assert.deepEqual(delays, [2000, 4000, 8000, null, null, null]);
  assert.equal(fetchCalls, 4, 'initial attempt + 3 retries = 4 fetches, then stop');

  // 2. Empty envelope buffer counts as failure and also stops instead of looping forever.
  let emptyCalls = 0;
  const emptyLoader = createEnvelopeLoader({
    urlForTrack: (id) => `/api/levels/${id}`,
    fetchImpl: async () => {
      emptyCalls += 1;
      return { ok: true, arrayBuffer: async () => new Uint8Array(0).buffer };
    },
  });
  for (let i = 0; i < 6; i++) {
    assert.equal(await emptyLoader.load('empty-track'), null);
  }
  assert.equal(emptyCalls, 4);
  assert.equal(emptyLoader.nextRetryDelay('empty-track'), null);

  // 3. Transient failure followed by success clears failure count and caches peak.
  let transientCalls = 0;
  const transientLoader = createEnvelopeLoader({
    urlForTrack: (id) => `/api/levels/${id}`,
    fetchImpl: async () => {
      transientCalls += 1;
      if (transientCalls === 1) return { ok: false, status: 503 };
      const bytes = new Uint8Array([10, 20, 30, 40, 200]);
      return { ok: true, arrayBuffer: async () => bytes.buffer };
    },
  });
  assert.equal(await transientLoader.load('flaky'), null);
  assert.equal(transientLoader.nextRetryDelay('flaky'), 2000);
  const loaded = await transientLoader.load('flaky');
  assert.equal(loaded.peak, 40);
  assert.equal(transientLoader.getFailureCount('flaky'), 0);
  // Cached hit does not refetch.
  const cached = await transientLoader.load('flaky');
  assert.equal(cached, loaded);
  assert.equal(transientCalls, 2);

  // 4. LRU cap bounds cache size to 32 entries.
  const lruLoader = createEnvelopeLoader({
    urlForTrack: (id) => `/api/levels/${id}`,
    fetchImpl: async () => ({
      ok: true,
      arrayBuffer: async () => new Uint8Array([5, 10, 15]).buffer,
    }),
  });
  for (let i = 0; i < 45; i++) {
    const res = await lruLoader.load(`track-${i}`);
    assert.equal(res.peak, 10);
  }
  assert.equal(lruLoader.cacheSize, ENVELOPE_CACHE_LIMIT);
});
