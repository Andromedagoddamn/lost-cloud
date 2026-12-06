// --- Character sets (verbatim) ---
export const CHAR_SETS = {
  classic: [' ', ' ', '.', ':', '-', '=', '+', '*', '#', '%', '@'],
  soft: [' ', ' ', ' ', '·', '∘', '○', '◌', '◎', '●'],
  airy: [' ', ' ', '.', '~', '≈', '≋', '∿', '*', '#', '░', '▒', '▓', '█'],
  dreamy: [' ', ' ', '.', '°', ':', 'o', 'O', '8', '@', '✦', '✧'],
};

// --- 13 fixed colour themes with their own ramps and density styles (verbatim) ---
export const THEMES = {
  original: {
    badge: '✨ Небесно-голубой',
    ramp: [' ', ' ', '·', '∘', '○', '◌', '◎', '●', '█'],
    bgTop: [22, 90, 165],
    bgBottom: [45, 138, 216],
    glowColor: [32, 178, 170],
    shadow: [14, 45, 90],
    mid: [93, 179, 242],
    highlight: [255, 253, 242],
  },
  sunset: {
    badge: '🌅 Персиково-оранжевый',
    ramp: [' ', ' ', '.', ':', '~', '=', 'o', 'O', '8', '@'],
    bgTop: [43, 16, 85],
    bgBottom: [181, 69, 88],
    glowColor: [255, 140, 66],
    shadow: [60, 20, 50],
    mid: [217, 112, 102],
    highlight: [255, 224, 178],
  },
  neon: {
    badge: '⚡ Неоново-розовый',
    ramp: [' ', ' ', '░', '▒', '▓', '≡', '▰', '■', '█'],
    bgTop: [7, 11, 25],
    bgBottom: [22, 34, 77],
    glowColor: [0, 229, 255],
    shadow: [16, 20, 50],
    mid: [61, 90, 254],
    highlight: [255, 64, 129],
  },
  terminal: {
    badge: '💻 Матричный зеленый',
    ramp: [' ', ' ', '0', '1', ':', 'X', 'Y', 'Z', '#', '█'],
    bgTop: [5, 13, 8],
    bgBottom: [10, 25, 15],
    glowColor: [34, 139, 69],
    shadow: [8, 30, 12],
    mid: [34, 139, 69],
    highlight: [128, 255, 170],
  },
  tokyo: {
    badge: '🌃 Темно-синий (Индиго)',
    ramp: [' ', ' ', '.', '`', '/', '|', '\\', '░', '▒', '█'],
    bgTop: [8, 12, 32],
    bgBottom: [25, 20, 55],
    glowColor: [120, 40, 230],
    shadow: [12, 16, 45],
    mid: [50, 110, 220],
    highlight: [200, 230, 255],
  },
  sakura: {
    badge: '🌸 Нежно-розовый',
    ramp: [' ', ' ', '·', '°', 'v', 'u', '❀', '✿', '●'],
    bgTop: [50, 30, 65],
    bgBottom: [225, 170, 190],
    glowColor: [255, 190, 210],
    shadow: [75, 45, 80],
    mid: [210, 130, 175],
    highlight: [255, 240, 245],
  },
  golden: {
    badge: '☀️ Золотисто-янтарный',
    ramp: [' ', ' ', '.', ':', '*', '%', 'M', 'W', '@', '█'],
    bgTop: [45, 20, 10],
    bgBottom: [190, 85, 30],
    glowColor: [255, 180, 50],
    shadow: [70, 30, 15],
    mid: [220, 130, 40],
    highlight: [255, 235, 170],
  },
  emerald: {
    badge: '🌲 Изумрудный',
    ramp: [' ', ' ', '~', '≈', '∿', '§', '░', '▒', '▓'],
    bgTop: [6, 28, 28],
    bgBottom: [18, 68, 60],
    glowColor: [40, 190, 140],
    shadow: [10, 40, 38],
    mid: [30, 125, 105],
    highlight: [180, 255, 220],
  },
  aurora: {
    badge: '🌌 Бирюзово-зеленый',
    ramp: [' ', ' ', '|', '!', 'i', 'l', 'I', '░', '▒', '█'],
    bgTop: [5, 12, 28],
    bgBottom: [15, 35, 55],
    glowColor: [0, 250, 170],
    shadow: [10, 25, 45],
    mid: [40, 170, 160],
    highlight: [200, 255, 240],
  },
  lavender: {
    badge: '🔮 Лавандово-фиолетовый',
    ramp: [' ', ' ', '·', 'o', 'O', '◌', '◎', '◈', '✦'],
    bgTop: [35, 25, 55],
    bgBottom: [95, 80, 135],
    glowColor: [185, 155, 235],
    shadow: [45, 35, 70],
    mid: [140, 120, 190],
    highlight: [245, 240, 255],
  },
  synthwave: {
    badge: '🌇 Пурпурно-малиновый',
    ramp: [' ', ' ', '-', '=', '≡', '▲', '▼', '░', '▒', '█'],
    bgTop: [28, 5, 40],
    bgBottom: [130, 18, 95],
    glowColor: [255, 0, 120],
    shadow: [50, 10, 55],
    mid: [210, 40, 120],
    highlight: [255, 200, 50],
  },
  lagoon: {
    badge: '🌊 Аквамариновый',
    ramp: [' ', ' ', '.', '~', '≈', '≋', '∿', 'u', 'U', 'W'],
    bgTop: [4, 40, 65],
    bgBottom: [10, 115, 140],
    glowColor: [50, 230, 210],
    shadow: [8, 55, 80],
    mid: [20, 165, 185],
    highlight: [220, 255, 250],
  },
  ember: {
    badge: '🌋 Багряно-черный',
    ramp: [' ', ' ', '.', ':', '°', '•', '▲', '▒', '▓', '█'],
    bgTop: [20, 8, 10],
    bgBottom: [65, 18, 20],
    glowColor: [255, 65, 30],
    shadow: [35, 12, 14],
    mid: [180, 45, 30],
    highlight: [255, 180, 80],
  },
};

