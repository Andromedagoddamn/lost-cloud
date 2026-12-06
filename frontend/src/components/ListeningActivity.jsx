import React, { useEffect, useId, useMemo, useState } from 'react';
import { Pause, Play } from 'lucide-react';
import AnimatedTime from './AnimatedTime';
import ListeningChart from './ListeningChart';
import CloudscapeVisualizer from './CloudscapeVisualizer';
import { request } from '../lib/api';

function ListeningResult({ days, tracks, player, visible }) {
  const metricsId = useId();
  const [data, setData] = useState(null);
  const [error, setError] = useState(false);
  const [attempt, setAttempt] = useState(0);
  useEffect(() => {
    const controller = new AbortController();
    setError(false);
    request(`/api/listening/statistics?days=${days}`, {
      signal: controller.signal,
      cache: 'no-store',
    })
      .then((result) => {
        if (!result.totals || !Array.isArray(result.daily) || !Array.isArray(result.top_tracks))
          throw new Error('Invalid listening statistics');
        if (!controller.signal.aborted) setData(result);
      })
      .catch(() => {
        if (!controller.signal.aborted) setError(true);
      });
    return () => controller.abort();
  }, [days, attempt]);
  const library = useMemo(
    () => new Map(tracks.map((track) => [String(track.id), track])),
    [tracks],
  );
  if (error)
    return (
      <div role="status">
        <p>Не удалось загрузить статистику прослушиваний.</p>
        <button
          onClick={() => {
            setError(false);
            setAttempt(attempt + 1);
          }}
        >
          Повторить
        </button>
      </div>
    );
  if (!data) return <p role="status">Загрузка прослушиваний…</p>;
  const { totals, daily } = data;
  const top = data.top_tracks.slice(0, 5);
  if (!totals.count && !totals.seconds)
    return <p role="status">Здесь появятся треки, которые ты послушаешь в LostCloud.</p>;
  const queue = top.map((row) => library.get(String(row.track_id))).filter(Boolean);
  return (
    <>
      {daily.length > 0 && (
        <div className="lc-listening-chart-section">
          <ListeningChart key={daily.length} daily={daily} />
        </div>
      )}
      <div className="lc-stats-listened">
        <strong className="lc-stats-number">
          <AnimatedTime seconds={totals.seconds} />
        </strong>
        <p>За все время</p>
      </div>
      {top.length > 0 && (
        <section>
          <h3>Топ 5</h3>
          <ol className="lc-listening-ranking">
            {top.map((row, index) => {
              const track = library.get(String(row.track_id));
              const active = track && String(player.current?.id) === String(track.id);
              const playing = active && player.playing;
              const descriptionId = `${metricsId}-${index}`;
              return (
                <li key={row.track_id}>
                  <button
                    disabled={!track}
                    className="lc-listening-row"
                    aria-label={
                      track
                        ? [playing ? 'Приостановить' : 'Воспроизвести', track.title, track.artist]
                            .filter(Boolean)
                            .join(' · ')
                        : undefined
                    }
                    aria-describedby={descriptionId}
                    onClick={() =>
                      active ? player.togglePlay() : player.startTrack(queue, queue.indexOf(track))
                    }
                  >
                    {active && visible && (
                      <CloudscapeVisualizer
                        track={track}
                        playing={playing}
                        audio={player.audio}
                        audioAnalysis={player.audioAnalysis}
                      />
                    )}
                    {playing ? <Pause size={16} /> : <Play size={16} />}
                    <span>
                      <strong>{track?.title || 'Трек недоступен'}</strong>
                      <small>{track?.artist}</small>
                    </span>
                    <small id={descriptionId} className="lc-listening-metrics">
                      <AnimatedTime seconds={row.seconds} />
                    </small>
                  </button>
                </li>
              );
            })}
          </ol>
        </section>
      )}
    </>
  );
}

export default function ListeningActivity({ tracks, player, visible }) {
  return (
    <section className="lc-stats-activity lc-listening">
      <ListeningResult days="all" tracks={tracks} player={player} visible={visible} />
    </section>
  );
}
