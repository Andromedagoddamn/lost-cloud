// Keep OS/headphone handlers installed while tracks change. Read the current
// queue at command time, and operate on the same audio element in the callback.
export function bindMediaSession(player, getActions, session) {
  if (!session) return () => {};
  const updatePosition = () => {
    if (!session.setPositionState) return;
    try {
      if (!Number.isFinite(player.duration) || player.duration <= 0) {
        session.setPositionState();
        return;
      }
      session.setPositionState({
        duration: player.duration,
        playbackRate: player.playbackRate || 1,
        position: Math.max(0, Math.min(player.duration, player.currentTime || 0)),
      });
    } catch {
      /* Older browsers may not support position state. */
    }
  };
  const updatePlayback = () => {
    session.playbackState = player.paused || player.ended || player.error ? 'paused' : 'playing';
    updatePosition();
  };
  const seek = (time) => {
    if (!Number.isFinite(time) || !Number.isFinite(player.duration) || player.duration <= 0) return;
    player.currentTime = Math.max(0, Math.min(player.duration, time));
    updatePosition();
  };
  const offset = (value) => (Number.isFinite(value) && value > 0 ? value : 10);
  const handlers = {
    play: () => getActions().play(),
    pause: () => getActions().pause(),
    previoustrack: () => getActions().previous(),
    nexttrack: () => getActions().next(),
    seekto: (details) => seek(details.seekTime),
    seekbackward: (details) => seek(player.currentTime - offset(details.seekOffset)),
    seekforward: (details) => seek(player.currentTime + offset(details.seekOffset)),
  };
  for (const [action, handler] of Object.entries(handlers)) {
    try {
      session.setActionHandler(action, handler);
    } catch {
      /* Unsupported action. */
    }
  }
  const events = ['loadedmetadata', 'durationchange', 'timeupdate', 'seeked', 'ratechange'];
  const playbackEvents = ['play', 'pause', 'ended', 'emptied', 'error'];
  for (const event of events) player.addEventListener(event, updatePosition);
  for (const event of playbackEvents) player.addEventListener(event, updatePlayback);
  updatePlayback();
  return () => {
    for (const action of Object.keys(handlers)) {
      try {
        session.setActionHandler(action, null);
      } catch {}
    }
    for (const event of events) player.removeEventListener(event, updatePosition);
    for (const event of playbackEvents) player.removeEventListener(event, updatePlayback);
  };
}