export const THEME_KEYS = Object.keys(THEMES);

// Hue of each theme's accent colour, used to pick a theme from the cover art.
function rgbToHsl(r, g, b) {
  const rn = r / 255;
  const gn = g / 255;
  const bn = b / 255;
  const max = Math.max(rn, gn, bn);
  const min = Math.min(rn, gn, bn);
  const l = (max + min) / 2;
  if (max === min) return [0, 0, l];
  const d = max - min;
  const s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
  let h;
  if (max === rn) h = (gn - bn) / d + (gn < bn ? 6 : 0);
  else if (max === gn) h = (bn - rn) / d + 2;
  else h = (rn - gn) / d + 4;
  h /= 6;
  return [h * 360, s, l];
}

const THEME_HUES = Object.fromEntries(
  THEME_KEYS.map((key) => [key, rgbToHsl(...THEMES[key].glowColor)[0]]),
);

// Pick the closest theme by the cover's dominant colour. Near-neutral covers
// return null: they get a generated theme built from the cover's own palette.
export function themeForColor(r, g, b) {
  const [hue, saturation] = rgbToHsl(r, g, b);
  if (saturation < 0.14) return null;
  let best = 'original';
  let bestDistance = Infinity;
  for (const key of THEME_KEYS) {
    let distance = Math.abs(hue - THEME_HUES[key]);
    if (distance > 180) distance = 360 - distance;
    if (distance < bestDistance) {
      bestDistance = distance;
      best = key;
    }
  }
  return best;
}

// --- Generated themes for neutral covers -----------------------------------
// Near-neutral artwork no longer gets a fixed palette. We pull the three main
// colours out of the cover and turn them into a theme; the animation variant
// and its effect parameters are picked randomly (but stably) per track.

const clamp01 = (value) => Math.max(0, Math.min(1, value));
const luma = (color) => 0.2126 * color[0] + 0.7152 * color[1] + 0.0722 * color[2];

