import React, { useEffect, useRef, useState, useSyncExternalStore } from 'react';
import { useVirtualizer } from '@tanstack/react-virtual';
import AnimatedNumber from './AnimatedNumber';
import { RefreshCw, Check, Download, Plus } from 'lucide-react';
import Artwork from './Artwork';
import CloudscapeVisualizer from './CloudscapeVisualizer';
import { formatTime } from '../lib/format';
import { availabilityLabels } from '../lib/availability';

const ActiveTrackElapsed = React.memo(function ActiveTrackElapsed({ clock }) {
  const seconds = useSyncExternalStore(clock.subscribeSecond, clock.getElapsedSecond);
  return (
    <>
      <AnimatedNumber value={Math.floor(seconds / 60)} />:
      <AnimatedNumber
        value={seconds % 60}
        format={{ minimumIntegerDigits: 2, useGrouping: false }}
      />
    </>
  );
});

const TrackList = React.memo(function TrackList({
  tracks,
  offlineIds,
  offlineReady,
  busyId,
  currentId,
  downloadingId,
  recentlyDownloaded,
  jumpRequest,
  playing,
  clock,
  audio,
  audioAnalysis,
  onPlay,
  onDownload,
  onScrollNearEnd,
  libraryIds,
  savingId,
  onSaveToLibrary,
}) {
  const parent = useRef(null);
  const virtualizer = useVirtualizer({
    count: tracks.length,
    getScrollElement: () => parent.current,
    estimateSize: () => 70,
    overscan: 12,
  });
  const [highlight, setHighlight] = useState(null);
  const handledJump = useRef(null);
  const jumpIndex = jumpRequest
    ? tracks.findIndex((track) => String(track.id) === jumpRequest.id)
    : -1;
  useEffect(() => {
    if (!jumpRequest || handledJump.current === jumpRequest) return;
    const index = jumpIndex;
    const element = parent.current;
    if (index < 0 || !element) return;
    handledJump.current = jumpRequest;
    setHighlight(null);
    const from = element.scrollTop;
    const target = Math.max(
      0,
      Math.min(
        element.scrollHeight - element.clientHeight,
        index * 70 - element.clientHeight / 2 + 35,
      ),
    );
    const reduced = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    const distance = target - from;
    const visible = index * 70 >= from + 16 && (index + 1) * 70 <= from + element.clientHeight - 16;
    const travel = visible
      ? 0
      : Math.sign(distance) * Math.min(Math.abs(distance), element.clientHeight * 1.4);
    const landing = visible ? from : target;
    const duration = reduced || !travel ? 0 : Math.min(490, 190 + Math.abs(travel) * 0.38);
    let frame = 0;
    let timer;
    let start;
    const stop = () => {
      if (frame) cancelAnimationFrame(frame);
      frame = 0;
    };
    const step = (now) => {
      if (start === undefined) start = now;
      const t = duration ? Math.min(1, (now - start) / duration) : 1;
      element.scrollTop = landing - travel * (1 - t * t * (3 - 2 * t));
      if (t < 1) frame = requestAnimationFrame(step);
      else {
        frame = 0;
        setHighlight(jumpRequest.id);
        timer = setTimeout(() => setHighlight(null), 720);
      }
    };
    element.addEventListener('wheel', stop, { passive: true });
    element.addEventListener('pointerdown', stop);
    element.addEventListener('touchstart', stop, { passive: true });
    frame = requestAnimationFrame(step);
    return () => {
      stop();
      clearTimeout(timer);
      element.removeEventListener('wheel', stop);
      element.removeEventListener('pointerdown', stop);
      element.removeEventListener('touchstart', stop);
    };
  }, [jumpRequest, jumpIndex]);
  return (
    <div
      className="track-scroll"
      ref={parent}
      role="list"
      aria-label="Треки"
      onScroll={(event) => {
        const element = event.currentTarget;
        if (element.scrollHeight - element.scrollTop - element.clientHeight < 400)
          onScrollNearEnd?.();
      }}
    >
      <div style={{ height: virtualizer.getTotalSize(), position: 'relative' }}>
        {virtualizer.getVirtualItems().map((item) => {
          const track = tracks[item.index];
          const local = offlineIds.has(String(track.id));
          const inLibrary = libraryIds?.has(String(track.id));
          const active = String(currentId) === String(track.id);
          const availability = availabilityLabels[track.availability];
          const availabilityText = availability
            ? `${availability[0]}${track.availabilitySnapshot ? ' при сохранении' : ''}`
            : '';
          return (
            <div
              key={track.id}
              className={`track-row ${active ? 'current' : ''} ${highlight === String(track.id) ? 'jump-highlight' : ''}`}
              style={{
                position: 'absolute',
                top: 0,
                left: 0,
                width: '100%',
                height: item.size,
                transform: `translateY(${item.start}px)`,
              }}
              role="listitem"
            >
              {active && (
                <div className="track-cloudscape" aria-hidden="true">
                  <CloudscapeVisualizer
                    track={track}
                    playing={playing}
                    audio={audio}
                    audioAnalysis={audioAnalysis}
                  />
                  <span className="track-cloudscape-scrim" />
                </div>
              )}
              <button
                className="track-main"
                onClick={() => onPlay(item.index)}
                aria-label={`${active && playing ? 'Пауза' : 'Слушать'}: ${track.title}${availabilityText ? `. ${availabilityText}` : ''}`}
              >
                <span
                  className={item.index === 665 ? 'track-number infernal-number' : 'track-number'}
                >
                  {String(item.index + 1).padStart(2, '0')}
                </span>
                <Artwork track={track} />
                <span className="track-text">
                  <strong>{track.title || 'Без названия'}</strong>
                  <small className="track-meta">
                    <span className="artist">{track.artist || 'Неизвестный исполнитель'}</span>
                    {availability && (
                      <span
                        className={`availability availability-${track.availability}`}
                        title={`${availability[1]}${track.availabilitySnapshot ? ' Данные на момент сохранения на устройстве.' : ''}`}
                      >
                        {' '}
                        · {availabilityText}
                      </span>
                    )}
                  </small>
                </span>
              </button>
              <span className="duration">
                {active ? <ActiveTrackElapsed clock={clock} /> : formatTime(track.duration)}
              </span>
              {onSaveToLibrary && (
                <button
                  className="icon-button"
                  disabled={savingId !== null || inLibrary}
                  onClick={() => onSaveToLibrary(track)}
                  aria-label={
                    inLibrary
                      ? `${track.title} уже в библиотеке LostCloud`
                      : `Добавить ${track.title} в библиотеку LostCloud`
                  }
                  title={inLibrary ? 'В библиотеке LostCloud' : 'Добавить в библиотеку LostCloud'}
                >
                  {savingId === String(track.id) ? (
                    <RefreshCw className="spin" size={16} />
                  ) : inLibrary ? (
                    <Check size={16} />
                  ) : (
                    <Plus size={18} />
                  )}
                </button>
              )}
              {(!onSaveToLibrary || track.downloaded || local) && (
                <button
                  className="icon-button download"
                  disabled={!offlineReady || busyId !== null || (!track.downloaded && !local)}
                  onClick={() => onDownload(track, local)}
                  aria-label={
                    String(track.id) === downloadingId && !track.downloaded
                      ? `${track.title} скачивается на Honor`
                      : local
                        ? `Удалить ${track.title} с устройства`
                        : track.downloaded
                          ? `${track.title} скачан на Honor. Сохранить на это устройство`
                          : `${track.title} ещё не скачан на Honor`
                  }
                  title={
                    String(track.id) === downloadingId && !track.downloaded
                      ? 'Скачивается на Honor'
                      : local
                        ? 'Сохранён на устройстве · нажми, чтобы удалить локальную копию'
                        : track.downloaded
                          ? 'Скачан на Honor · нажми, чтобы сохранить на устройство'
                          : 'Ещё не скачан на Honor'
                  }
                >
                  {String(busyId) === String(track.id) ? (
                    <RefreshCw className="spin" size={16} />
                  ) : local ? (
                    <Check size={16} />
                  ) : track.downloaded ? (
                    <span
                      className={`server-downloaded-dot ${recentlyDownloaded.has(String(track.id)) ? 'just-downloaded' : ''}`}
                      aria-hidden="true"
                    />
                  ) : String(track.id) === downloadingId ? (
                    <span className="downloading-arrow" aria-hidden="true" />
                  ) : (
                    <Download size={16} />
                  )}
                </button>
              )}
            </div>
          );
        })}
      </div>
    </div>
  );
});

export default TrackList;
