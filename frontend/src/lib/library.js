const compareText = new Intl.Collator('ru', { sensitivity: 'base', numeric: true }).compare;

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
  const result = source.filter((track) => {
    const local = offlineIds.has(String(track.id));
    const duration = Number(track.duration);
    if (
      (storageFilter === 'server' && !track.downloaded) ||
      (storageFilter === 'device' && !local) ||
      (storageFilter === 'missing' && track.downloaded)
    )
      return false;
    if (availabilityFilter !== 'all' && (track.availability || 'unknown') !== availabilityFilter)
      return false;
    if (durationFilter !== 'all' && (!Number.isFinite(duration) || duration <= 0)) return false;
    if (
      (durationFilter === 'short' && duration >= 180) ||
      (durationFilter === 'medium' && (duration < 180 || duration > 300)) ||
      (durationFilter === 'long' && duration <= 300)
    )
      return false;
    return true;
  });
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
  if (sort === 'downloaded')
    result.sort((a, b) => (Date.parse(b.downloaded_at) || 0) - (Date.parse(a.downloaded_at) || 0));
  if (sort === 'released')
    result.sort((a, b) => (b.released_at ?? -Infinity) - (a.released_at ?? -Infinity));
  if (sort === 'likes')
    result.sort((a, b) => {
      // Tracks saved from SoundCloud search are not likes: keep them above the
      // ranked Likes list until a sync adds them to the real SoundCloud likes.
      if (Boolean(a.local_only) !== Boolean(b.local_only)) return a.local_only ? -1 : 1;
      if (a.local_only) return (Date.parse(b.added_at) || 0) - (Date.parse(a.added_at) || 0);
      return (
        (a.likes_position ?? Number.MAX_SAFE_INTEGER) -
          (b.likes_position ?? Number.MAX_SAFE_INTEGER) ||
        (Date.parse(b.liked_at ?? b.added_at) || 0) - (Date.parse(a.liked_at ?? a.added_at) || 0)
      );
    });
  return result;
}