function hslToRgb(h, s, l) {
  const hp = (((h % 360) + 360) % 360) / 60;
  const c = (1 - Math.abs(2 * l - 1)) * s;
  const x = c * (1 - Math.abs((hp % 2) - 1));
  let rgb;
  if (hp < 1) rgb = [c, x, 0];
  else if (hp < 2) rgb = [x, c, 0];
  else if (hp < 3) rgb = [0, c, x];
  else if (hp < 4) rgb = [0, x, c];
  else if (hp < 5) rgb = [x, 0, c];
  else rgb = [c, 0, x];
  const m = l - c / 2;
  return rgb.map((value) => Math.round(clamp01(value + m) * 255));
}

// Re-tint a cover colour to a target lightness, keeping its hue. Saturation is
// boosted a little so generated themes read as colours, not as grey mush.
function tint(color, lightness, saturationBoost = 1.25) {
  const [h, s] = rgbToHsl(color[0], color[1], color[2]);
  return hslToRgb(h, clamp01(s * saturationBoost), clamp01(lightness));
}

function seededRandom(seed) {
  let a = (seed || 1) >>> 0;
  return () => {
    a |= 0;
    a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

const dist2 = (a, b) => {
  const dr = a[0] - b[0];
  const dg = a[1] - b[1];
  const db = a[2] - b[2];
  return dr * dr + dg * dg + db * db;
};

// K-means over the cover pixels (seeded, so the same track keeps its palette).
export function extractPalette(pixels, seed = 1, count = 3) {
  const points = [];
  for (let i = 0; i < pixels.length; i += 4) {
    if (pixels[i + 3] < 128) continue;
    points.push([pixels[i], pixels[i + 1], pixels[i + 2]]);
  }
  if (!points.length)
    return [
      [28, 28, 30],
      [110, 110, 118],
      [235, 235, 240],
    ];

  const rand = seededRandom(seed);
  const centers = [points[Math.floor(rand() * points.length)].slice()];
  while (centers.length < count) {
    const distances = [];
    let total = 0;
    for (const point of points) {
      let best = Infinity;
      for (const center of centers) best = Math.min(best, dist2(point, center));
      distances.push(best);
      total += best;
    }
    let pick = points[points.length - 1];
    if (total <= 0) {
      pick = points[Math.floor(rand() * points.length)];
    } else {
      let target = rand() * total;
      for (let i = 0; i < points.length; i++) {
        target -= distances[i];
        if (target <= 0) {
          pick = points[i];
          break;
        }
      }
    }
    centers.push(pick.slice());
  }

  for (let iteration = 0; iteration < 10; iteration++) {
    const sums = centers.map(() => [0, 0, 0, 0]);
    for (const point of points) {
      let nearest = 0;
      let nearestDistance = Infinity;
      for (let i = 0; i < centers.length; i++) {
        const distance = dist2(point, centers[i]);
        if (distance < nearestDistance) {
          nearestDistance = distance;
          nearest = i;
        }
      }
      sums[nearest][0] += point[0];
      sums[nearest][1] += point[1];
      sums[nearest][2] += point[2];
      sums[nearest][3] += 1;
    }
    for (let i = 0; i < centers.length; i++) {
      const sum = sums[i];
      if (sum[3]) {
        centers[i] = [
          Math.round(sum[0] / sum[3]),
          Math.round(sum[1] / sum[3]),
          Math.round(sum[2] / sum[3]),
        ];
      }
    }
  }
  return centers;
}

const ADAPTIVE_VARIANTS = [
  {
    key: 'flow',
    label: 'жидкие полосы',
    ramp: [' ', ' ', '·', '~', '≈', '≋', '∿', '░', '▒', '▓', '█'],
  },
  {
    key: 'facets',
    label: 'гранёный витраж',
    ramp: [' ', ' ', '.', '/', '\\', '|', '+', '#', '▚', '▓', '█'],
  },
  {
    key: 'ripple',
    label: 'круговой резонанс',
    ramp: [' ', ' ', '·', '∘', '○', '◌', '◎', '●', '◍', '█'],
  },
  {
    key: 'meteors',
    label: 'метеорный дождь',
    ramp: [' ', ' ', '.', ':', '·', '/', '\\', '*', '✦', '░', '█'],
  },
  {
    key: 'lattice',
    label: 'кристальная решётка',
    ramp: [' ', ' ', '+', '┼', '╳', '◇', '◆', '░', '▒', '▓', '█'],
  },
  {
    key: 'vortex',
    label: 'спиральный вихрь',
    ramp: [' ', ' ', '·', ':', ';', '≈', '∿', '░', '▒', '▓', '█'],
  },
  {
    key: 'pulse',
    label: 'пульсирующее сердце',
    ramp: [' ', ' ', '.', '·', '°', 'o', 'O', '◉', '●', '█'],
  },
  {
    key: 'sand',
    label: 'зыбучие дюны',
    ramp: [' ', ' ', '·', '˙', '~', '⌣', '⌒', '≋', '░', '▒', '▓'],
  },
  {
    key: 'fall',
    label: 'водопад',
    ramp: [' ', ' ', '|', '¦', '⋮', '║', '░', '▒', '▓', '█'],
  },
  {
    key: 'islands',
    label: 'архипелаг',
    ramp: [' ', ' ', '.', ',', '·', 'o', '°', '☁', '▒', '▓', '█'],
  },
  {
    key: 'shift',
    label: 'глитч-сдвиг',
    ramp: [' ', ' ', '.', '-', '=', '#', '%', '▚', '▞', '▓', '█'],
  },
  {
    key: 'sea',
    label: 'штормовое море',
    ramp: [' ', ' ', '.', '~', '≈', '∿', '≋', 'v', 'V', '▒', '█'],
  },
  {
    key: 'prism',
    label: 'призма',
    ramp: [' ', ' ', '·', '×', '╱', '╲', '◇', '◆', '░', '▒', '█'],
  },
  {
    key: 'hearts',
    label: 'сердечки',
    ramp: [' ', ' ', '·', '▪', '♦', '♡', '♥', '❤', '●', '█'],
  },
];

// A generated theme variant chosen at random, but tied to one track so that
// going back to a track shows the same animation on the same cover.
export function pickVariant(seed) {
  return ADAPTIVE_VARIANTS[Math.floor(seededRandom(seed)() * ADAPTIVE_VARIANTS.length)];
}

export function variantCount() {
  return ADAPTIVE_VARIANTS.length;
}

// Palette + randomly chosen effect parameters for a cover (no variant yet).
export function createAdaptiveTheme(colors, seed = 1) {
  const rand = seededRandom(seed);
  const sorted = colors.slice().sort((a, b) => luma(a) - luma(b));
  const dark = sorted[0];
  const medium = sorted[1];
  const light = sorted[2];
  const accent = colors.reduce((best, color) => {
    const saturation = rgbToHsl(color[0], color[1], color[2])[1];
    const bestSaturation = rgbToHsl(best[0], best[1], best[2])[1];
    return saturation > bestSaturation ? color : best;
  }, colors[0]);
  const [accentHue, accentSaturation] = rgbToHsl(accent[0], accent[1], accent[2]);

  return {
    effects: {
      scale: 0.8 + rand() * 0.9,
      warp: 0.5 + rand() * 1.6,
      twist: (rand() * 2 - 1) * 0.9,
      bands: 3 + Math.floor(rand() * 5),
      phase: rand() * Math.PI * 2,
    },
    bgTop: tint(dark, 0.05 + (luma(dark) / 255) * 0.09),
    bgBottom: tint(medium, 0.15 + (luma(medium) / 255) * 0.18),
    shadow: tint(dark, 0.2 + (luma(dark) / 255) * 0.12),
    mid: tint(medium, 0.42 + (luma(medium) / 255) * 0.18),
    highlight: tint(light, 0.76 + (luma(light) / 255) * 0.15),
    glowColor: hslToRgb(accentHue, clamp01(accentSaturation * 1.3), 0.5),
  };
}

// Full theme: cover palette + one of the animation variants.
export function createVariantTheme(colors, seed = 1, variant = pickVariant(seed)) {
  const theme = createAdaptiveTheme(colors, seed);
  return { ...theme, ramp: variant.ramp, variant: variant.key, label: variant.label };
}

export function variantSeedFor(trackId) {
  let h = 2166136261;
  const value = `adaptive:${trackId}`;
  for (let i = 0; i < value.length; i++) {
    h ^= value.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return h >>> 0;
}
