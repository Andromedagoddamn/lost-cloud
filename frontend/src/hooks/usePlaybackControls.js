import { useCallback, useRef } from 'react';

export function usePlaybackControls(audio, prepareAnalysis, setActionError) {
  const playRequest = useRef(0);
  const wantsPlayback = useRef(false);
  const resumePlayback = useCallback(() => {
    const player = audio.current;
    if (!player?.getAttribute('src')) return;
    wantsPlayback.current = true;
    try {
      const session = navigator.audioSession;
      if (session && session.type !== 'playback') session.type = 'playback';
    } catch {
      // Playback is still available on browsers without this session type.
    }
    prepareAnalysis();
    const request = ++playRequest.current;
    setActionError('');
    if (player.error) {
      const position = player.currentTime;
      player.load();
      player.currentTime = position;
    }
    player.play().catch((error) => {
      if (request === playRequest.current && error.name !== 'AbortError')
        setActionError(
          error.name === 'NotAllowedError'
            ? 'Браузер приостановил запуск. Открой LostCloud и нажми «Воспроизвести».'
            : 'Не удалось воспроизвести трек. Проверь подключение или наличие файла на устройстве.',
        );
    });
  }, [audio, prepareAnalysis, setActionError]);
  const pausePlayback = useCallback(() => {
    wantsPlayback.current = false;
    ++playRequest.current;
    audio.current?.pause();
  }, [audio]);
  return { wantsPlayback, resumePlayback, pausePlayback };
}
