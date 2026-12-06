import { useEffect, useRef } from 'react';

export const PLAYER_PREFERENCES = 'lostcloud-player-v1';

export function usePlayerPreferences({ audio, playback, current, elapsed, view, query, sort }) {
  const elapsedRef = useRef(elapsed);
  elapsedRef.current = elapsed;
  useEffect(() => {
    const element = audio.current;
    const save = () => {
      const track = playback.current.queue[playback.current.index];
      try {
        localStorage.setItem(
          PLAYER_PREFERENCES,
          JSON.stringify({
            view,
            query,
            sort,
            elapsed: track
              ? element.getAttribute('src')
                ? element.currentTime
                : elapsedRef.current
              : 0,
            track: track
              ? {
                  id: String(track.id),
                  title: track.title,
                  artist: track.artist,
                  duration: track.duration,
                  artwork_url: track.artwork_url,
                  downloaded: track.downloaded,
                }
              : null,
          }),
        );
      } catch {
        /* Storage may be disabled. */
      }
    };
    const saveWhenHidden = () => {
      if (document.visibilityState === 'hidden') save();
    };
    const mediaEvents = ['timeupdate', 'pause', 'seeked'];
    save();
    for (const event of mediaEvents) element.addEventListener(event, save);
    document.addEventListener('visibilitychange', saveWhenHidden);
    window.addEventListener('pagehide', save);
    return () => {
      for (const event of mediaEvents) element.removeEventListener(event, save);
      document.removeEventListener('visibilitychange', saveWhenHidden);
      window.removeEventListener('pagehide', save);
    };
  }, [audio, playback, view, query, sort, current]);
}
