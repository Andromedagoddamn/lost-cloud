import React, { useSyncExternalStore } from 'react';
import { formatTime } from '../lib/format';

const PlayerTimeline = React.memo(function PlayerTimeline({ clock, onSeek }) {
  const { elapsed, duration } = useSyncExternalStore(clock.subscribe, clock.getSnapshot);
  const max = duration || 0;
  const progress = duration > 0 ? Math.min(100, Math.max(0, (elapsed / duration) * 100)) : 0;
  return (
    <div className="timeline">
      <small>{formatTime(elapsed)}</small>
      <input
        type="range"
        min="0"
        max={max}
        step="0.1"
        value={Math.min(elapsed, max)}
        aria-label="Позиция воспроизведения"
        style={{ '--progress': `${progress}%` }}
        onChange={(e) => onSeek(Number(e.target.value))}
      />
      <small>{formatTime(duration)}</small>
    </div>
  );
});

export default PlayerTimeline;
