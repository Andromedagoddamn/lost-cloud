import { useMemo } from 'react';
import { makeSearch } from '../search';
import { selectTracks } from '../lib/library';

export function useVisibleTracks({ tracks, offline, view, deferredQuery, offlineIds, sort }) {
  const searchTracks = useMemo(() => makeSearch(tracks), [tracks]);
  const searchOffline = useMemo(() => makeSearch(offline), [offline]);
  return useMemo(
    () =>
      selectTracks({
        tracks,
        view,
        searchTracks,
        searchOffline,
        deferredQuery,
        offlineIds,
        sort,
      }),
    [tracks, view, searchTracks, searchOffline, deferredQuery, offlineIds, sort],
  );
}
