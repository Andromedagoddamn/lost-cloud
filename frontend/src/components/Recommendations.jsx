import React, { useEffect, useState } from 'react';
import { Play } from 'lucide-react';
import SoundCloudLibrary from './SoundCloudLibrary';
import { request } from '../lib/api';

export default function Recommendations({ libraryIds, onPlay, connected }) {
  const [mixes, setMixes] = useState([]);
  useEffect(() => {
    if (!libraryIds.size) return;
    const controller = new AbortController();
    const { signal } = controller;
    request('/api/recommendations', { signal })
      .then(({ items }) => {
        if (!signal.aborted) setMixes(items || []);
      })
      .catch(() => {
        if (!signal.aborted) setMixes([]);
      });
    return () => controller.abort();
  }, [libraryIds]);
  const available = mixes
    .map(({ title, tracks }) => ({
      title,
      tracks: tracks.filter((track) => libraryIds.has(String(track.id))),
    }))
    .filter(({ tracks }) => tracks.length);
  if (!available.length && !connected) return null;
  return (
    <section className="local-mixes" aria-label="Подборки и SoundCloud">
      {connected && <SoundCloudLibrary />}
      {available.length > 0 && <span className="eyebrow">Для тебя</span>}
      {available.map(({ title, tracks }) => (
        <button key={title} className="secondary" onClick={() => onPlay(tracks, 0)}>
          <Play size={13} fill="currentColor" />
          {title}
          <span>{tracks.length}</span>
        </button>
      ))}
    </section>
  );
}
