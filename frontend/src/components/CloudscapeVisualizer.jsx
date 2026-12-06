import React, { useEffect, useMemo, useRef } from 'react';
import { artworkUrl, levelsUrl } from '../lib/api';
import {
  CHAR_SETS,
  THEMES,
  createVariantTheme,
  createCloudscape,
  extractPalette,
  pickVariant,
  themeForColor,
  variantSeedFor,
} from '../lib/ascii-cloudscapes';

const CHARSET_OPTIONS = ['auto', ...Object.keys(CHAR_SETS)];
const pick = (list, rand) => list[Math.floor(rand() * list.length)];

// The backend's amplitude envelope: 25 samples per second, 8-bit absolute
// amplitude (the same data the old three-bar beat indicator drew from).
const ENVELOPE_RATE = 25;
const envelopeCache = new Map();

function loadEnvelope(trackId) {
  const key = String(trackId);
  let entry = envelopeCache.get(key);
  if (!entry) {
    entry = fetch(levelsUrl(key))
      .then((response) => {
        if (!response.ok) throw new Error(`levels ${response.status}`);
        return response.arrayBuffer();
      })
      .then((buffer) => {
        const data = new Uint8Array(buffer);
        if (!data.length) return null;
        // Normalise against the track's own loud peaks so quiet tracks react too.
        const sorted = Array.from(data).sort((a, b) => a - b);
        const peak = Math.max(1, sorted[Math.floor((sorted.length - 1) * 0.98)]);
        return { data, peak };
      })
      .catch(() => {
        envelopeCache.delete(key);
        return null;
      });
    envelopeCache.set(key, entry);
  }
  return entry;
}

