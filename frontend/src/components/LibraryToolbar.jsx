import React, { useLayoutEffect, useRef } from 'react';
import { Search, X, ChartNoAxesColumnIncreasing, RefreshCw, Settings, Globe2 } from 'lucide-react';
import { EqualizerIcon } from '../Equalizer';
import Karaoke from './Karaoke';

const swipeThreshold = 76;
const rows = [-2, -1, 0, 1, 2];
const translatePage = (page) => `translateY(${(-100 * page) / rows.length}%)`;

function requiredTravel(startY, dy) {
  // Leave room to release before hitting a screen edge, especially above the toolbar.
  const room = dy < 0 ? startY : window.innerHeight - startY;
  return Math.max(16, Math.min(swipeThreshold, room * 0.85));
}

function visiblePage(track) {
  return (
    -new DOMMatrixReadOnly(getComputedStyle(track).transform).m42 / track.parentElement.clientHeight
  );
}

export default function LibraryToolbar({
  query,
  setQuery,
  searchMode,
  setSearchMode,
  status,
  serverError,
  current,
  eqEnabled,
  onSync,
  onSearchSubmit,
  onOpenStatistics,
  onOpenEqualizer,
  onOpenSettings,
}) {
  const gesture = useRef(null);
  const release = useRef(null);
  const trackRef = useRef(null);
  const animation = useRef(null);
  const soundcloud = searchMode === 'soundcloud';
  function settle(distance, velocity = 0) {
    const track = trackRef.current;
    animation.current?.cancel();
    track.style.transform = translatePage(0);
    if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;

    // Critically damped spring, starting at the finger's release velocity (pages/second).
    const decay = 13;
    const frames = Array.from({ length: 43 }, (_, i) => {
      const t = i / 60;
      const remaining = (distance + (velocity + decay * distance) * t) * Math.exp(-decay * t);
      return { transform: translatePage(i === 42 ? 0 : remaining) };
    });
    animation.current = track.animate(frames, { duration: 700, easing: 'linear' });
  }

  // Recenter the five visual rows before painting the newly selected mode.
  useLayoutEffect(() => {
    const motion = release.current;
    release.current = null;
    if (motion) settle(motion.distance, motion.velocity);
    else trackRef.current.style.transform = translatePage(0);
    return () => animation.current?.cancel();
  }, [searchMode]);

  function switchMode(direction, velocity = 0) {
    const distance = visiblePage(trackRef.current) - direction;
    release.current = { distance: Math.max(-2, Math.min(2, distance)), velocity };
    setSearchMode(soundcloud ? 'library' : 'soundcloud');
  }

  function startDrag(event) {
    if (!event.isPrimary || event.button !== 0 || event.target.closest('button')) return;
    gesture.current = {
      id: event.pointerId,
      x: event.clientX,
      y: event.clientY,
      time: event.timeStamp,
      lastY: event.clientY,
      velocity: 0,
      dragging: false,
    };
  }

  function moveDrag(event) {
    const drag = gesture.current;
    if (drag?.id !== event.pointerId) return;
    const dy = event.clientY - drag.y;
    if (!drag.dragging) {
      const dx = event.clientX - drag.x;
      if (Math.abs(dx) > 6 && Math.abs(dx) > Math.abs(dy)) {
        gesture.current = null;
        return;
      }
      if (Math.abs(dy) < 6) return;
      drag.origin = visiblePage(trackRef.current);
      animation.current?.cancel();
      drag.dragging = true;
      event.currentTarget.setPointerCapture(event.pointerId);
    }
    // At the switching distance the next row is about two thirds into view.
    const pageTravel = requiredTravel(drag.y, dy) * 1.5;
    const dt = Math.max(1, event.timeStamp - drag.time);
    const speed = (1000 * (drag.lastY - event.clientY)) / (dt * pageTravel);
    drag.velocity += (Math.max(-3, Math.min(3, speed)) - drag.velocity) * (1 - Math.exp(-dt / 25));
    drag.time = event.timeStamp;
    drag.lastY = event.clientY;
    const offset = Math.max(-1, Math.min(1, drag.origin - dy / pageTravel));
    trackRef.current.style.transform = translatePage(offset);
  }

  function finishDrag(event) {
    const drag = gesture.current;
    if (drag?.id !== event.pointerId) return;
    gesture.current = null;
    if (!drag.dragging) return;
    const dy = event.clientY - drag.y;
    const velocity = drag.velocity * Math.exp(-(event.timeStamp - drag.time) / 55);
    if (event.type === 'pointerup' && Math.abs(dy) >= requiredTravel(drag.y, dy)) {
      switchMode(-Math.sign(dy), velocity);
    } else {
      settle(visiblePage(trackRef.current), event.type === 'pointerup' ? velocity : 0);
    }
  }

  return (
    <header className="topbar">
      <div
        className="search"
        onPointerDown={startDrag}
        onPointerMove={moveDrag}
        onPointerUp={finishDrag}
        onPointerCancel={finishDrag}
        onLostPointerCapture={(event) => {
          if (event.target === event.currentTarget) finishDrag(event);
        }}
      >
        <div className="search-pages" ref={trackRef} aria-hidden="true">
          {rows.map((index) => {
            const cloud = index % 2 === 0 ? soundcloud : !soundcloud;
            return (
              <div key={index} className="search-page">
                {cloud ? <Globe2 size={17} /> : <Search size={17} />}
                {!query && <span>{cloud ? 'В SoundCloud' : 'В библиотеке'}</span>}
              </div>
            );
          })}
        </div>
        <input
          value={query}
          onChange={(event) => setQuery(event.target.value)}
          onKeyDown={(event) => {
            if (event.key === 'Enter' && soundcloud && !event.nativeEvent.isComposing) {
              onSearchSubmit();
            }
            if (event.key === 'ArrowUp' || event.key === 'ArrowDown') {
              event.preventDefault();
              switchMode(event.key === 'ArrowUp' ? 1 : -1);
            }
          }}
          title="Свайп вверх или вниз переключает поиск. Можно использовать стрелки ↑ и ↓."
          aria-label={soundcloud ? 'Поиск в SoundCloud' : 'Поиск музыки'}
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
