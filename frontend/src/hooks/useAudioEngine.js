import { useCallback, useEffect, useRef, useState } from 'react';
import { frequencies } from '../lib/equalizer';
import { readPreferences } from '../lib/preferences';
import { isIOS } from '../lib/ios';

export function useAudioEngine(audio) {
  const nativeEqualizer = isIOS(navigator);
  const initialEq = useState(() => readPreferences('lostcloud-equalizer-v1'))[0];
  const [eqEnabled, setEqEnabled] = useState(initialEq.enabled === true);
  const [eqGains, setEqGains] = useState(() =>
    Array.isArray(initialEq.gains) &&
    initialEq.gains.length === 5 &&
    initialEq.gains.every((v) => Number.isFinite(v) && v >= -12 && v <= 12)
      ? initialEq.gains
      : [0, 0, 0, 0, 0],
  );
  const eqState = useRef({ enabled: eqEnabled, gains: eqGains });
  eqState.current = { enabled: eqEnabled, gains: eqGains };
  const nativeGains = eqGains.map(Math.round);
  const nativeProfile =
    nativeEqualizer && eqEnabled && nativeGains.some(Boolean) ? nativeGains.join(',') : '';
  useEffect(() => {
    try {
      localStorage.setItem(
        'lostcloud-equalizer-v1',
        JSON.stringify({ enabled: eqEnabled, gains: eqGains }),
      );
    } catch {}
    const chain = audioAnalysis.current;
    if (!chain) return;
    chain.filters.forEach((filter, i) =>
      filter.gain.setTargetAtTime(eqEnabled ? eqGains[i] : 0, chain.context.currentTime, 0.02),
    );
    chain.preamp.gain.setTargetAtTime(
      eqEnabled ? Math.pow(10, -Math.max(0, ...eqGains) / 20) : 1,
      chain.context.currentTime,
      0.02,
    );
  }, [eqEnabled, eqGains]);
  const audioAnalysis = useRef(null);
  const prepareAnalysis = useCallback(() => {
    // WebKit can suspend AudioContext in the background. Keep the one media
    // element on its native output path throughout playback on iOS.
    if (nativeEqualizer) return;
    try {
      if (!audioAnalysis.current && audio.current) {
        const AudioContextClass = window.AudioContext || window.webkitAudioContext;
        if (!AudioContextClass) return;
        const context = new AudioContextClass();
        const analyser = context.createAnalyser();
        analyser.fftSize = 256;
        analyser.smoothingTimeConstant = 0.3;
        const source = context.createMediaElementSource(audio.current);
        const preamp = context.createGain();
        const filters = frequencies.map((frequency, i) => {
          const filter = context.createBiquadFilter();
          filter.type =
            i === 0 ? 'lowshelf' : i === frequencies.length - 1 ? 'highshelf' : 'peaking';
          filter.frequency.value = frequency;
          filter.Q.value = 1;
          filter.gain.value = eqState.current.enabled ? eqState.current.gains[i] : 0;
          return filter;
        });
        preamp.gain.value = eqState.current.enabled
          ? Math.pow(10, -Math.max(0, ...eqState.current.gains) / 20)
          : 1;
        source.connect(preamp);
        let previous = preamp;
        filters.forEach((filter) => {
          previous.connect(filter);
          previous = filter;
        });
        previous.connect(analyser);
        analyser.connect(context.destination);
        audioAnalysis.current = { context, analyser, filters, preamp };
      }
      if (['suspended', 'interrupted'].includes(audioAnalysis.current?.context.state))
        audioAnalysis.current.context.resume().catch(() => {});
    } catch {
      /* Playback remains available when audio analysis is unsupported. */
    }
  }, [audio, nativeEqualizer]);
  return {
    audioAnalysis,
    prepareAnalysis,
    nativeEqualizer,
    nativeProfile,
    eqEnabled,
    setEqEnabled,
    eqGains,
    setEqGains,
  };
}
