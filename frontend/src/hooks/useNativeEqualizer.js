import { useEffect } from 'react';
import { audioUrl } from '../lib/api';

export function useNativeEqualizer({
  audio,
  currentId,
  nativeEqualizer,
  nativeProfile,
  loadedTrackId,
  wantsPlayback,
  setSource,
  resumePlayback,
  setActionError,
}) {
  useEffect(() => {
    if (!nativeEqualizer || !currentId || loadedTrackId.current !== currentId) return;
    const player = audio.current;
    const desired = audioUrl(currentId, nativeProfile);
    const original = player.getAttribute('src');
    if (desired === original) return;
    const controller = new AbortController();
    const { signal } = controller;
    const stillCurrent = () =>
      !signal.aborted &&
      loadedTrackId.current === currentId &&
      player.getAttribute('src') === original;
    const timer = setTimeout(async () => {
      try {
        // Prepare the new filter profile on the server while the old source plays.
        if (nativeProfile) {
          const response = await fetch(desired, { method: 'HEAD', cache: 'no-store', signal });
          if (!response.ok) throw new Error('Equalized source unavailable');
        }
        if (!stillCurrent()) return;
        const continuePlaying = !player.paused && !player.ended && wantsPlayback.current;
        setSource(player, desired, player.currentTime);
        if (continuePlaying) resumePlayback();
        else setActionError('');
      } catch {
        if (stillCurrent())
          setActionError('Сервер не смог применить настройки эквалайзера к этому треку.');
      }
    }, 300);
    return () => {
      clearTimeout(timer);
      controller.abort();
    };
  }, [
    audio,
    currentId,
    loadedTrackId,
    nativeEqualizer,
    nativeProfile,
    resumePlayback,
    setActionError,
    setSource,
    wantsPlayback,
  ]);
}
