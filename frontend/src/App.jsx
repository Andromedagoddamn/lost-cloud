import React, { Suspense, lazy, useCallback, useDeferredValue, useMemo, useState } from 'react';
import { removeTrackOffline } from './offline';
import Equalizer from './Equalizer';
import { sortOptions } from './components/SortMenu';
import Sidebar from './components/Sidebar';
import LibraryView from './components/LibraryView';
import DeleteTrackDialog from './components/DeleteTrackDialog';
import Player from './components/Player';
import { api } from './lib/api';
import { readPreferences } from './lib/preferences';
import { useModalPresence } from './hooks/useModalPresence';
import { useViewportGestures } from './hooks/useViewportGestures';
import { useVisibleTracks } from './hooks/useVisibleTracks';
import { useTrackSearch } from './hooks/useTrackSearch';
import { useLibraryData } from './hooks/useLibraryData';
import { useOfflineLibrary } from './hooks/useOfflineLibrary';
import { usePlayer } from './hooks/usePlayer';
import { usePlayerCarousel } from './hooks/usePlayerCarousel';
import { PLAYER_PREFERENCES, usePlayerPreferences } from './hooks/usePlayerPreferences';

const ArtistView = lazy(() => import('./components/ArtistView'));
const SettingsDialog = lazy(() => import('./components/SettingsDialog'));
const StatisticsOverlay = lazy(() => import('./components/StatisticsOverlay'));

