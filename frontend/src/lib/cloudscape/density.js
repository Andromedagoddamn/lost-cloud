import { fbm, SimplexNoise } from './noise.js';

const smoothstep = (edge0, edge1, x) => {
  const k = Math.max(0, Math.min(1, (x - edge0) / (edge1 - edge0)));
  return k * k * (3 - 2 * k);
};

// Density of every generated ("adaptive") animation, in glyph coordinates.
export function sampleAdaptiveDensity(gx, gy, time, cols, rows, theme) {
  if (!theme || !theme.effects) return 0;
  const { variant, effects } = theme;
  const drift = time * 0.08;
  const e = effects;

  switch (variant) {
    case 'facets': {
      const angle = time * 0.04 + e.twist;
      const cos = Math.cos(angle);
      const sin = Math.sin(angle);
      const rx = gx * cos - gy * sin;
      const ry = gx * sin + gy * cos;
      const cell = Math.sin(rx * 0.08 * e.scale) * Math.cos(ry * 0.11 * e.scale);
      const stepped = (Math.round(((cell + 1) / 2) * e.bands) / e.bands) * 2 - 1;
      const base = fbm(gx * 0.012, gy * 0.03, time * 0.02) * 0.5;
      return base + stepped * 1.0;
    }
    case 'ripple': {
      const cx = cols * (0.5 + 0.35 * Math.sin(time * 0.05 * e.scale + e.phase));
      const cy = rows * (0.55 + 0.3 * Math.cos(time * 0.04 * e.scale));
      const distance = Math.hypot((gx - cx) * 0.65, (gy - cy) * 1.2);
      const ring = Math.sin(distance * 0.16 * e.scale - time * 1.8) * 0.45;
      const base = fbm(gx * 0.012 - drift, gy * 0.03, time * 0.02) * 0.35;
      return base + ring;
    }
    case 'meteors': {
      // Short streaks racing diagonally toward the bottom-right.
      const slant = (gx - gy * 0.55) * e.scale;
      const lane = Math.sin(slant * 0.55 + e.twist);
      const streak = Math.pow(Math.max(0, lane), 10);
      const head = Math.sin(gy * 0.5 * e.scale - time * 3 - Math.floor(slant * 0.3));
      const trail = streak * smoothstep(-0.4, 0.8, head);
      const base = fbm(gx * 0.01 - drift, gy * 0.02, time * 0.02) * 0.4;
      return base + trail * 0.7;
    }
    case 'lattice': {
      // Quivering crystal grid whose cells light up in waves.
      const nx = gx * 0.12 * e.scale + Math.sin(gy * 0.05 + time * 0.6) * 0.6;
      const ny = gy * 0.3 * e.scale + Math.cos(gx * 0.04 + time * 0.5) * 0.6;
      const grid = Math.abs(Math.sin(nx)) * Math.abs(Math.sin(ny));
      const sparkle = Math.pow(
        Math.max(0, SimplexNoise.noise3D(gx * 0.05, gy * 0.12, time * 0.3)),
        1.5,
      );
      return (1 - grid) * 0.45 + sparkle * 0.6 - 0.15;
    }
    case 'vortex': {
      // Two armed spiral winding around a drifting centre.
      const cx = cols * (0.5 + 0.2 * Math.sin(time * 0.03 + e.phase));
      const cy = rows * 0.5;
      const dx = gx - cx;
      const dy = (gy - cy) * 1.8;
      const radius = Math.hypot(dx, dy);
      const angle = Math.atan2(dy, dx);
      const arms = Math.pow(Math.max(0, Math.sin(angle * 2 + radius * 0.1 * e.scale)), 3);
      const falloff = 1 - Math.min(1, radius / (cols * 0.6));
      const base = fbm(gx * 0.012 - drift, gy * 0.03, time * 0.02) * 0.4;
      return base + arms * falloff * 0.8 - 0.1;
    }
    case 'pulse': {
      // Filled blob breathing around a wandering centre.
      const cx = cols * 0.5;
      const cy = rows * 0.55;
      const dx = (gx - cx) * 0.45;
      const dy = gy - cy;
      const radius = Math.hypot(dx, dy) / (rows * 0.38);
      const breath = 0.5 + 0.5 * Math.sin(time * 1.6 * e.scale + e.phase);
      const wobble = SimplexNoise.noise3D(dx * 0.08, dy * 0.08, time * 0.2) * 0.35;
      const core = 0.95 - Math.abs(radius - 0.55 - breath * 0.35 + wobble) * 1.6;
      const halo = fbm((gx + cx) * 0.015, gy * 0.035, time * 0.02) * 0.3;
      return core + halo;
    }
    case 'sand': {
      // Rolling dunes sliding sideways with wind ripples on top.
      const dunes = fbm(gx * 0.018 * e.scale - drift * 2.2, gy * 0.16, time * 0.01, 4);
      const ridge = Math.sin(gy * 0.9 + dunes * 4 + e.twist * 2) * 0.08;
      const grain = SimplexNoise.noise3D(gx * 0.12, gy * 0.4, time * 0.1) * 0.12;
      return dunes + ridge + grain;
    }
    case 'fall': {
      // Vertical drops falling and accelerating toward the bottom.
      const column = Math.floor(gx * 0.35);
      const speed = 1 + ((column * 0.37) % 1) * 1.6 * e.scale;
      const drop = Math.pow(Math.max(0, Math.sin(gy * 0.6 * e.scale + time * speed + column)), 6);
      const splash = Math.pow(Math.max(0, Math.sin(gx * 0.12 + time * 2)) * (gy / rows), 3) * 0.5;
      const base = fbm(gx * 0.012, gy * 0.02, time * 0.02) * 0.3;
      return base + drop * 0.75 - 0.1 + splash;
    }
    case 'islands': {
      // Blobby cloud islands separated by dark sea.
      const nx = gx * 0.016 * e.scale + Math.sin(gy * 0.03 + time * 0.1) * e.warp * 0.4;
      const ny = gy * 0.07 * e.scale;
      const cloud = fbm(nx - drift, ny, time * 0.02, 4);
      const land = smoothstep(-0.12, 0.12, cloud);
      const sea = Math.sin(gx * 0.07 + gy * 0.2 + time * 1.2) * 0.04;
      return land * 0.9 - 0.3 + sea * (1 - land);
    }
    case 'shift': {
      // Horizontal glitch slices that jump every few beats.
      const slice = Math.floor(gy / (1 + Math.floor(e.bands / 3)));
      const jump = Math.floor(time * 6 + slice * 1.7) % 5 === 0 ? 6 : 0;
      const shifted = gx + jump * (slice % 2 ? 1 : -1) * e.scale;
      const base = fbm(shifted * 0.02 - drift, gy * 0.06, time * 0.04);
      const stepped = Math.round(base * e.bands) / e.bands;
      const tear = Math.sin(gy * 0.8 + time * 4) > 0.92 ? -0.35 : 0;
      return stepped + tear;
    }
    case 'sea': {
      // Stacked storm waves rolling with whitecaps.
      const w1 = Math.sin(gy * 0.45 + Math.sin(gx * 0.05 + time * 0.8) * 2) * 0.25;
      const w2 = Math.sin(gy * 0.22 - gx * 0.03 + time * 1.1) * 0.2;
      const wave = w1 + w2;
      const crest = Math.pow(Math.max(0, wave), 2) * 1.6;
      const foam = SimplexNoise.noise3D(gx * 0.1, gy * 0.3, time * 0.4) * 0.15;
      return wave * 1.8 + crest + foam;
    }
    case 'hearts': {
      // Hearts falling diagonally and beating twice like a pulse 💓, plus a
      // soft cloudy field so the whole row stays alive.
      const nx = gx * 0.11 * e.scale;
      const ny = (gy + gx * 0.35) * 0.4 * e.scale;
      const cellX = Math.round(nx + Math.sin(ny * 1.7) * 0.15);
      const cellY = Math.round(ny);
      const jitter = Math.sin(cellX * 91.7 + cellY * 47.3) * 0.5 + 0.5;
      // Thump-thump: a strong beat followed by a softer echo each cycle.
      const cycle = (time * 1.1 + jitter * 0.8 + e.phase) % 1;
      const beat =
        Math.exp(-((cycle - 0.08) ** 2) * 900) + 0.65 * Math.exp(-((cycle - 0.3) ** 2) * 700);
      const r = (0.14 + 0.1 * beat) * e.scale;
      const dx = nx - cellX;
      const dy = ny - cellY;
      const contour = (dx * dx + (dy - Math.pow(Math.abs(dx), 2 / 3)) ** 2) / (r * r);
      const heart = Math.max(0, 1 - contour) * (0.35 + 0.25 * jitter + beat * 0.4);
      const base = fbm(gx * 0.014 - drift, gy * 0.04, time * 0.02) * 0.45;
      return base + heart;
    }
    case 'prism': {
      // Tiled diamond facets, each lit by a wedge of light sweeping across.
      const rx = ((gx - cols * 0.5) * 0.09 * e.scale) % 1;
      const ry = ((gy - rows * 0.5) * 0.42 * e.scale) % 1;
      const diamond = 1 - Math.min(1, (Math.abs(rx) + Math.abs(ry)) / 0.9);
      const facet = Math.pow(Math.max(0, diamond), 1.3);
      const light = Math.sin(gx * 0.03 + gy * 0.15 + time * (0.8 + e.twist)) * 0.5 + 0.5;
      const base = fbm(gx * 0.012, gy * 0.04, time * 0.02) * 0.35;
      return base + facet * (0.35 + light * 0.8) - 0.1;
    }
    default: {
      const warp = SimplexNoise.noise3D(gx * 0.01, gy * 0.02, time * 0.03) * e.warp;
      const band = Math.sin((gx * 0.012 * e.scale + warp) * e.bands + time * 0.25) * 0.22;
      // Brighter contour lines keep the flowing bands readable on dark backdrops.
      return (
        fbm(gx * 0.014 * e.scale - drift, gy * 0.045 + warp * 0.3, time * 0.025) * 1.6 + band + 0.3
      );
    }
  }
}

