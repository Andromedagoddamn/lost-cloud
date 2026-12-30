import React, { useCallback, useLayoutEffect, useRef } from 'react';
import AnimatedNumber from './AnimatedNumber';
import { Music2, Download, AlertCircle } from 'lucide-react';
import SortMenu from './SortMenu';
import LibraryToolbar from './LibraryToolbar';
import Recommendations from './Recommendations';
import HistoryView from './HistoryView';
import TrackList from './TrackList';
import { dateTime } from '../lib/format';

export default function LibraryView({
  library,
  offlineLibrary,
  player,
  view,
  setView,
  query,
  setQuery,
  searchMode,
  setSearchMode,
  search,
  libraryIds,
  savingId,
  onSaveToLibrary,
  sort,
  setSort,
  visibleTracks,
  jumpRequest,
  actionError,
  onSync,
  onOpenStatistics,
  onOpenEqualizer,
  onOpenSettings,
}) {
  const {
    status,
    serverError,
    total,
    loading,
    history,
    historyLoading,
    downloadingId,
    recentlyDownloaded,
  } = library;
  const { offline, offlineIds, offlineError, offlineReady, busyId, toggleOffline } = offlineLibrary;
  const {
    current,
    playAt,
    playing,
    clock,
    eqEnabled,
    audio,
    audioAnalysis,
    togglePlay,
    startTrack,
  } = player;
  const currentId = current?.id;
  const searchTracks = search.tracks;
  const playSearchAt = useCallback(
    (index) => {
      if (String(currentId) === String(searchTracks[index]?.id)) togglePlay();
      else startTrack(searchTracks, index);
    },
    [currentId, searchTracks, togglePlay, startTrack],
  );
  const isHistory = view === 'history';
  const isOffline = view === 'offline';
  const isSearch = searchMode === 'soundcloud';
  const pageContent = useRef(null);
  const previousView = useRef(view);
  useLayoutEffect(() => {
    const previous = previousView.current;
    previousView.current = view;
    if (previous === view || !pageContent.current) return;
    if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
    const order = { library: 0, offline: 1, history: 2 };
    const direction = Math.sign((order[view] ?? 0) - (order[previous] ?? 0));
    const animation = pageContent.current.animate(
      [
        {
          opacity: 0,
          transform: `translate3d(${direction * 16}px, 10px, 0) scale(0.99)`,
        },
        { opacity: 1, transform: 'translate3d(0, 0, 0) scale(1)' },
      ],
      { duration: 420, easing: 'cubic-bezier(0.22, 1, 0.36, 1)' },
    );
    return () => animation.cancel();
  }, [view]);
  return (
    <main className="main">
      <LibraryToolbar
        query={query}
        setQuery={setQuery}
        searchMode={searchMode}
        onSearchSubmit={search.submit}
        setSearchMode={(mode) => {
          setView('library');
          setSearchMode(mode);
        }}
        status={status}
        serverError={serverError}
        current={current}
        eqEnabled={eqEnabled}
        onSync={onSync}
        onOpenStatistics={onOpenStatistics}
        onOpenEqualizer={onOpenEqualizer}
        onOpenSettings={onOpenSettings}
      />
      <nav className="mobile-nav" aria-label="Разделы библиотеки" data-active={view}>
        <button className={view === 'library' ? 'active' : ''} onClick={() => setView('library')}>
          Likes
        </button>
        <button className={isOffline ? 'active' : ''} onClick={() => setView('offline')}>
          На устройстве
        </button>
        <button className={isHistory ? 'active' : ''} onClick={() => setView('history')}>
          История
        </button>
      </nav>
      <section
        className={`${isHistory ? 'heading history-heading' : isOffline ? 'heading' : 'heading likes-heading'}`}
      >
        <div>
          <p>
            {isSearch ? (
              'Поиск по всему SoundCloud'
            ) : isHistory ? (
              'Твои синхронизации'
            ) : isOffline ? (
              <>
                <AnimatedNumber value={offline.length} /> сохранено на этом устройстве
              </>
            ) : (
              <>
                <span
                  className={(status?.total_tracks ?? total) === 666 ? 'easter-count' : undefined}
                >
                  <AnimatedNumber value={status?.total_tracks ?? total} /> треков
                </span>{' '}
                ·{' '}
                {status?.sync_running
                  ? 'Синхронизация…'
                  : status?.last_sync
                    ? `Синхр. ${dateTime(status.last_sync)}`
                    : 'Без синхронизации'}
              </>
            )}
          </p>
        </div>
        {!isHistory && !isSearch && (
          <div className="toolbar heading-sort">
            <div className="filter-actions">
              <SortMenu value={sort} onChange={setSort} />
            </div>
          </div>
        )}
      </section>
      <div className="library-page" ref={pageContent}>
        {(serverError || actionError || (isOffline && offlineError) || status?.error) && (
          <div className="alerts" role="status">
            {[serverError, actionError, isOffline ? offlineError : '', status?.error]
              .filter(Boolean)
              .map((message, i) => (
                <p key={i}>
                  <AlertCircle size={15} />
                  {message}
                </p>
              ))}
          </div>
        )}
        {view === 'library' && !isSearch && !query.trim() && (
          <>
            {status?.soundcloud_auth === 'expired' && (
              <button className="secondary sc-expired" onClick={onOpenSettings}>
                Сессия SoundCloud истекла · Войти снова
              </button>
            )}
            {status?.soundcloud_auth && (
              <Recommendations
                key={status.soundcloud_username}
                connected={status.soundcloud_auth === 'connected'}
                libraryIds={libraryIds}
                onPlay={player.startTrack}
              />
            )}
          </>
        )}
        {isSearch ? (
          <div className="soundcloud-results">
            {search.error && !search.tracks.length ? (
              <div className="empty compact" role="alert">
                <h3>Не удалось найти треки</h3>
                <p>{search.error}</p>
                <button className="secondary" onClick={search.loadMore}>
                  Повторить
                </button>
              </div>
            ) : search.tracks.length ? (
              <>
                <TrackList
                  tracks={search.tracks}
                  libraryIds={libraryIds}
                  savingId={savingId}
                  onSaveToLibrary={onSaveToLibrary}
                  offlineIds={offlineIds}
                  offlineReady={offlineReady}
                  busyId={busyId}
                  currentId={current?.id}
                  downloadingId={null}
                  recentlyDownloaded={recentlyDownloaded}
                  playing={playing}
                  clock={clock}
                  audio={audio}
                  audioAnalysis={audioAnalysis}
                  onPlay={playSearchAt}
                  onDownload={toggleOffline}
                  onScrollNearEnd={search.loadMore}
                />
                {search.error && (
                  <div className="search-message" role="alert">
                    {search.error} <button onClick={search.loadMore}>Повторить</button>
                  </div>
                )}
                {search.nextOffset !== null && !search.loading && !search.error && (
                  <button className="search-more" onClick={search.loadMore}>
                    Показать ещё
                  </button>
                )}
              </>
            ) : search.loading ? (
              <div className="empty compact" role="status">
                Ищем в SoundCloud…
              </div>
            ) : query.trim() ? (
              <div className="empty compact">
                <h3>Ничего не найдено</h3>
                <p>Попробуй другой запрос.</p>
              </div>
            ) : (
              <div className="empty compact">
                <h3>Поиск по SoundCloud</h3>
                <p>Введи название трека или имя исполнителя.</p>
              </div>
            )}
            {search.loading && search.tracks.length > 0 && (
              <div className="search-message" role="status">
                Загружаем ещё треки…
              </div>
            )}
          </div>
        ) : isHistory ? (
          <HistoryView history={history} loading={historyLoading} />
        ) : (
          <>
            {view === 'library' &&
            !total &&
            !libraryIds.size &&
            !status?.profile_url &&
            !serverError &&
            !loading ? (
              <div className="empty">
                <div className="empty-icon">
                  <Music2 size={23} />
                </div>
                <h3>Здесь будет твоя музыка</h3>
                <p>Подключи профиль SoundCloud и запусти первую синхронизацию Likes.</p>
                <button className="primary" onClick={onOpenSettings}>
                  Подключить профиль
                </button>
              </div>
            ) : loading && !isOffline ? (
              <div className="empty compact">Загружаем коллекцию…</div>
            ) : visibleTracks.length ? (
              <TrackList
                tracks={visibleTracks}
                offlineIds={offlineIds}
                offlineReady={offlineReady}
                busyId={busyId}
                currentId={current?.id}
                downloadingId={status?.sync_running ? downloadingId : null}
                recentlyDownloaded={recentlyDownloaded}
                jumpRequest={jumpRequest}
                playing={playing}
                clock={clock}
                audio={audio}
                audioAnalysis={audioAnalysis}
                onPlay={playAt}
                onDownload={toggleOffline}
              />
            ) : (
              <div className="empty compact">
                <div className="empty-icon">
                  {isOffline ? <Download size={22} /> : <Music2 size={22} />}
                </div>
                <h3>
                  {query
                    ? 'Ничего не найдено'
                    : isOffline
                      ? 'Здесь пока пусто'
                      : 'Коллекция пока пуста'}
                </h3>
                <p>
                  {query
                    ? 'Попробуй изменить поиск или фильтры.'
                    : isOffline
                      ? 'Сохрани треки из коллекции, чтобы слушать их без сервера.'
                      : serverError
                        ? 'Проверь соединение с Honor или открой треки на устройстве.'
                        : 'Запусти синхронизацию, чтобы загрузить свои Likes.'}
                </p>
              </div>
            )}
          </>
        )}
      </div>
    </main>
  );
}
