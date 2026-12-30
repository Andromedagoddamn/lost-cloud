export const PLAYER_PREFERENCES = 'lostcloud-player-v1';
export const TIMEUPDATE_SAVE_INTERVAL_MS = 5000;
export const QUERY_SAVE_DEBOUNCE_MS = 300;

export function serializeTrack(track) {
  if (!track) return null;
  return {
    id: String(track.id),
    title: track.title,
    artist: track.artist,
    duration: track.duration,
    artwork_url: track.artwork_url,
    downloaded: track.downloaded,
  };
}

export function createPlayerPreferencesController({
  getElement,
  getPlayback,
  getClock,
  getState,
  storage = globalThis.localStorage,
  key = PLAYER_PREFERENCES,
  throttleMs = TIMEUPDATE_SAVE_INTERVAL_MS,
  queryDebounceMs = QUERY_SAVE_DEBOUNCE_MS,
  now = () => Date.now(),
  setTimer = (fn, delay) => setTimeout(fn, delay),
  clearTimer = (id) => clearTimeout(id),
}) {
  let lastSavedAt = -Infinity;
  let queryTimer = null;

  const cancelQuerySave = () => {
    if (queryTimer !== null) {
      clearTimer(queryTimer);
      queryTimer = null;
    }
  };

  const saveNow = () => {
    cancelQuerySave();
    const playback = getPlayback();
    const track = playback?.queue?.[playback.index];
    const element = getElement();
    const clock = getClock();
    const { view, query, sort } = getState();
    const elapsed = track
      ? element?.getAttribute?.('src')
        ? element.currentTime
        : (clock?.getElapsed?.() ?? 0)
      : 0;
    lastSavedAt = now();
    try {
      storage?.setItem(
        key,
        JSON.stringify({
          view,
          query,
          sort,
          elapsed,
          track: serializeTrack(track),
        }),
      );
    } catch {
      /* Storage may be disabled. */
    }
  };

  const onTimeUpdate = () => {
    if (now() - lastSavedAt < throttleMs) return;
    saveNow();
  };

  const scheduleQuerySave = () => {
    cancelQuerySave();
    queryTimer = setTimer(() => {
      queryTimer = null;
      saveNow();
    }, queryDebounceMs);
  };

  const bind = (element, doc = globalThis.document, win = globalThis.window) => {
    const saveWhenHidden = () => {
      if (doc?.visibilityState === 'hidden') saveNow();
    };
    const immediateMediaEvents = ['pause', 'seeked', 'ended'];
    element?.addEventListener('timeupdate', onTimeUpdate);
    for (const event of immediateMediaEvents) element?.addEventListener(event, saveNow);
    doc?.addEventListener('visibilitychange', saveWhenHidden);
    win?.addEventListener('pagehide', saveNow);
    return () => {
      cancelQuerySave();
      element?.removeEventListener('timeupdate', onTimeUpdate);
      for (const event of immediateMediaEvents) element?.removeEventListener(event, saveNow);
      doc?.removeEventListener('visibilitychange', saveWhenHidden);
      win?.removeEventListener('pagehide', saveNow);
    };
  };

  return {
    saveNow,
    onTimeUpdate,
    scheduleQuerySave,
    cancelQuerySave,
    bind,
  };
}
