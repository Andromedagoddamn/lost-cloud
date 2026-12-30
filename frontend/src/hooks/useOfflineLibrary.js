import { useCallback, useEffect, useMemo, useState } from 'react';
import { initOffline, listOfflineTracks, saveTrackOffline, removeTrackOffline } from '../offline';

export function useOfflineLibrary(setActionError) {
  const [offline, setOffline] = useState([]);
  const [offlineError, setOfflineError] = useState('');
  const [offlineReady, setOfflineReady] = useState(false);
  const [busyId, setBusyId] = useState(null);
  const reloadOffline = useCallback(async () => {
    try {
      setOffline(await listOfflineTracks());
      setOfflineError('');
    } catch (err) {
      setOfflineError(`Офлайн-библиотека недоступна: ${err.message}`);
    }
  }, []);
  useEffect(() => {
    let cancelled = false;
    let initError = '';
    const reloadPromise = reloadOffline();
    initOffline()
      .then(() => {
        if (!cancelled) setOfflineReady(true);
      })
      .catch((err) => {
        initError = `Офлайн-режим недоступен: ${err.message}`;
        if (!cancelled) setOfflineError(initError);
      });
    reloadPromise.then(() => {
      if (!cancelled && initError) setOfflineError(initError);
    });
    return () => {
      cancelled = true;
    };
  }, [reloadOffline]);
  const toggleOffline = useCallback(
    async (track, local) => {
      setBusyId(track.id);
      setActionError('');
      try {
        if (local) await removeTrackOffline(String(track.id));
        else await saveTrackOffline(track);
        await reloadOffline();
      } catch (err) {
        setActionError(`Не удалось ${local ? 'удалить' : 'скачать'} трек: ${err.message}`);
      } finally {
        setBusyId(null);
      }
    },
    [reloadOffline, setActionError],
  );
  const offlineIds = useMemo(() => new Set(offline.map((track) => String(track.id))), [offline]);
  return { offline, offlineIds, offlineError, offlineReady, busyId, reloadOffline, toggleOffline };
}
