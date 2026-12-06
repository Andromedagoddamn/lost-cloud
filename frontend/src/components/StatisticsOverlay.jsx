import React, { useEffect, useId, useRef, useState } from 'react';
import { X } from 'lucide-react';
import LibraryActivity from './LibraryActivity';
import ListeningActivity from './ListeningActivity';
import '../styles/statistics.css';

export default function StatisticsOverlay({ tracks, player, closing, onClose, loading = false }) {
  const [view, setView] = useState('listening');
  const dialog = useRef(null);
  const titleId = useId();
  useEffect(() => {
    const node = dialog.current;
    node.showModal();
    return () => node.close();
  }, []);
  return (
    <dialog
      className="lc-stats"
      data-closing={closing || undefined}
      ref={dialog}
      tabIndex={-1}
      aria-labelledby={titleId}
      onCancel={(e) => {
        e.preventDefault();
        onClose();
      }}
      onClick={(e) => {
        if (e.target === dialog.current) onClose();
      }}
    >
      <div className="lc-stats-panel" inert={closing ? '' : undefined}>
        <header className="lc-stats-bar">
          <h2 id={titleId}>Статистика</h2>

          <button onClick={onClose} aria-label="Закрыть статистику">
            <X size={18} />
          </button>
        </header>
        <div className="lc-stats-body">
          <div
            className="lc-stats-views"
            style={{ '--segment-index': view === 'listening' ? 0 : 1 }}
            role="group"
            aria-label="Раздел статистики"
          >
            <button
              type="button"
              aria-pressed={view === 'listening'}
              onClick={() => setView('listening')}
            >
              Прослушивания
            </button>
            <button
              type="button"
              aria-pressed={view === 'library'}
              onClick={() => setView('library')}
            >
              Добавления
            </button>
          </div>
          <div hidden={view !== 'listening'}>
            <ListeningActivity tracks={tracks} player={player} visible={view === 'listening'} />
          </div>
          {view === 'library' &&
            (loading ? (
              <p role="status">Загрузка коллекции…</p>
            ) : (
              <LibraryActivity tracks={tracks} />
            ))}
        </div>
      </div>
    </dialog>
  );
}
