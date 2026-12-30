import React from 'react';
import { Pause, Play } from 'lucide-react';
import Artwork from './Artwork';
import PlayerTitle from '../PlayerTitle';
import PlayerTimeline from './PlayerTimeline';

export default function Player({
  player,
  carouselState,
  offlineIds,
  hasTracks,
  onReveal,
  onOpenArtist,
}) {
  const { current, playing, clock, seek, togglePlay } = player;
  const {
    carousel,
    suppressSwipeClick,
    swipeDirection,
    swipePreview,
    swipeSettling,
    playerTrack,
    displayQueue,
    displayIndex,
    onPlayerTouchStart,
    onPlayerTouchMove,
    onPlayerTouchEnd,
    onPlayerTouchCancel,
  } = carouselState;
  return (
    <footer
      ref={carousel}
      className={`player ${swipePreview ? 'is-swiping' : ''} ${swipeSettling ? 'swipe-settling' : ''}`}
      style={{ '--swipe-entry': `${swipeDirection * 28}px` }}
      onTouchStart={onPlayerTouchStart}
      onTouchMove={onPlayerTouchMove}
      onTouchEnd={onPlayerTouchEnd}
      onTouchCancel={onPlayerTouchCancel}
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
              <Artwork track={playerTrack} loading="eager" />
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
            <PlayerTimeline clock={clock} onSeek={seek} />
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
                <Artwork track={neighbor} loading="eager" />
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
