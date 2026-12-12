import React, { useState } from 'react';
import { request } from '../lib/api';
import { History } from 'lucide-react';
import { createDateTimeFormat, dateTime } from '../lib/format';
import { availabilityLabels } from '../lib/availability';

function TrackDetails({ run }) {
  const [tracks, setTracks] = useState(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(false);
  const load = async () => {
    if (tracks || loading) return;
    setLoading(true);
    setError('');
    try {
      const data = await request(`/api/sync/history/${encodeURIComponent(run.id)}/tracks`);
      setTracks(data.items || []);
    } catch {
      setError('Не удалось загрузить треки');
    } finally {
      setLoading(false);
    }
  };
  return (
    <details
      onToggle={(event) => {
        if (event.currentTarget.open) load();
      }}
    >
      <summary>Треки в синхронизации ({run.track_count})</summary>
      {loading && <p>Загружаем треки…</p>}
      {error && (
        <button type="button" onClick={load}>
          {error}. Повторить
        </button>
      )}
      {tracks && (
        <ul>
          {tracks.map((track, i) => {
            const result =
              {
                downloaded: 'Скачан',
                existing: 'Уже был на сервере',
                failed: 'Ошибка скачивания',
              }[track.status] || availabilityLabels[track.status]?.[0];
            return (
              <li key={track.id ?? i}>
                <span>
                  {track.title || 'Без названия'}
                  {track.artist ? ` · ${track.artist}` : ''}
                </span>
                {(result || track.error) && (
                  <small>{[result, track.error].filter(Boolean).join(': ')}</small>
                )}
              </li>
            );
          })}
        </ul>
      )}
    </details>
  );
}

export default function HistoryView({ history, loading }) {
  if (loading) return <div className="empty compact">Загружаем историю…</div>;
  if (!history.length)
    return (
      <div className="empty compact">
        <History size={25} />
        <h3>Пока нет синхронизаций</h3>
        <p>Здесь появятся результаты после первой синхронизации.</p>
      </div>
    );
  const formatter = createDateTimeFormat();
  return (
    <div className="history-list">
      {history.map((run, index) => {
        const tracks = Array.isArray(run.tracks)
          ? run.tracks
          : Array.isArray(run.new_tracks)
            ? run.new_tracks
            : [];
        const statusLabel =
          {
            running: 'В процессе',
            completed: 'Завершено',
            failed: 'Ошибка',
            interrupted: 'Прервано',
          }[run.status] ||
          run.status ||
          (run.error ? 'Ошибка' : 'Завершено');
        return (
          <article className="history-item" key={run.id ?? index}>
            <div>
              <strong>{dateTime(run.started_at || run.created_at || run.date, formatter)}</strong>
              <small>
                {statusLabel}
                {run.completed_at || run.finished_at
                  ? ` · завершено ${dateTime(run.completed_at || run.finished_at, formatter)}`
                  : ''}
              </small>
            </div>
            {run.error && <p className="form-error">{String(run.error)}</p>}
            {typeof run.new_tracks === 'number' && <p>Скачано новых треков: {run.new_tracks}</p>}
            {run.track_count > 0 && (
              <TrackDetails key={`${run.id}-${run.track_count}-${run.status}`} run={run} />
            )}
            {!tracks.length && typeof run.new_tracks !== 'number' && (
              <p>
                {typeof run.tracks_added === 'number'
                  ? `Новых треков: ${run.tracks_added}`
                  : 'Подробности синхронизации сохранены на сервере.'}
              </p>
            )}
          </article>
        );
      })}
    </div>
  );
}