function hashSeed(value) {
  let h = 2166136261;
  for (let i = 0; i < value.length; i++) {
    h ^= value.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return h >>> 0;
}

function mulberry32(seed) {
  let a = seed >>> 0;
  return () => {
    a |= 0;
    a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

// Animated ASCII cloudscape for the current track's row in the list. Character
// set, detail (font size) and wind speed are chosen at random per track; the
// animation is picked at random on every cover (fixed themes for coloured
// covers, cover-palette generated themes for neutral ones).
export default function CloudscapeVisualizer({ track, playing, audio, audioAnalysis }) {
  const canvasRef = useRef(null);
  const engineRef = useRef(null);
  const envelopeRef = useRef(null);
  const trackId = track?.id;

  const settings = useMemo(() => {
    const rand = mulberry32(hashSeed(trackId ? String(trackId) : ''));
    return {
      charset: pick(CHARSET_OPTIONS, rand),
      detail: 8 + Math.floor(rand() * 9), // 8..16px
      speed: 0.5 + rand() * 1.3, // 0.5x..1.8x
    };
  }, [trackId]);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return undefined;
    if (!engineRef.current) engineRef.current = createCloudscape(canvas);
    const engine = engineRef.current;

    engine.setCharset(settings.charset);
    engine.setDetail(settings.detail);
    engine.setSpeed(settings.speed);

    let cancelled = false;
    const applyTheme = (key) => {
      if (!cancelled) engine.setTheme(key);
    };
    engine.setTheme('original');

    if (trackId && track.artwork_url) {
      const image = new Image();
      image.onload = () => {
        if (cancelled) return;
        try {
          const sample = document.createElement('canvas');
          sample.width = 32;
          sample.height = 32;
          const sctx = sample.getContext('2d', { willReadFrequently: true });
          sctx.drawImage(image, 0, 0, 32, 32);
          const data = sctx.getImageData(0, 0, 32, 32).data;
          let r = 0;
          let g = 0;
          let b = 0;
          let n = 0;
          for (let i = 0; i < data.length; i += 4) {
            r += data[i];
            g += data[i + 1];
            b += data[i + 2];
            n += 1;
          }
          const key = themeForColor(r / n, g / n, b / n);
          const seed = variantSeedFor(trackId);
          if (key) {
            // A fixed theme's look, but a randomly picked animation variant.
            engine.setTheme(
              createVariantTheme(
                [THEMES[key].shadow, THEMES[key].mid, THEMES[key].highlight],
                seed,
                pickVariant(seed),
              ),
              { base: key, ramp: THEMES[key].ramp, colors: THEMES[key] },
            );
          } else {
            // Neutral cover: a theme built from its three main colours.
            engine.setTheme(createVariantTheme(extractPalette(data, seed), seed));
          }
        } catch {
          applyTheme('original');
        }
      };
      image.onerror = () => applyTheme('original');
      image.src = artworkUrl(trackId);
    } else {
      applyTheme('original');
    }

    return () => {
      cancelled = true;
    };
  }, [trackId, track?.artwork_url, settings]);

  useEffect(() => {
    envelopeRef.current = null;
    if (!trackId || !playing) return undefined;
    let cancelled = false;
    let timer;
    const load = async () => {
      const envelope = await loadEnvelope(trackId);
      if (cancelled) return;
      if (envelope) envelopeRef.current = envelope;
      else timer = setTimeout(load, 2000);
    };
    load();
    return () => {
      cancelled = true;
      clearTimeout(timer);
    };
  }, [trackId, playing]);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return undefined;
    if (!engineRef.current) engineRef.current = createCloudscape(canvas);
    const engine = engineRef.current;

    const reduced = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    let values = null;
    let frame = 0;
    let lastWidth = 0;
    let lastHeight = 0;
    // Beat envelope: rises on every loud hit, falls back smoothly in between.
    let beat = 0;
    let average = -1;

    const resizeIfNeeded = () => {
      if (canvas.clientWidth !== lastWidth || canvas.clientHeight !== lastHeight) {
        lastWidth = canvas.clientWidth;
        lastHeight = canvas.clientHeight;
        engine.resize();
      }
    };

    const draw = () => {
      resizeIfNeeded();
      let level = 0.6;
      let amplitude = null;
      const analyser = audioAnalysis?.current?.analyser;

      if (analyser) {
        const count = analyser.frequencyBinCount;
        if (!values || values.length !== count) values = new Uint8Array(count);
        analyser.getByteFrequencyData(values);
        const max = Math.min(count, 64);
        let sum = 0;
        for (let i = 1; i < max; i++) sum += values[i];
        level = Math.min(1, sum / (max - 1) / 200);
      }

      const envelope = envelopeRef.current;
      const player = audio?.current;
      if (playing && envelope && player && Number.isFinite(player.currentTime)) {
        // Server-side envelope is synced to the audio clock, so it also works
        // on iOS where there is no Web Audio analyser.
        const sample = envelope.data[Math.round(player.currentTime * ENVELOPE_RATE)] || 0;
        amplitude = Math.min(1, sample / envelope.peak);
      } else if (playing && analyser) {
        // Fallback: old indicator's bass band (bins 1..4 at fftSize 256).
        const count = analyser.frequencyBinCount;
        const end = Math.min(count, 5);
        let bass = 0;
        for (let i = 1; i < end; i++) bass += values[i];
        amplitude = Math.max(0, Math.min(1, (bass / (end - 1) / 255 - 0.08) * 1.15));
      }

      if (amplitude !== null) {
        // Track the sustained loudness and accelerate on hits above it: the
        // speed jumps on kicks instead of just following the overall volume.
        if (average < 0) average = amplitude;
        average += (amplitude - average) * 0.03;
        const punch = Math.max(0, amplitude - average - 0.03);
        const target = Math.min(1, punch * 3 + amplitude * amplitude * 0.25);
        // Fast attack on a beat, slower release, so the pulse is easy to see.
        beat += (target - beat) * (target > beat ? 0.65 : 0.18);
      } else {
        average = -1;
        beat += (0 - beat) * 0.1;
      }

      const tempo = playing ? 1 + beat * 9 : 0.375;
      engine.setFontScale(1 + beat * 0.22);
      engine.render(playing ? level : Math.max(level, 0.4), tempo);
    };

    if (reduced) {
      draw();
      return undefined;
    }

    const step = () => {
      draw();
      frame = requestAnimationFrame(step);
    };
    frame = requestAnimationFrame(step);
    return () => cancelAnimationFrame(frame);
  }, [playing, audio, audioAnalysis, trackId]);

  return <canvas ref={canvasRef} className="cloudscape-canvas" aria-hidden="true" />;
}
