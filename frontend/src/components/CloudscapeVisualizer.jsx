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
import { ENVELOPE_RATE, createEnvelopeLoader } from '../lib/cloudscape/envelope';

const CHARSET_OPTIONS = ['auto', ...Object.keys(CHAR_SETS)];
const pick = (list, rand) => list[Math.floor(rand() * list.length)];

const envelopeLoader = createEnvelopeLoader({ urlForTrack: levelsUrl });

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
    let image = null;
    const applyTheme = (key) => {
      if (!cancelled) engine.setTheme(key);
    };
    engine.setTheme('original');

    if (trackId && track.artwork_url) {
      image = new Image();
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
      if (image) {
        image.onload = null;
        image.onerror = null;
      }
    };
  }, [trackId, track?.artwork_url, settings]);

  useEffect(() => {
    envelopeRef.current = null;
    if (!trackId || !playing) return undefined;
    let cancelled = false;
    let timer;
    const load = async () => {
      const envelope = await envelopeLoader.load(trackId);
      if (cancelled) return;
      if (envelope) {
        envelopeRef.current = envelope;
        return;
      }
      const delay = envelopeLoader.nextRetryDelay(trackId);
      if (delay !== null) {
        timer = setTimeout(load, delay);
      }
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
    let running = false;
    let lastWidth = canvas.clientWidth;
    let lastHeight = canvas.clientHeight;
    // Beat envelope: rises on every loud hit, falls back smoothly in between.
    let beat = 0;
    let average = -1;

    if (lastWidth > 0 && lastHeight > 0) {
      engine.resize(lastWidth, lastHeight);
    }

    const draw = () => {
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

    const handleResize = (width, height) => {
      const w = Math.round(width);
      const h = Math.round(height);
      if (w > 0 && h > 0 && (w !== lastWidth || h !== lastHeight)) {
        lastWidth = w;
        lastHeight = h;
        engine.resize(w, h);
        if (reduced) draw();
      }
    };

    let observer = null;
    let onWindowResize = null;
    if (typeof ResizeObserver !== 'undefined') {
      observer = new ResizeObserver((entries) => {
        const entry = entries[entries.length - 1];
        if (!entry) return;
        handleResize(entry.contentRect.width, entry.contentRect.height);
      });
      observer.observe(canvas);
    } else {
      onWindowResize = () => handleResize(canvas.clientWidth, canvas.clientHeight);
      window.addEventListener('resize', onWindowResize);
    }

    if (reduced) {
      draw();
      return () => {
        observer?.disconnect();
        if (onWindowResize) window.removeEventListener('resize', onWindowResize);
      };
    }

    const step = () => {
      if (!running) return;
      draw();
      frame = requestAnimationFrame(step);
    };

    const start = () => {
      if (running || document.visibilityState === 'hidden') return;
      running = true;
      frame = requestAnimationFrame(step);
    };

    const stop = () => {
      if (!running) return;
      running = false;
      cancelAnimationFrame(frame);
      frame = 0;
    };

    const onVisibilityChange = () => {
      if (document.visibilityState === 'hidden') stop();
      else start();
    };

    document.addEventListener('visibilitychange', onVisibilityChange);
    start();

    return () => {
      stop();
      document.removeEventListener('visibilitychange', onVisibilityChange);
      observer?.disconnect();
      if (onWindowResize) window.removeEventListener('resize', onWindowResize);
    };
  }, [playing, audio, audioAnalysis, trackId]);

  return <canvas ref={canvasRef} className="cloudscape-canvas" aria-hidden="true" />;
}
