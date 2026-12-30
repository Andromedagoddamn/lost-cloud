import { useEffect } from 'react';
import { audioUrl } from '../lib/api';
import { bindMediaSession } from '../media-session';

// Keep native media events, lifecycle persistence, and OS controls bound to one audio element.
export function usePlayerEvents({
  audio,
  audioAnalysis,
  clock,
  lastPosition,
  listening,
  loadedTrackId,
  mediaActions,
  setActionError,
  setPlaying,
  setSource,
  wantsPlayback,
}) {
  useEffect(() => {
    const player = audio.current;
    const collector = listening.current;
    const events = {
      timeupdate: () => {
        lastPosition.current = player.currentTime;
        clock.setElapsed(player.currentTime);
        collector.tick(
          !player.paused && !player.seeking,
          loadedTrackId.current,
          player.currentTime,
        );
      },
      seeked: () => {
        lastPosition.current = player.currentTime;
        clock.setElapsed(player.currentTime);
      },
      durationchange: () => {
        if (Number.isFinite(player.duration)) clock.setDuration(player.duration);
      },
      play: () => {
        setPlaying(!player.paused);
        if (!player.paused && loadedTrackId.current)
          collector.playing(loadedTrackId.current, player.currentTime);
      },
      playing: () => {
        if (loadedTrackId.current) collector.playing(loadedTrackId.current, player.currentTime);
      },
      pause: () => {
        if (!player.paused) return; // A queued pause from an earlier source.
        setPlaying(false);
        collector.pause();
        // Release the desktop effects graph while the media element is paused.
        const context = audioAnalysis.current?.context;
        if (context?.state === 'running')
          context
            .suspend()
            .then(() => {
              if (!player.paused) context.resume().catch(() => {});
            })
            .catch(() => {});
      },
      ended: () => {
        if (player.ended) {
          collector.pause();
          setPlaying(false);
          mediaActions.current.ended();
        }
      },
      error: () => {
        const source = player.getAttribute('src');
        if (!player.error || !source) return;
        if (source.includes('?eq=') && loadedTrackId.current) {
          const position = player.currentTime || lastPosition.current;
          setSource(player, audioUrl(loadedTrackId.current), position);
          if (wantsPlayback.current) mediaActions.current.play();
          setActionError('Версия с эквалайзером недоступна. Загружаю оригинал трека.');
          return;
        }
        setPlaying(false);
        setActionError(
          'Не удалось загрузить аудио. Проверь подключение или наличие файла на устройстве.',
        );
      },
    };
    for (const [name, handler] of Object.entries(events)) player.addEventListener(name, handler);
    const lifecycle = () => collector.flush();
    const pagehide = () => {
      collector.tick(!player.paused && !player.seeking, loadedTrackId.current, player.currentTime);
      collector.pause();
    };
    window.addEventListener('online', lifecycle);
    collector.flush();
    document.addEventListener('visibilitychange', lifecycle);
    window.addEventListener('pagehide', pagehide);
    const unbind = bindMediaSession(player, () => mediaActions.current, navigator.mediaSession);
    return () => {
      unbind();
      document.removeEventListener('visibilitychange', lifecycle);
      window.removeEventListener('pagehide', pagehide);
      window.removeEventListener('online', lifecycle);
      collector.dispose();
      for (const [name, handler] of Object.entries(events))
        player.removeEventListener(name, handler);
    };
  }, [
    audio,
    audioAnalysis,
    clock,
    lastPosition,
    listening,
    loadedTrackId,
    mediaActions,
    setActionError,
    setPlaying,
    setSource,
    wantsPlayback,
  ]);
}
