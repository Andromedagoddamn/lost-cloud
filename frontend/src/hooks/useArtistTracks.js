import { useCallback, useEffect, useRef, useState } from 'react';
import { api, request } from '../lib/api';

export function useArtistTracks(trackId, updateQueue, onLibraryChanged) {
  const [artist, setArtist] = useState(null);
  const [tracks, setTracks] = useState([]);
  const [nextOffset, setNextOffset] = useState(0);
  const [total, setTotal] = useState(0);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const [likeError, setLikeError] = useState(null);
  const [busyId, setBusyId] = useState(null);
  const previousTracks = useRef(tracks);
  const loadingRef = useRef(false);

  const load = useCallback(
    async (offset, signal) => {
      if (loadingRef.current) return;
      loadingRef.current = true;
      setLoading(true);
      setError('');
      try {
        const data = await request(
          `/api/artists/by-track/${encodeURIComponent(trackId)}?offset=${offset}&limit=50`,
          { signal },
        );
        if (signal?.aborted) return;
        setArtist(data.artist);
        setTracks((previous) =>
          offset === 0 ? data.items || [] : [...previous, ...(data.items || [])],
        );
        setTotal(data.total || 0);
        setNextOffset(data.next_offset ?? null);
      } catch (err) {
        if (!signal?.aborted) setError(err.message);
      } finally {
        if (!signal?.aborted) {
          loadingRef.current = false;
          setLoading(false);
        }
      }
    },
    [trackId],
  );

  useEffect(() => {
    const controller = new AbortController();
    loadingRef.current = false;
    load(0, controller.signal);
    return () => controller.abort();
  }, [load]);
  useEffect(() => {
    updateQueue(previousTracks.current, tracks);
    previousTracks.current = tracks;
  }, [tracks, updateQueue]);

  const loadMore = () => {
    if (nextOffset !== null && !loadingRef.current) load(nextOffset);
  };
  const like = async (item) => {
    if (busyId !== null || item.liked) return;
    setBusyId(String(item.id));
    setLikeError(null);
    try {
      await api(`/api/artists/tracks/${encodeURIComponent(item.id)}/like`, 'POST');
      setTracks((previous) =>
        previous.map((entry) =>
          String(entry.id) === String(item.id) ? { ...entry, liked: true } : entry,
        ),
      );
      onLibraryChanged?.();
    } catch (err) {
      setLikeError({ item, message: err.message });
    } finally {
      setBusyId(null);
    }
  };

  return { artist, tracks, nextOffset, total, loading, error, likeError, busyId, loadMore, like };
}