// --- Per-theme cloud density (verbatim from the source file) ---
export function getCloudDensity(gx, gy, time, themeKey, cols, rows, customTheme) {
  let density = 0;
  const drift = time * 0.08;

  switch (themeKey) {
    case 'sunset': {
      const band = Math.sin(gy * 0.18 + time * 0.2) * 0.25;
      density = fbm(gx * 0.012 - drift, gy * 0.06, time * 0.02) + band;
      break;
    }
    case 'neon': {
      let nx = gx * 0.035;
      const ny = gy * 0.035;
      if (gy % 2 === 0) nx += 0.04;
      density = SimplexNoise.noise3D(nx - drift * 1.5, ny, time * 0.06);
      density = Math.floor(density * 4) / 4;
      break;
    }
    case 'terminal': {
      const stream = Math.sin(gx * 0.35 + SimplexNoise.noise3D(gx * 0.08, 0, time * 0.4) * 4);
      const bgFog = fbm(gx * 0.02, gy * 0.04 - time * 0.1, time * 0.02);
      density = bgFog * 0.7 + (stream > 0.5 ? 0.35 : -0.1);
      break;
    }
    case 'tokyo': {
      const rain = Math.sin(gx * 0.3 + gy * 0.6 + time * 4) > 0.85 ? 0.4 : 0;
      const mist = fbm(gx * 0.015 - drift, gy * 0.03, time * 0.02);
      density = mist + rain;
      break;
    }
    case 'sakura': {
      const base = fbm(gx * 0.018 - drift, gy * 0.035, time * 0.02);
      density = Math.pow(Math.max(0, base + 0.2), 1.3);
      break;
    }
    case 'golden': {
      const cx = cols * 0.5;
      const cy = rows * 0.1;
      const angle = Math.atan2(gy - cy, gx - cx);
      const rays = Math.pow(Math.max(0, Math.sin(angle * 7 + time * 0.2)), 2.5) * 0.4;
      density = fbm(gx * 0.015 - drift, gy * 0.04, time * 0.02) * 0.7 + rays;
      break;
    }
    case 'emerald': {
      const vx = gx * 0.02 + Math.sin(gy * 0.03 + time * 0.1) * 0.3;
      const vy = gy * 0.03 + Math.cos(gx * 0.02 + time * 0.1) * 0.3;
      density = SimplexNoise.noise3D(vx, vy, time * 0.04);
      break;
    }
    case 'aurora': {
      const curtain = Math.sin(gx * 0.07 + Math.sin(gy * 0.025 + time * 0.4) * 2.5);
      density = curtain * 0.5 + SimplexNoise.noise3D(gx * 0.02, gy * 0.04, time * 0.05) * 0.5;
      break;
    }
    case 'lavender': {
      const cell = Math.sin(gx * 0.15 + drift) * Math.cos(gy * 0.15 - drift);
      density = fbm(gx * 0.02, gy * 0.04, time * 0.03) * 0.6 + cell * 0.3;
      break;
    }
    case 'synthwave': {
      const sunDx = gx - cols * 0.5;
      const sunDy = gy - rows * 0.35;
      const distSun = Math.sqrt(sunDx * sunDx * 0.5 + sunDy * sunDy);
      const inSun = distSun < rows * 0.22 && gy % 2 === 0;
      const clouds = fbm(gx * 0.02 - drift, gy * 0.05, time * 0.03);
      density = inSun ? 0.8 : clouds;
      break;
    }
    case 'lagoon': {
      const wave = Math.sin(gx * 0.09 - time * 1.8 + gy * 0.04) * 0.45;
      density = fbm(gx * 0.015, gy * 0.04, time * 0.03) * 0.5 + wave;
      break;
    }
    case 'ember': {
      const ny = gy * 0.04 + time * 0.3;
      density = fbm(gx * 0.02, ny, time * 0.04);
      break;
    }
    case 'adaptive': {
      density = sampleAdaptiveDensity(gx, gy, time, cols, rows, customTheme);
      break;
    }
    default: {
      const nx = gx * 0.015;
      const ny = gy * 0.045;
      const n1 = fbm(nx - drift, ny, time * 0.03, 4);
      const n2 = SimplexNoise.noise3D(gx * 0.04 - drift * 1.5, gy * 0.02, time * 0.05);
      density = n1 * 0.75 + n2 * 0.25;
      break;
    }
  }

  const normY = gy / Math.max(1, rows);
  const heightMask = Math.sin(normY * Math.PI * 0.85 + 0.2);
  density += (heightMask - 0.5) * 0.25;

  return density;
}
