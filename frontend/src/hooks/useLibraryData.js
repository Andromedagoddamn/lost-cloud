import { useCallback, useEffect, useRef, useState } from 'react';
import { request, loadLibraryTracks } from '../lib/api';

function isSameStatus(a, b) {
  if (a === b) return true;
  if (!a || !b) return false;
  const keysA = Object.keys(a);
  const keysB = Object.keys(b);
  if (keysA.length !== keysB.length) return false;
  for (const key of keysA) {
    if (!Object.prototype.hasOwnProperty.call(b, key)) return false;
    const va = a[key];
    const vb = b[key];
    if (va !== vb) {
      if (va && vb && typeof va === 'object' && typeof vb === 'object') {
        if (JSON.stringify(va) !== JSON.stringify(vb)) return false;
      } else {
        return false;
      }
    }
  }
  return true;
}

export function useLibraryData(view, deferredQuery, setActionError) {
  const [refresh, setRefresh] = useState(0);
  const previousStatus = useRef(null);
  const [status, setStatus] = useState(null);
  const [serverError, setServerError] = useState('');
  const [downloadingId, setDownloadingId] = useState(null);
  const syncRunning = Boolean(status?.sync_running);
  useEffect(() => {
    if (!syncRunning) {
      setDownloadingId(null);
      return;
    }
    let active = true;
    let timer = null;
    const poll = () => {
      if (document.visibilityState === 'hidden') return;
      fetch('/current-download.json', { cache: 'no-store' })
        .then((r) => (r.ok ? r.json() : null))
        .then((data) => {
          if (active) setDownloadingId(typeof data?.id === 'string' ? data.id : null);
        })
        .catch(() => {
          if (active) setDownloadingId(null);
        });
    };
    const start = () => {
      if (timer !== null) return;
      poll();
      timer = setInterval(poll, 1500);
    };
    const stop = () => {
      if (timer === null) return;
      clearInterval(timer);
      timer = null;
    };
    const onVisibilityChange = () => {
      if (document.visibilityState === 'hidden') stop();
      else start();
    };
    if (document.visibilityState !== 'hidden') start();
    document.addEventListener('visibilitychange', onVisibilityChange);
    return () => {
      active = false;
      stop();
      document.removeEventListener('visibilitychange', onVisibilityChange);
    };
  }, [syncRunning]);
  const [tracks, setTracks] = useState([]);
  const [total, setTotal] = useState(0);
  const [loading, setLoading] = useState(true);
  const [recentlyDownloaded, setRecentlyDownloaded] = useState(() => new Set());
  const downloadSnapshot = useRef(null);
  useEffect(() => {
    if (!recentlyDownloaded.size) return;
    const timer = setTimeout(() => setRecentlyDownloaded(new Set()), 1600);
    return () => clearTimeout(timer);
  }, [recentlyDownloaded]);
  useEffect(() => {
    if (deferredQuery) {
      downloadSnapshot.current = null;
      return;
    }
    const current = new Set(tracks.filter((t) => t.downloaded).map((t) => String(t.id)));
    if (downloadSnapshot.current && status?.sync_running) {
      const added = [...current].filter((id) => !downloadSnapshot.current.has(id));
      if (added.length) setRecentlyDownloaded(new Set(added));
    }
    downloadSnapshot.current = current;
  }, [tracks, deferredQuery, status?.sync_running]);
  const [history, setHistory] = useState([]);
  const [historyLoading, setHistoryLoading] = useState(false);
  const historyLoaded = useRef(false);
  const statusRequest = useRef(0);
  const loadStatus = useCallback(async () => {
    const id = ++statusRequest.current;
    try {
      const next = await request('/api/status');
      if (id !== statusRequest.current) return;
      setStatus((previous) => (isSameStatus(previous, next) ? previous : next));
      setServerError('');
      const previous = previousStatus.current;
      if (
        previous &&
        ((previous.sync_running && !next.sync_running) ||
          previous.last_sync !== next.last_sync ||
          previous.likes_revision !== next.likes_revision ||
          previous.total_tracks !== next.total_tracks ||
          previous.downloaded_tracks !== next.downloaded_tracks)
      )
        setRefresh((n) => n + 1);
      previousStatus.current = next;
    } catch {
      if (id !== statusRequest.current) return;
      setServerError('Нет связи с сервером Honor');
      setStatus((previous) =>
        previous && previous.connected !== false ? { ...previous, connected: false } : previous,
      );
    }
  }, []);
  useEffect(() => {
    let timer = null;
    const start = () => {
      if (timer !== null) return;
      loadStatus();
      timer = setInterval(loadStatus, 5000);
    };
    const stop = () => {
      if (timer === null) return;
      clearInterval(timer);
      timer = null;
    };
    const onVisibilityChange = () => {
      if (document.visibilityState === 'hidden') stop();
      else start();
    };
    if (document.visibilityState !== 'hidden') start();
    document.addEventListener('visibilitychange', onVisibilityChange);
    return () => {
      stop();
      document.removeEventListener('visibilitychange', onVisibilityChange);
    };
  }, [loadStatus]);
  const activeRunId = status?.active_run_id;
  useEffect(() => {
    if (!activeRunId) return;
    const controller = new AbortController();
    const { signal } = controller;
    async function watch() {
      while (!signal.aborted) {
        const result = await request(`/api/sync/${activeRunId}/completion`, {
          signal,
          cache: 'no-store',
        });
        if (signal.aborted || !result.observed) return;
        if (result.finished) {
          await loadStatus();
          return;
        }
      }
    }
    // Periodic status checks also cover reconnections and older servers.
    watch().catch(() => {});
    return () => controller.abort();
  }, [activeRunId, loadStatus]);
  useEffect(() => {
    const controller = new AbortController();
    const { signal } = controller;
    loadLibraryTracks(signal)
      .then(({ items, total }) => {
        if (signal.aborted) return;
        setTracks(items);
        setTotal(total);
      })
      .catch((err) => {
        if (signal.aborted) return;
        setTracks([]);
        setTotal(0);
        setActionError(`Не удалось загрузить коллекцию: ${err.message}`);
      })
      .finally(() => {
        if (!signal.aborted) setLoading(false);
      });
    return () => controller.abort();
  }, [refresh, setActionError]);
  useEffect(() => {
    if (view !== 'history') return;
    let cancelled = false;
    if (!historyLoaded.current) setHistoryLoading(true);
    request('/api/sync/history?include_tracks=false')
      .then((data) => {
        if (!cancelled) {
          setHistory(data.items || []);
          historyLoaded.current = true;
        }
      })
      .catch((err) => {
        if (!cancelled) setActionError(err.message);
      })
      .finally(() => {
        if (!cancelled) setHistoryLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [view, refresh, setActionError]);
  return {
    status,
    serverError,
    downloadingId,
    tracks,
    setTracks,
    total,
    loading,
    recentlyDownloaded,
    history,
    historyLoading,
    setRefresh,
    loadStatus,
  };
}
