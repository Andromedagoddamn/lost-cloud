const normalizeTime = (value) => {
  const numeric = Number(value);
  return Number.isFinite(numeric) && numeric > 0 ? numeric : 0;
};

export function createPlaybackClock({ elapsed = 0, duration = 0 } = {}) {
  let snapshot = {
    elapsed: normalizeTime(elapsed),
    duration: normalizeTime(duration),
  };
  let elapsedSecond = Math.floor(snapshot.elapsed);
  const listeners = new Set();
  const secondListeners = new Set();

  const notify = (set) => {
    for (const listener of set) listener();
  };

  const subscribe = (listener) => {
    listeners.add(listener);
    return () => listeners.delete(listener);
  };

  const subscribeSecond = (listener) => {
    secondListeners.add(listener);
    return () => secondListeners.delete(listener);
  };

  const getSnapshot = () => snapshot;
  const getElapsed = () => snapshot.elapsed;
  const getDuration = () => snapshot.duration;
  const getElapsedSecond = () => elapsedSecond;

  const setElapsed = (value) => {
    const nextElapsed = normalizeTime(value);
    if (Object.is(nextElapsed, snapshot.elapsed)) return;
    const nextSecond = Math.floor(nextElapsed);
    const secondChanged = nextSecond !== elapsedSecond;
    elapsedSecond = nextSecond;
    snapshot = { elapsed: nextElapsed, duration: snapshot.duration };
    notify(listeners);
    if (secondChanged) notify(secondListeners);
  };

  const setDuration = (value) => {
    const nextDuration = normalizeTime(value);
    if (Object.is(nextDuration, snapshot.duration)) return;
    snapshot = { elapsed: snapshot.elapsed, duration: nextDuration };
    notify(listeners);
  };

  const reset = ({ elapsed: nextElapsedInput = 0, duration: nextDurationInput = 0 } = {}) => {
    const nextElapsed = normalizeTime(nextElapsedInput);
    const nextDuration = normalizeTime(nextDurationInput);
    if (Object.is(nextElapsed, snapshot.elapsed) && Object.is(nextDuration, snapshot.duration)) {
      return;
    }
    const nextSecond = Math.floor(nextElapsed);
    const secondChanged = nextSecond !== elapsedSecond;
    elapsedSecond = nextSecond;
    snapshot = { elapsed: nextElapsed, duration: nextDuration };
    notify(listeners);
    if (secondChanged) notify(secondListeners);
  };

  return {
    subscribe,
    subscribeSecond,
    getSnapshot,
    getElapsed,
    getDuration,
    getElapsedSecond,
    setElapsed,
    setDuration,
    reset,
  };
}
