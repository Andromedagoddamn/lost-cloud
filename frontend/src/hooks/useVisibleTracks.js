import { useEffect, useMemo, useRef, useState } from 'react';
import { makeSearch } from '../search';
import { selectTracks } from '../lib/library';

const EMPTY_OFFLINE_IDS = new Set();
const NOOP_SEARCH = () => [];
const WORKER_THRESHOLD = 2000;
const WORKER_SLOTS = 2;

export function useVisibleTracks({
  tracks,
  offline,
  view,
  deferredQuery,
  offlineIds,
  storageFilter = 'all',
  availabilityFilter = 'all',
  durationFilter = 'all',
  sort,
}) {
  const sourceTracks = view === 'offline' ? offline : tracks;
  const trimmedQuery = String(deferredQuery || '').trim();
  const [workerFailed, setWorkerFailed] = useState(false);
  const [workerResult, setWorkerResult] = useState(null);

  const workerRef = useRef(null);
  const datasetIdsRef = useRef(new WeakMap());
  const nextDatasetIdRef = useRef(1);
  const indexedSlotsRef = useRef([]);
  const requestIdRef = useRef(0);
  const activeDatasetIdRef = useRef(0);
  const activeSourceRef = useRef(sourceTracks);

  const currentDatasetId = useMemo(() => {
    let id = datasetIdsRef.current.get(sourceTracks);
    if (!id) {
      id = nextDatasetIdRef.current++;
      datasetIdsRef.current.set(sourceTracks, id);
    }
    return id;
  }, [sourceTracks]);

  const useWorker =
    !workerFailed &&
    typeof Worker !== 'undefined' &&
    trimmedQuery.length > 0 &&
    sourceTracks.length > WORKER_THRESHOLD;

  useEffect(() => {
    return () => {
      if (workerRef.current) {
        workerRef.current.terminate();
        workerRef.current = null;
      }
      indexedSlotsRef.current = [];
    };
  }, []);

  useEffect(() => {
    activeDatasetIdRef.current = currentDatasetId;
    activeSourceRef.current = sourceTracks;

    if (!useWorker) {
      requestIdRef.current++;
      return;
    }

    let worker = workerRef.current;
    if (!worker) {
      try {
        worker = new Worker(new URL('../workers/search.worker.js', import.meta.url), {
          type: 'module',
        });
      } catch {
        setWorkerFailed(true);
        return;
      }
      worker.onmessage = (event) => {
        const msg = event.data;
        if (!msg || msg.type !== 'result') return;
        if (
          msg.requestId !== requestIdRef.current ||
          msg.datasetId !== activeDatasetIdRef.current
        ) {
          return;
        }
        const source = activeSourceRef.current;
        const indices = msg.indices;
        const n = indices.length;
        const matched = new Array(n);
        for (let i = 0; i < n; i++) matched[i] = source[indices[i]];
        setWorkerResult({ datasetId: msg.datasetId, query: msg.query, tracks: matched });
      };
      worker.onerror = () => {
        worker.terminate();
        if (workerRef.current === worker) workerRef.current = null;
        indexedSlotsRef.current = [];
        setWorkerFailed(true);
      };
      workerRef.current = worker;
    }

    const slots = indexedSlotsRef.current;
    const slotIdx = slots.indexOf(currentDatasetId);
    if (slotIdx < 0) {
      const n = sourceTracks.length;
      const titles = new Array(n);
      const artists = new Array(n);
      for (let i = 0; i < n; i++) {
        const t = sourceTracks[i];
        titles[i] = t.title || '';
        artists[i] = t.artist || '';
      }
      worker.postMessage({ type: 'index', datasetId: currentDatasetId, titles, artists });
      slots.unshift(currentDatasetId);
      if (slots.length > WORKER_SLOTS) slots.pop();
    } else if (slotIdx > 0) {
      slots.splice(slotIdx, 1);
      slots.unshift(currentDatasetId);
    }

    const requestId = ++requestIdRef.current;
    worker.postMessage({
      type: 'search',
      requestId,
      datasetId: currentDatasetId,
      query: trimmedQuery,
    });
  }, [useWorker, currentDatasetId, sourceTracks, trimmedQuery]);

  const searchTracks = useMemo(() => makeSearch(tracks), [tracks]);
  const searchOffline = useMemo(() => makeSearch(offline), [offline]);

  const workerMatched = useMemo(() => {
    if (!useWorker) return null;
    if (workerResult && workerResult.datasetId === currentDatasetId) {
      return workerResult.tracks;
    }
    return sourceTracks;
  }, [useWorker, workerResult, currentDatasetId, sourceTracks]);

  const workerSearch = useMemo(() => () => workerMatched, [workerMatched]);

  const activeSearchTracks =
    view === 'offline' ? NOOP_SEARCH : useWorker ? workerSearch : searchTracks;
  const activeSearchOffline =
    view === 'offline' ? (useWorker ? workerSearch : searchOffline) : NOOP_SEARCH;
  const activeOfflineIds = storageFilter !== 'all' ? offlineIds : EMPTY_OFFLINE_IDS;

  return useMemo(
    () =>
      selectTracks({
        tracks,
        view,
        searchTracks: activeSearchTracks,
        searchOffline: activeSearchOffline,
        deferredQuery,
        offlineIds: activeOfflineIds,
        storageFilter,
        availabilityFilter,
        durationFilter,
        sort,
      }),
    [
      tracks,
      view,
      activeSearchTracks,
      activeSearchOffline,
      deferredQuery,
      activeOfflineIds,
      storageFilter,
      availabilityFilter,
      durationFilter,
      sort,
    ],
  );
}
