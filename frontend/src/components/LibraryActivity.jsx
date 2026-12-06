import React, { useMemo } from 'react';
import ListeningChart from './ListeningChart';

export default function LibraryActivity({ tracks }) {
  const chartDays = useMemo(() => {
    const counts = new Map();
    let firstDate = null;
    for (const track of tracks) {
      const date = new Date(track.added_at);
      if (!track.added_at || !Number.isFinite(date.getTime())) continue;
      date.setHours(12, 0, 0, 0);
      const key = date.toDateString();
      counts.set(key, (counts.get(key) || 0) + 1);
      if (!firstDate || date < firstDate) firstDate = date;
    }
    if (!firstDate) return [];
    const today = new Date();
    today.setHours(12, 0, 0, 0);
    const dayCount = Math.floor((today - firstDate) / 86400000) + 1;
    return Array.from({ length: Math.max(1, dayCount) }, (_, index) => {
      const date = new Date(firstDate);
      date.setDate(date.getDate() + index);
      return {
        date: `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`,
        seconds: counts.get(date.toDateString()) || 0,
        count: 0,
      };
    });
  }, [tracks]);
  if (!chartDays.length) return <p>Пока нет треков с датой добавления.</p>;
  return (
    <section className="lc-stats-library">
      <p>За всё время</p>
      <ListeningChart daily={chartDays} additions />
    </section>
  );
}
