import React from 'react';
import AnimatedNumber from './AnimatedNumber';
import { Heart, Download, History, Settings } from 'lucide-react';
import { EqualizerIcon } from '../Equalizer';
import Brand from './Brand';

export default function Sidebar({
  view,
  setView,
  status,
  serverError,
  offlineCount,
  eqEnabled,
  onOpenEqualizer,
  onOpenSettings,
}) {
  const isOffline = view === 'offline';
  const isHistory = view === 'history';
  return (
    <aside
      className="sidebar"
      onPointerDown={(event) => {
        if (event.pointerType === 'mouse') event.currentTarget.dataset.pointerFocus = 'true';
      }}
      onPointerLeave={(event) => {
        if (event.currentTarget.dataset.pointerFocus === 'true') {
          const focused = document.activeElement;
          if (focused instanceof HTMLElement && event.currentTarget.contains(focused))
            focused.blur();
          delete event.currentTarget.dataset.pointerFocus;
        }
      }}
      onKeyDown={(event) => {
        if (event.key === 'Tab') delete event.currentTarget.dataset.pointerFocus;
      }}
    >
      <Brand />
      <nav aria-label="Разделы библиотеки">
        <button className={view === 'library' ? 'active' : ''} onClick={() => setView('library')}>
          <Heart size={16} />
          <span>Все Likes</span>
          <em>
            {status?.total_tracks == null ? '—' : <AnimatedNumber value={status.total_tracks} />}
          </em>
        </button>
        <button className={isOffline ? 'active' : ''} onClick={() => setView('offline')}>
          <Download size={16} />
          <span>На устройстве</span>
          <em>
            <AnimatedNumber value={offlineCount} />
          </em>
        </button>
        <button className={isHistory ? 'active' : ''} onClick={() => setView('history')}>
          <History size={16} />
          <span>История синхронизаций</span>
        </button>
      </nav>
      <div className="sidebar-bottom">
        <button
          className={`settings-link eq-menu-button ${eqEnabled ? 'eq-enabled' : ''}`}
          aria-label="Эквалайзер"
          onClick={onOpenEqualizer}
        >
          <EqualizerIcon />
          <span>Эквалайзер</span>
        </button>
        <button className="settings-link" aria-label="Настройки" onClick={onOpenSettings}>
          <Settings size={16} />
          <span>Настройки</span>
        </button>
        <div className="server">
          <span className={serverError ? 'dot disconnected' : 'dot'} />
          <span className="server-label">
            Сервер · {serverError ? 'нет связи' : status ? 'в сети' : 'проверяем'}
            <small>Локальный сервер</small>
          </span>
        </div>
      </div>
    </aside>
  );
}
