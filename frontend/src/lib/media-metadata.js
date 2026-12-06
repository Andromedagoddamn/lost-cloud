import { artworkUrl } from './api';

export const updateMediaMetadata = (track) => {
  if (!navigator.mediaSession || !window.MediaMetadata) return;
  navigator.mediaSession.metadata = track
    ? new MediaMetadata({
        title: track.title || 'Без названия',
        artist: track.artist || '',
        album: 'LostCloud',
        artwork: track.artwork_url
          ? [{ src: new URL(artworkUrl(track.id), location.origin).href }]
          : [],
      })
    : null;
};
