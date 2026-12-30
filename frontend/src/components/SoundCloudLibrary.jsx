import React, { useEffect, useRef, useState } from 'react';
import { Cloud, ExternalLink, X } from 'lucide-react';
import { request } from '../lib/api';

export default function SoundCloudLibrary() {
  const [open, setOpen] = useState(false);
  return (
    <>
      <button className="secondary" onClick={() => setOpen(true)}>
        <Cloud size={16} /> Мой SoundCloud
      </button>
      {open && <LibraryDialog onClose={() => setOpen(false)} />}
    </>
  );
}

function LibraryDialog({ onClose }) {
  const ref = useRef(null);
  const [groups, setGroups] = useState(null);
  const [error, setError] = useState('');
  useEffect(() => {
    ref.current.showModal();
    const controller = new AbortController();
    const { signal } = controller;
    request('/api/soundcloud/library', { signal, cache: 'no-store' })
      .then(({ items }) => {
        if (!signal.aborted) setGroups(items.filter(({ entries }) => entries.length));
      })
      .catch((err) => {
        if (!signal.aborted) setError(err.message);
      });
    return () => controller.abort();
  }, []);
  return (
    <dialog ref={ref} className="dialog sc-library" aria-labelledby="sc-title" onClose={onClose}>
      <div className="dialog-head">
        <h2 id="sc-title">Мой SoundCloud</h2>
        <button className="icon-button" onClick={() => ref.current.close()} aria-label="Закрыть">
          <X size={18} />
        </button>
      </div>
      {error ? (
        <p role="alert">{error}</p>
      ) : !groups ? (
        <p role="status">Загружаем библиотеку…</p>
      ) : !groups.length ? (
        <p>Пока нет доступных подборок и треков.</p>
      ) : (
        groups.map(({ title, entries }) => (
          <section key={title}>
            <h3>{title}</h3>
            {entries.map(({ title, url }) => (
              <a key={url} href={url} target="_blank" rel="noopener noreferrer">
                {title}
                <ExternalLink size={14} />
              </a>
            ))}
          </section>
        ))
      )}
    </dialog>
  );
}
