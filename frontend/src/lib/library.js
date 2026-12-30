const compareText = new Intl.Collator('ru', { sensitivity: 'base', numeric: true }).compare;
const timestampCache = new WeakMap();

function parseMs(value) {
  if (value == null || value === '') return 0;
  return Date.parse(value) || 0;
}

function getDownloadedMs(track) {
  let entry = timestampCache.get(track);
  const raw = track.downloaded_at;
  if (entry && entry.downloadedAt === raw && entry.downloadedMs !== undefined)
    return entry.downloadedMs;
  const ms = parseMs(raw);
  if (!entry) {
    entry = {};
    timestampCache.set(track, entry);
  }
  entry.downloadedAt = raw;
  entry.downloadedMs = ms;
  return ms;
}

function getAddedMs(track) {
  let entry = timestampCache.get(track);
  const raw = track.added_at;
  if (entry && entry.addedAt === raw && entry.addedMs !== undefined) return entry.addedMs;
  const ms = parseMs(raw);
  if (!entry) {
    entry = {};
    timestampCache.set(track, entry);
  }
  entry.addedAt = raw;
  entry.addedMs = ms;
  return ms;
}

function getLikedMs(track) {
  let entry = timestampCache.get(track);
  const raw = track.liked_at ?? track.added_at;
  if (entry && entry.likedSource === raw && entry.likedMs !== undefined) return entry.likedMs;
  const ms = parseMs(raw);
  if (!entry) {
    entry = {};
    timestampCache.set(track, entry);
  }
  entry.likedSource = raw;
  entry.likedMs = ms;
  return ms;
}

function offlineResults(tracks, matches) {
  const currentById = new Map(tracks.map((track) => [String(track.id), track]));
  return matches.map((track) => {
    const currentTrack = currentById.get(String(track.id));
    return {
      ...track,
      availability: currentTrack?.availability ?? track.availability,
      likes_position: currentTrack?.likes_position ?? track.likes_position,
      released_at: currentTrack?.released_at ?? track.released_at,
      liked_at: currentTrack?.liked_at ?? track.liked_at,
      added_at: currentTrack?.added_at ?? track.added_at,
      local_only: currentTrack?.local_only ?? track.local_only,
      availabilitySnapshot: !currentTrack,
    };
  });
}

export function selectTracks({
  tracks,
  view,
  searchTracks,
  searchOffline,
  deferredQuery,
  offlineIds,
  storageFilter = 'all',
  availabilityFilter = 'all',
  durationFilter = 'all',
  sort,
}) {
  const source =
    view === 'offline'
      ? offlineResults(tracks, searchOffline(deferredQuery))
      : searchTracks(deferredQuery);
  const needsFilter =
    storageFilter !== 'all' || availabilityFilter !== 'all' || durationFilter !== 'all';
  const result = needsFilter
    ? source.filter((track) => {
        if (
          (storageFilter === 'server' && !track.downloaded) ||
          (storageFilter === 'device' && !offlineIds?.has(String(track.id))) ||
          (storageFilter === 'missing' && track.downloaded)
        )
          return false;
        if (
          availabilityFilter !== 'all' &&
          (track.availability || 'unknown') !== availabilityFilter
        )
          return false;
        if (durationFilter !== 'all') {
          const duration = Number(track.duration);
          if (!Number.isFinite(duration) || duration <= 0) return false;
          if (
            (durationFilter === 'short' && duration >= 180) ||
            (durationFilter === 'medium' && (duration < 180 || duration > 300)) ||
            (durationFilter === 'long' && duration <= 300)
          )
            return false;
        }
        return true;
      })
    : source.slice();
  if (sort === 'oldest') result.reverse();
  if (sort === 'title' || sort === 'artist')
    result.sort((a, b) => compareText(String(a[sort] || ''), String(b[sort] || '')));
  if (sort === 'shortest' || sort === 'longest')
    result.sort((a, b) => {
      const x = Number(a.duration) > 0 ? Number(a.duration) : null;
      const y = Number(b.duration) > 0 ? Number(b.duration) : null;
      return x === null
        ? y === null
          ? 0
          : 1
        : y === null
          ? -1
          : sort === 'shortest'
            ? x - y
            : y - x;
    });
  if (sort === 'downloaded' && result.length > 1) {
    const n = result.length;
    const order = Array.from({ length: n }, (_, i) => i);
    const times = new Float64Array(n);
    for (let i = 0; i < n; i++) times[i] = getDownloadedMs(result[i]);
    order.sort((i, j) => times[j] - times[i]);
    return order.map((i) => result[i]);
  }
  if (sort === 'released')
    result.sort((a, b) => (b.released_at ?? -Infinity) - (a.released_at ?? -Infinity));
  if (sort === 'likes' && result.length > 1) {
    // Tracks saved from SoundCloud search are not likes: keep them above the
    // ranked Likes list until a sync adds them to the real SoundCloud likes.
    const n = result.length;
    const order = Array.from({ length: n }, (_, i) => i);
    const localFlags = new Uint8Array(n);
    const likesPos = new Float64Array(n);
    const times = new Float64Array(n);
    times.fill(Number.NaN);
    for (let i = 0; i < n; i++) {
      const track = result[i];
      localFlags[i] = track.local_only ? 1 : 0;
      likesPos[i] = track.likes_position ?? Number.MAX_SAFE_INTEGER;
    }
    const getTime = (i) => {
      let ms = times[i];
      if (Number.isNaN(ms)) {
        const track = result[i];
        ms = localFlags[i] ? getAddedMs(track) : getLikedMs(track);
        times[i] = ms;
      }
      return ms;
    };
    order.sort((i, j) => {
      if (localFlags[i] !== localFlags[j]) return localFlags[i] ? -1 : 1;
      if (localFlags[i]) return getTime(j) - getTime(i);
      return likesPos[i] - likesPos[j] || getTime(j) - getTime(i);
    });
    return order.map((i) => result[i]);
  }
  return result;
}
