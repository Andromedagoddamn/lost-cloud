import { usePlaybackControls } from './usePlaybackControls';
import { usePlayerEvents } from './usePlayerEvents';
import { useCallback, useEffect, useRef, useState } from 'react';
import { audioUrl } from '../lib/api';
import { updateMediaMetadata } from '../lib/media-metadata';
import { navigationQueue } from '../lib/playback-queue';
import { useAudioEngine } from './useAudioEngine';
import { useKeyboardPlayback } from './useKeyboardPlayback';
import { useNativeEqualizer } from './useNativeEqualizer';
import { createListeningCollector } from '../lib/listening-events';

export function usePlayer(saved, visibleTracks, setActionError, onDeleteRequest) {
  const trackTaps = useRef({ id: null, count: 0, time: 0 });
  const restoredTrack =
    saved.track && typeof saved.track.id === 'string' && /^\d+$/.test(saved.track.id)
      ? saved.track
      : null;
  const restorePending = useRef(Boolean(restoredTrack));
  const [{ queue, index: queueIndex }, setQueueState] = useState(() =>
    restoredTrack ? { queue: [restoredTrack], index: 0 } : { queue: [], index: -1 },
  );
  const [playing, setPlaying] = useState(false);
  const [elapsed, setElapsed] = useState(
    Number.isFinite(saved.elapsed) && saved.elapsed > 0 ? saved.elapsed : 0,
  );
  const [duration, setDuration] = useState(Number(restoredTrack?.duration) || 0);
  const audio = useRef(null);
  const listening = useRef(null);
  if (!listening.current) listening.current = createListeningCollector();
  const playback = useRef(null);
  const loadedTrackId = useRef(null);
  const lastPosition = useRef(0);
  const engine = useAudioEngine(audio);
  const { audioAnalysis, prepareAnalysis, nativeEqualizer, nativeProfile } = engine;
  const current = queue[queueIndex];
  const currentId = current ? String(current.id) : null;
  const navigation = navigationQueue({ queue, index: queueIndex, visibleTracks });
  const setSource = useCallback((player, url, position = 0) => {
    lastPosition.current = position;
    player.src = url;
    if (position > 0) player.currentTime = position;
  }, []);
  playback.current = { queue, index: queueIndex, visibleTracks };
  const {
    wantsPlayback,
    resumePlayback: resumeSource,
    pausePlayback,
  } = usePlaybackControls(audio, prepareAnalysis, setActionError);
  const resumeState = useRef(null);
  resumeState.current = { current, nativeProfile, elapsed: saved.elapsed };
  const resumePlayback = useCallback(() => {
    const {
      current: restored,
      nativeProfile: profile,
      elapsed: savedElapsed,
    } = resumeState.current;
    if (restorePending.current && restored && audio.current) {
      restorePending.current = false;
      loadedTrackId.current = String(restored.id);
      const position = Number.isFinite(savedElapsed) && savedElapsed > 0 ? savedElapsed : 0;
      setSource(audio.current, audioUrl(restored.id, profile), position);
    }
    resumeSource();
  }, [audio, resumeSource, setSource]);
  const startTrack = useCallback(
    (nextQueue, index) => {
      const track = nextQueue[index];
      const player = audio.current;
      if (!track || !player) return;
      // Do this synchronously inside the OS command, without waiting for a React
      // effect or animation frame (which iOS can defer in a background tab).
      listening.current.tick(
        !player.paused && !player.seeking,
        loadedTrackId.current,
        player.currentTime,
      );
      listening.current.switchTrack(track.id);
      playback.current = { ...playback.current, queue: nextQueue, index };
      loadedTrackId.current = String(track.id);
      restorePending.current = false;
      setSource(player, audioUrl(track.id, nativeProfile));
      updateMediaMetadata(track);
      setQueueState({ queue: nextQueue, index });
      setElapsed(0);
      setDuration(Number(track.duration) || 0);
      resumePlayback();
    },
    [nativeProfile, resumePlayback, setSource],
  );
  useNativeEqualizer({
    audio,
    currentId,
    nativeEqualizer,
    nativeProfile,
    loadedTrackId,
    wantsPlayback,
    setSource,
    resumePlayback,
    setActionError,
  });
  const playAt = useCallback(
    (index) => {
      const chosen = visibleTracks[index];
      if (!chosen) return;
      const now = Date.now();
      const taps = trackTaps.current;
      const count = taps.id === String(chosen.id) && now - taps.time < 600 ? taps.count + 1 : 1;
      trackTaps.current = { id: String(chosen.id), count, time: now };
      if (count === 3) {
        trackTaps.current.count = 0;
        onDeleteRequest(chosen);
        return;
      }
      if (current && String(current.id) === String(chosen.id)) {
        if (audio.current.paused || audio.current.error) resumePlayback();
        else pausePlayback();
        return;
      }
      startTrack(visibleTracks, index);
    },
    [visibleTracks, current, resumePlayback, pausePlayback, startTrack, onDeleteRequest],
  );
  function togglePlay() {
    const player = audio.current;
    if (!current) {
      if (visibleTracks.length) playAt(0);
      return;
    }
    if (player.paused || player.error) resumePlayback();
    else pausePlayback();
  }
  function changeTrack(direction) {
    const { queue: nextQueue, index } = navigationQueue(playback.current);
    const next = index + direction;
    if (index >= 0 && next >= 0 && next < nextQueue.length) startTrack(nextQueue, next);
    else if (direction < 0 && index === 0) {
      audio.current.currentTime = 0;
    } else if (audio.current.ended) setPlaying(false);
  }
  useKeyboardPlayback(togglePlay);
  const mediaActions = useRef(null);
  const onEnded = useRef(null);
  mediaActions.current = {
    play: resumePlayback,
    pause: pausePlayback,
    previous: () => changeTrack(-1),
    next: () => changeTrack(1),
    ended: () => onEnded.current?.(),
  };
  usePlayerEvents({
    audio,
    audioAnalysis,
    lastPosition,
    listening,
    loadedTrackId,
    mediaActions,
    setActionError,
    setDuration,
    setElapsed,
    setPlaying,
    setSource,
    wantsPlayback,
  });
  useEffect(() => {
    updateMediaMetadata(current);
  }, [current]);
  const updateQueue = useCallback((previous, next) => {
    setQueueState((state) => (state.queue === previous ? { ...state, queue: next } : state));
  }, []);
  function removeFromQueue(id) {
    if (String(current?.id) === id) {
      playback.current = { ...playback.current, queue: [], index: -1 };
      pausePlayback();
      audio.current?.removeAttribute('src');
      audio.current?.load();
      loadedTrackId.current = null;
      setQueueState({ queue: [], index: -1 });
      setPlaying(false);
    } else {
      const nextQueue = queue.filter((track) => String(track.id) !== id);
      setQueueState({
        queue: nextQueue,
        index: nextQueue.findIndex((track) => String(track.id) === String(current?.id)),
      });
    }
  }
  return {
    ...engine,
    audio,
    playback,
    onEnded,
    current,
    navigation,
    playing,
    elapsed,
    setElapsed,
    duration,
    startTrack,
    updateQueue,
    playAt,
    togglePlay,
    changeTrack,
    removeFromQueue,
  };
}
