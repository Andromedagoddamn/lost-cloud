import React from 'react';
import { Search, X, ChartNoAxesColumnIncreasing, RefreshCw, Settings } from 'lucide-react';
import { EqualizerIcon } from '../Equalizer';
import Karaoke from './Karaoke';

export default function LibraryToolbar({
  query,
  setQuery,
  status,
  serverError,
  current,
  eqEnabled,
  onSync,
  onOpenStatistics,
  onOpenEqualizer,
  onOpenSettings,
}) {
  return (
    <header className="topbar">
      <div className={query ? 'search has-query' : 'search'}>
        <span className="search-icon" aria-hidden="true">
          <Search size={17} />
        </span>
        <input
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          placeholder="Найти в своей музыке"
          aria-label="Поиск музыки"
        />
        {query && (
          <button
            className="search-clear"
            type="button"
            aria-label="Очистить поиск"
            onClick={() => setQuery('')}
          >
            <X size={17} />
          </button>
        )}
      </div>
      <button
        className="icon-button"
        type="button"
        onClick={onOpenStatistics}
        aria-label="Статистика"
      >
        <ChartNoAxesColumnIncreasing size={18} />
      </button>
      <Karaoke disabled={!current} />
      <button
        className="secondary sync"
        type="button"
        aria-label={status?.sync_running ? 'Синхронизация' : 'Синхронизировать'}
        onClick={onSync}
        disabled={!!serverError || !status?.connected || status?.sync_running}
      >
        <RefreshCw size={15} className={status?.sync_running ? 'spin' : ''} />
        {status?.sync_running ? 'Синхронизация…' : 'Синхронизировать'}
      </button>
      <button
        className={`mobile-settings icon-button ${eqEnabled ? 'eq-enabled' : ''}`}
        onClick={onOpenEqualizer}
        aria-label="Эквалайзер"
      >
        <EqualizerIcon size={18} />
      </button>
      <button
        className="mobile-settings icon-button"
        onClick={onOpenSettings}
        aria-label="Настройки"
      >
        <Settings size={18} />
      </button>
    </header>
  );
}