export default function App() {
  useViewportGestures();
  const [eqOpen, setEqOpen] = useState(false);
  const saved = useState(() => readPreferences(PLAYER_PREFERENCES))[0];
  const [view, setView] = useState(
    ['library', 'offline', 'history'].includes(saved.view) ? saved.view : 'library',
  );
  const [query, setQuery] = useState(typeof saved.query === 'string' ? saved.query : '');
  const [searchMode, setSearchMode] = useState('library');
  const deferredQuery = useDeferredValue(query);
  const [jumpRequest, setJumpRequest] = useState(null);
  const [artistTrack, setArtistTrack] = useState(null);
  const [deleteCandidate, setDeleteCandidate] = useState(null);
  const [deleting, setDeleting] = useState(false);
  const [sort, setSort] = useState(
    sortOptions.some(([id]) => id === saved.sort) ? saved.sort : 'downloaded',
  );
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [statisticsOpen, setStatisticsOpen] = useState(false);
  const settingsDialog = useModalPresence(settingsOpen);
  const equalizerDialog = useModalPresence(eqOpen);
  const statisticsDialog = useModalPresence(statisticsOpen);
  const deleteDialog = useModalPresence(deleteCandidate);
  const [actionError, setActionError] = useState('');
  const library = useLibraryData(view, deferredQuery, setActionError);
  const { status, serverError, tracks, setTracks, setRefresh, loadStatus } = library;
  const offlineLibrary = useOfflineLibrary(setActionError);
  const { offline, offlineIds, reloadOffline } = offlineLibrary;
  const visibleTracks = useVisibleTracks({
    tracks,
    offline,
    view,
    deferredQuery,
    offlineIds,
    sort,
  });
  const player = usePlayer(saved, visibleTracks, setActionError, setDeleteCandidate);
  const search = useTrackSearch(searchMode === 'soundcloud', query, player.updateQueue);
  const { audio, playback, current, eqEnabled, setEqEnabled, eqGains, setEqGains } = player;
  const carouselState = usePlayerCarousel(player);
  player.onEnded.current = carouselState.advanceAutomatically;
  usePlayerPreferences({ audio, playback, clock: player.clock, current, view, query, sort });
  const libraryIds = useMemo(() => new Set(tracks.map((track) => String(track.id))), [tracks]);
  const [savingId, setSavingId] = useState(null);
  const saveToLibrary = useCallback(
    async (track) => {
      const id = String(track.id);
      if (savingId !== null || libraryIds.has(id)) return;
      setSavingId(id);
      setActionError('');
      try {
        await api(`/api/library/tracks/${encodeURIComponent(id)}`, 'PUT');
        setTracks((items) =>
          items.some((item) => String(item.id) === id)
            ? items
            : [{ ...track, downloaded: true, added_at: new Date().toISOString() }, ...items],
        );
        setRefresh((n) => n + 1);
        loadStatus();
      } catch (err) {
        setActionError(err.message);
      } finally {
        setSavingId(null);
      }
    },
    [savingId, libraryIds, setTracks, setRefresh, loadStatus],
  );
  async function confirmDelete() {
    if (!deleteCandidate || deleting) return;
    setDeleting(true);
    const id = String(deleteCandidate.id);
    try {
      await api(`/api/tracks/${encodeURIComponent(id)}`, 'DELETE');
      setTracks((old) => old.filter((t) => String(t.id) !== id));
      player.removeFromQueue(id);
      if (offlineIds.has(id)) {
        try {
          await removeTrackOffline(id);
          await reloadOffline();
        } catch {}
      }
      setDeleteCandidate(null);
      setRefresh((n) => n + 1);
      loadStatus();
    } catch (err) {
      setActionError(err.message);
      setDeleteCandidate(null);
    } finally {
      setDeleting(false);
    }
  }
  async function sync() {
    setActionError('');
    try {
      await api('/api/sync', 'POST', {});
      setRefresh((n) => n + 1);
      await loadStatus();
    } catch (err) {
      setActionError(err.message);
    }
  }
  return (
    <div className="app-shell">
      <Sidebar
        view={view}
        setView={(nextView) => {
          setArtistTrack(null);
          setSearchMode('library');
          setView(nextView);
        }}
        status={status}
        serverError={serverError}
        offlineCount={offline.length}
        eqEnabled={eqEnabled}
        onOpenEqualizer={() => setEqOpen(true)}
        onOpenSettings={() => setSettingsOpen(true)}
      />
      {artistTrack ? (
        <Suspense fallback={null}>
          <ArtistView
            key={artistTrack.id}
            track={artistTrack}
            player={player}
            onBack={() => setArtistTrack(null)}
            onLibraryChanged={() => {
              setRefresh((n) => n + 1);
              loadStatus();
            }}
          />
        </Suspense>
      ) : (
        <LibraryView
          library={library}
          offlineLibrary={offlineLibrary}
          player={player}
          view={view}
          setView={(nextView) => {
            setSearchMode('library');
            setView(nextView);
          }}
          query={query}
          setQuery={setQuery}
          searchMode={searchMode}
          setSearchMode={setSearchMode}
          search={search}
          libraryIds={libraryIds}
          savingId={savingId}
          onSaveToLibrary={saveToLibrary}
          sort={sort}
          setSort={setSort}
          visibleTracks={visibleTracks}
          jumpRequest={deferredQuery ? null : jumpRequest}
          actionError={actionError}
          onSync={sync}
          onOpenStatistics={() => setStatisticsOpen(true)}
          onOpenEqualizer={() => setEqOpen(true)}
          onOpenSettings={() => setSettingsOpen(true)}
        />
      )}
      <Player
        player={player}
        carouselState={carouselState}
        offlineIds={offlineIds}
        hasTracks={visibleTracks.length > 0}
        onOpenArtist={setArtistTrack}
        onReveal={() => {
          if (!current) return;
          if (!tracks.some((track) => String(track.id) === String(current.id))) {
            setActionError('Трек не найден в коллекции Likes.');
            return;
          }
          setActionError('');
          setArtistTrack(null);
          setSearchMode('library');
          setQuery('');
          setView('library');
          setJumpRequest({ id: String(current.id), time: Date.now() });
        }}
      />
      <audio ref={audio} preload="metadata" />
      {statisticsDialog.value && (
        <Suspense fallback={null}>
          <StatisticsOverlay
            closing={statisticsDialog.closing}
            tracks={tracks}
            player={player}
            loading={library.loading}
            onClose={() => setStatisticsOpen(false)}
          />
        </Suspense>
      )}
      {deleteDialog.value && (
        <DeleteTrackDialog
          closing={deleteDialog.closing}
          track={deleteDialog.value}
          deleting={deleting}
          onCancel={() => setDeleteCandidate(null)}
          onConfirm={confirmDelete}
        />
      )}
      {equalizerDialog.value && (
        <Equalizer
          closing={equalizerDialog.closing}
          nativeEqualizer={player.nativeEqualizer}
          enabled={eqEnabled}
          setEnabled={setEqEnabled}
          gains={eqGains}
          setGains={setEqGains}
          close={() => setEqOpen(false)}
        />
      )}{' '}
      {settingsDialog.value && (
        <Suspense fallback={null}>
          <SettingsDialog
            closing={settingsDialog.closing}
            loadStatus={loadStatus}
            status={status}
            onClose={() => setSettingsOpen(false)}
            onSaved={() => {
              setSettingsOpen(false);
              loadStatus();
              setRefresh((n) => n + 1);
            }}
          />
        </Suspense>
      )}
    </div>
  );
}
