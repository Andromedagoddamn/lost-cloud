import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  THEMES,
  createAdaptiveTheme,
  createVariantTheme,
  extractPalette,
  pickVariant,
  sampleAdaptiveDensity,
  themeForColor,
  variantCount,
  variantSeedFor,
} from '../src/lib/ascii-cloudscapes.js';

function pixels(rows) {
  const data = new Uint8Array(rows.length * rows[0].length * 4);
  rows.forEach((row, y) => {
    row.forEach(([r, g, b], x) => {
      const i = (y * rows[0].length + x) * 4;
      data[i] = r;
      data[i + 1] = g;
      data[i + 2] = b;
      data[i + 3] = 255;
    });
  });
  return data;
}

const strip = [
  Array(8).fill([38, 36, 34]),
  Array(8).fill([190, 172, 148]),
  Array(8).fill([228, 225, 218]),
];

const luma = ([r, g, b]) => 0.2126 * r + 0.7152 * g + 0.0722 * b;
const byLuma = (a, b) => luma(a) - luma(b);

test('beige-graphite theme is gone and neutral covers use adaptive themes', () => {
  assert.equal(THEMES.paper, undefined);
  assert.equal(themeForColor(160, 150, 140), null);
  assert.equal(themeForColor(220, 40, 40), 'ember');
});

test('palette extraction keeps the three main cover colours', () => {
  const palette = extractPalette(pixels(strip), 7);
  assert.equal(palette.length, 3);
  assert.deepEqual(palette.sort(byLuma), [
    [38, 36, 34],
    [190, 172, 148],
    [228, 225, 218],
  ]);
});

test('every cover picks one of 14 animation variants at random', () => {
  assert.equal(variantCount(), 14);
  const palette = extractPalette(pixels(strip), 7);
  assert.deepEqual(createAdaptiveTheme(palette, 42), createAdaptiveTheme(palette, 42));
  assert.deepEqual(pickVariant(42), pickVariant(42));
  const variants = new Set();
  const seeds = new Set();
  for (let track = 0; track < 400; track++) {
    const seed = variantSeedFor(String(2000000000 + track * 7919));
    seeds.add(seed);
    variants.add(createVariantTheme(palette, seed).variant);
  }
  assert.equal(seeds.size, 400);
  assert.equal(variants.size, 14);
});

test('every variant produces a distinct moving field', () => {
  const palette = extractPalette(pixels(strip), 7);
  const fields = new Map();
  for (let seed = 1; seed <= 200 && fields.size < 14; seed++) {
    const theme = createVariantTheme(palette, seed);
    if (fields.has(theme.variant)) continue;
    const sample = (time) => {
      const values = [];
      for (let gy = 0; gy < 6; gy++) {
        for (let gx = 0; gx < 40; gx++) {
          values.push(sampleAdaptiveDensity(gx, gy, time, 40, 6, theme));
        }
      }
      return values;
    };
    const first = sample(10);
    const later = sample(14);
    assert.ok(first.every(Number.isFinite), `${theme.variant} must stay finite`);
    assert.ok(
      first.some((value, i) => Math.abs(value - later[i]) > 0.01),
      `${theme.variant} must move over time`,
    );
    assert.ok(
      first.some((value) => value > 0.1),
      `${theme.variant} must have visible areas`,
    );
    fields.set(theme.variant, first);
  }
  assert.equal(fields.size, 14);
  const entries = [...fields.entries()];
  for (let i = 0; i < entries.length; i++) {
    for (let j = i + 1; j < entries.length; j++) {
      const differs = entries[i][1].some((value, k) => Math.abs(value - entries[j][1][k]) > 0.05);
      assert.ok(differs, `${entries[i][0]} and ${entries[j][0]} look the same`);
    }
  }
});

test('generated palette always has readable dark/mid/highlight contrast', () => {
  for (const seed of [1, 2, 3, 4, 5]) {
    const theme = createAdaptiveTheme(extractPalette(pixels(strip), seed), seed);
    assert.ok(luma(theme.bgTop) < 60);
    assert.ok(luma(theme.mid) > luma(theme.bgTop) + 40);
    assert.ok(luma(theme.highlight) > luma(theme.mid) + 40);
    for (const key of ['bgTop', 'bgBottom', 'shadow', 'mid', 'highlight', 'glowColor']) {
      assert.equal(theme[key].length, 3);
      assert.ok(theme[key].every((value) => Number.isInteger(value) && value >= 0 && value <= 255));
    }
  }
});
