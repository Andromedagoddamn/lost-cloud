import React, { useLayoutEffect, useRef } from 'react';
import AnimatedNumber from './AnimatedNumber';
import { Music2, Download, AlertCircle } from 'lucide-react';
import SortMenu from './SortMenu';
import LibraryToolbar from './LibraryToolbar';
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
  const { current, playAt, playing, elapsed, eqEnabled, audio, audioAnalysis } = player;
  const isHistory = view === 'history';
  const isOffline = view === 'offline';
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
            {isHistory ? (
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
        {!isHistory && (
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
        {isHistory ? (
          <HistoryView history={history} loading={historyLoading} />
        ) : (
          <>
            {view === 'library' && !status?.profile_url && !serverError && !loading ? (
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
                elapsed={elapsed}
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
                        ? 'Проверь соединение с сервера или открой треки на устройстве.'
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
