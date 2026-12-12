import { useCallback, useEffect, useRef, useState } from 'react';
import { request } from '../lib/api';

export function useTrackSearch(enabled, query, updateQueue) {
  const [tracks, setTracks] = useState([]);
  const [queueTracks, setQueueTracks] = useState([]);
  const [nextOffset, setNextOffset] = useState(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const requestId = useRef(0);
  const pendingSearch = useRef(null);
  const activeController = useRef(null);
  const loadingRef = useRef(false);
  const previousTracks = useRef(queueTracks);
  const state = useRef({ nextOffset, query });
  state.current = { nextOffset, query, tracks };

  const load = useCallback(async (offset, signal, id) => {
    const normalized = state.current.query.trim();
    loadingRef.current = true;
    setLoading(true);
    setError('');
    try {
      const data = await request(
        `/api/search/tracks?q=${encodeURIComponent(normalized)}&offset=${offset}&limit=50`,
        { signal },
      );
      if (signal.aborted || id !== requestId.current) return;
      const items = Array.isArray(data.items) ? data.items : [];
      const nextTracks = offset === 0 ? items : [...state.current.tracks, ...items];
      setTracks(nextTracks);
      setQueueTracks(nextTracks);
      setNextOffset(Number.isInteger(data.next_offset) ? data.next_offset : null);
    } catch (err) {
      if (!signal.aborted && id === requestId.current) setError(err.message);
    } finally {
      if (!signal.aborted && id === requestId.current) {
        loadingRef.current = false;
        setLoading(false);
      }
    }
  }, []);

  useEffect(() => {
    const id = ++requestId.current;
    activeController.current?.abort();
    activeController.current = null;
    loadingRef.current = false;
    setLoading(false);
    setError('');
    if (!enabled || !query.trim()) {
      setTracks([]);
      setNextOffset(null);
      return;
    }
    const controller = new AbortController();
    activeController.current = controller;
    setLoading(true);
    const start = () => {
      clearTimeout(timer);
      pendingSearch.current = null;
      load(0, controller.signal, id);
    };
    const timer = setTimeout(start, 350);
    pendingSearch.current = start;
    return () => {
      clearTimeout(timer);
      pendingSearch.current = null;
      controller.abort();
    };
  }, [enabled, query, load]);

  useEffect(() => {
    updateQueue(previousTracks.current, queueTracks);
    previousTracks.current = queueTracks;
  }, [queueTracks, updateQueue]);
  useEffect(
    () => () => {
      requestId.current += 1;
      activeController.current?.abort();
    },
    [],
  );

  const loadMore = useCallback(() => {
    const { nextOffset, query: currentQuery } = state.current;
    const offset = nextOffset ?? 0;
    if (loadingRef.current || (nextOffset === null && !error) || !currentQuery.trim()) return;
    const id = requestId.current;
    activeController.current?.abort();
    const controller = new AbortController();
    activeController.current = controller;
    load(offset, controller.signal, id);
  }, [load, error]);

  const submit = useCallback(() => pendingSearch.current?.(), []);
  return { tracks, nextOffset, loading, error, loadMore, submit };
}
