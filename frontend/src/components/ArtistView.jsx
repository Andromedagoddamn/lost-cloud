import React, { useEffect, useRef, useState } from 'react';
import { ArrowLeft, Heart, Music2, RefreshCw } from 'lucide-react';
import CloudscapeVisualizer from './CloudscapeVisualizer';
import Artwork from './Artwork';
import { formatTime } from '../lib/format';
import { useArtistTracks } from '../hooks/useArtistTracks';

export default function ArtistView({ track, player, onBack, onLibraryChanged }) {
  const { artist, tracks, nextOffset, total, loading, error, likeError, busyId, loadMore, like } =
    useArtistTracks(track.id, player.updateQueue, onLibraryChanged);
  const [showArtwork, setShowArtwork] = useState(false);
  const [avatarFailed, setAvatarFailed] = useState(false);
  const scrollRef = useRef(null);
  // Paint the track names before starting artwork requests.
  useEffect(() => {
    if (!tracks.length || showArtwork) return;
    let secondFrame;
    const firstFrame = requestAnimationFrame(() => {
      secondFrame = requestAnimationFrame(() => setShowArtwork(true));
    });
    return () => {
      cancelAnimationFrame(firstFrame);
      cancelAnimationFrame(secondFrame);
    };
  }, [tracks.length, showArtwork]);
  const onScroll = () => {
    const element = scrollRef.current;
    if (element && element.scrollHeight - element.scrollTop - element.clientHeight < 400 && !error)
      loadMore();
  };
  const play = (index) => {
    if (String(player.current?.id) === String(tracks[index]?.id)) player.togglePlay();
    else player.startTrack(tracks, index);
  };
  return (
    <main className="main artist-page">
      <button className="artist-back" onClick={onBack}>
        <ArrowLeft size={18} /> Назад
      </button>
      <div className="artist-scroll" ref={scrollRef} onScroll={onScroll}>
        <header className="artist-header">
          <div className="artist-avatar">
            {artist?.avatar_url && !avatarFailed ? (
              <img src={artist.avatar_url} alt="" onError={() => setAvatarFailed(true)} />
            ) : (
              <Music2 size={32} />
            )}
          </div>
          <div className="artist-header-text">
            <span className="eyebrow">ИСПОЛНИТЕЛЬ</span>
            <h1>{artist?.name || track.artist || 'Неизвестный исполнитель'}</h1>
            {artist && <p>{total} треков</p>}
          </div>
        </header>
        <div className="artist-section-heading">
          <h2>Треки</h2>
          <span>Сначала новые</span>
        </div>
        {tracks.map((item, index) => {
          const active = String(player.current?.id) === String(item.id);
          return (
            <div className={`track-row artist-track ${active ? 'current' : ''}`} key={item.id}>
              {active && (
                <div className="track-cloudscape" aria-hidden="true">
                  <CloudscapeVisualizer
                    track={item}
                    playing={player.playing}
                    audio={player.audio}
                    audioAnalysis={player.audioAnalysis}
                  />
                  <span className="track-cloudscape-scrim" />
                </div>
              )}
              <button
                className="track-main"
                onClick={() => play(index)}
                aria-label={`${active && player.playing ? 'Пауза' : 'Слушать'}: ${item.title}`}
              >
                <span className="track-number">{String(index + 1).padStart(2, '0')}</span>
                {showArtwork ? (
                  <Artwork track={item} loading="lazy" />
                ) : (
                  <span className="artwork" aria-hidden="true" />
                )}
                <span className="track-text">
                  <strong>{item.title || 'Без названия'}</strong>
                  <small>{item.artist || artist?.name}</small>
                </span>
              </button>
              <span className="duration">{formatTime(item.duration)}</span>
              <button
                className={`icon-button artist-like ${item.liked ? 'liked' : ''}`}
                disabled={item.liked || busyId !== null}
                onClick={() => like(item)}
                aria-label={
                  item.liked ? `${item.title} в архиве` : `Добавить ${item.title} в архив`
                }
                title={item.liked ? 'В архиве' : 'Добавить в архив'}
              >
                {busyId === String(item.id) ? (
                  <RefreshCw className="spin" size={17} />
                ) : (
                  <Heart size={17} fill={item.liked ? 'currentColor' : 'none'} />
                )}
              </button>
            </div>
          );
        })}
        {loading && (
          <div className="artist-message" role="status">
            Загружаем треки…
          </div>
        )}
        {likeError && (
          <div className="artist-message artist-error" role="alert">
            {likeError.message} <button onClick={() => like(likeError.item)}>Повторить</button>
          </div>
        )}
        {error && (
          <div className="artist-message artist-error" role="alert">
            {error} {nextOffset !== null && <button onClick={loadMore}>Повторить</button>}
          </div>
        )}
        {!loading && !error && artist && !tracks.length && (
          <div className="empty compact">
            <h3>Треков пока нет</h3>
          </div>
        )}
        {!loading && !error && nextOffset !== null && tracks.length > 0 && (
          <button className="artist-more" onClick={loadMore}>
            Показать ещё
          </button>
        )}
      </div>
    </main>
  );
}
