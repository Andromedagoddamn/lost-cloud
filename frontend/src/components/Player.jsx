import React from 'react';
import { Pause, Play } from 'lucide-react';
import Artwork from './Artwork';
import PlayerTitle from '../PlayerTitle';
import { formatTime } from '../lib/format';

export default function Player({
  player,
  carouselState,
  offlineIds,
  hasTracks,
  onReveal,
  onOpenArtist,
}) {
  const { current, playing, elapsed, duration, audio, setElapsed, togglePlay } = player;
  const {
    carousel,
    gesture,
    suppressSwipeClick,
    swipeOffset,
    setSwipeOffset,
    swipeDirection,
    swipePreview,
    setSwipePreview,
    swipeSettling,
    playerTrack,
    displayQueue,
    displayIndex,
    onPlayerTouchStart,
    onPlayerTouchMove,
    onPlayerTouchEnd,
  } = carouselState;
  return (
    <footer
      ref={carousel}
      className={`player ${swipePreview ? 'is-swiping' : ''} ${swipeSettling ? 'swipe-settling' : ''}`}
      style={{ '--swipe-offset': `${swipeOffset}px`, '--swipe-entry': `${swipeDirection * 28}px` }}
      onTouchStart={onPlayerTouchStart}
      onTouchMove={onPlayerTouchMove}
      onTouchEnd={onPlayerTouchEnd}
      onTouchCancel={() => {
        gesture.current = null;
        setSwipePreview(null);
        setSwipeOffset(0);
      }}
      onClickCapture={(e) => {
        if (suppressSwipeClick.current) {
          e.preventDefault();
          e.stopPropagation();
        }
      }}
    >
      {[
        <div key={playerTrack?.id || 'empty'} className="player-card player-card-current">
          <div className="now-playing">
            <button
              className="player-art-button"
              disabled={!current}
              aria-label="Показать текущий трек в Likes"
              title="Показать в Likes"
              onClick={onReveal}
            >
              <Artwork track={playerTrack} />
            </button>
            <div className="now-text">
              <PlayerTitle title={playerTrack?.title || 'Ничего не играет'} playing={playing} />
              {playerTrack?.artist ? (
                <button className="player-artist" onClick={() => onOpenArtist(playerTrack)}>
                  {playerTrack.artist}
                </button>
              ) : (
                <small>Выбери трек из коллекции</small>
              )}
            </div>
          </div>
          <div className="transport">
            <div className="transport-buttons">
              <button
                className="play-toggle"
                onClick={togglePlay}
                disabled={!current && !hasTracks}
                aria-label={playing ? 'Пауза' : 'Воспроизвести'}
              >
                {playing ? (
                  <Pause size={20} fill="currentColor" />
                ) : (
                  <Play size={20} fill="currentColor" />
                )}
              </button>
            </div>
            <div className="timeline">
              <small>{formatTime(elapsed)}</small>
              <input
                type="range"
                min="0"
                max={duration || 0}
                step="0.1"
                value={Math.min(elapsed, duration || 0)}
                aria-label="Позиция воспроизведения"
                style={{
                  '--progress': `${duration > 0 ? Math.min(100, Math.max(0, (elapsed / duration) * 100)) : 0}%`,
                }}
                onChange={(e) => {
                  if (audio.current) audio.current.currentTime = Number(e.target.value);
                  setElapsed(Number(e.target.value));
                }}
              />
              <small>{formatTime(duration)}</small>
            </div>
          </div>
          <div className="output">
            <span>{current && offlineIds.has(String(current.id)) ? '✓ На устройстве' : ''}</span>
          </div>
        </div>,
        ...[-1, 1].map((direction) => {
          const neighbor = displayQueue[displayIndex + direction];
          return (
            <div
              key={neighbor?.id || `empty-${direction}`}
              className={`player-card player-card-neighbor ${swipePreview?.direction === direction ? 'swipe-preview' : ''}`}
              style={{ left: `calc(${direction * 100}% + ${direction * 10}px)` }}
              aria-hidden="true"
            >
              <div className="neighbor-song">
                <Artwork track={neighbor} />
                <div className="now-text">
                  <PlayerTitle title={neighbor?.title || 'Больше треков нет'} />
                  <small>{neighbor?.artist || ''}</small>
                </div>
              </div>
              <div className="transport">
                <div className="play-toggle neighbor-play">
                  {playing ? (
                    <Pause size={20} fill="currentColor" />
                  ) : (
                    <Play size={20} fill="currentColor" />
                  )}
                </div>
              </div>
              <div className="neighbor-progress" />
            </div>
          );
        }),
      ]}
    </footer>
  );
}
