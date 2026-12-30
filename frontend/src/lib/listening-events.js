const ENDPOINT = '/api/listening/events';
const STORAGE_KEY = 'lostcloud-listening-events-v1';

export function createListeningCollector({
  fetchImpl = fetch,
  storage = globalThis.localStorage,
  now = () => Date.now(),
  randomUUID = () => globalThis.crypto.randomUUID(),
} = {}) {
  let session = null;
  let lastTick = null;
  let flushPromise = null;
  const read = () => {
    try {
      return JSON.parse(storage?.getItem(STORAGE_KEY) || '[]');
    } catch {
      return [];
    }
  };
  const save = (items) => {
    try {
      storage?.setItem(STORAGE_KEY, JSON.stringify(items));
    } catch {}
  };
  const enqueue = () => {
    if (session && session.seconds >= 1) {
      save([
        ...read(),
        {
          event_id: session.event_id,
          track_id: session.track_id,
          started_at: session.started_at,
          seconds: Math.floor(session.seconds),
        },
      ]);
    }
    session = null;
    lastTick = null;
  };
  const flush = () => {
    if (flushPromise) return flushPromise;
    flushPromise = (async () => {
      const items = read();
      for (const item of items) {
        try {
          const response = await fetchImpl(ENDPOINT, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(item),
            keepalive: true,
          });
          if (!response.ok) break;
          save(read().filter((entry) => entry.event_id !== item.event_id));
        } catch {
          break;
        }
      }
    })().finally(() => {
      flushPromise = null;
    });
    return flushPromise;
  };
  return {
    playing(trackId, position) {
      if (!session || session.track_id !== String(trackId)) {
        enqueue();
        session = {
          event_id: randomUUID(),
          track_id: String(trackId),
          started_at: new Date(now()).toISOString(),
          seconds: 0,
        };
      }
      lastTick = { at: now(), position };
    },
    tick(playing, trackId, position) {
      const at = now();
      if (playing && session && session.track_id === String(trackId) && lastTick) {
        const wall = (at - lastTick.at) / 1000;
        const media = position - lastTick.position;
        if (wall > 0 && wall < 10 && media >= 0 && media <= wall * 1.5)
          session.seconds += Math.min(wall, media);
      }
      lastTick = playing && session ? { at, position } : null;
    },
    pause() {
      enqueue();
      flush();
    },
    switchTrack(trackId) {
      if (session?.track_id !== String(trackId)) {
        enqueue();
        flush();
      }
    },
    flush,
    dispose() {
      enqueue();
      flush();
    },
  };
}
