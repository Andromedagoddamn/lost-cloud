import React, { useRef, useState } from 'react';
import AnimatedNumber from './AnimatedNumber';
import AnimatedTime from './AnimatedTime';

const count = new Intl.NumberFormat('ru-RU');
const dateLabel = new Intl.DateTimeFormat('ru-RU', { day: 'numeric', month: 'short' });
const fullChartDate = new Intl.DateTimeFormat('ru-RU', { day: 'numeric', month: 'long' });
const pluralRules = new Intl.PluralRules('ru-RU');

function indexAtPointer(event, length) {
  const bounds = event.currentTarget.getBoundingClientRect();
  return Math.max(
    0,
    Math.min(length - 1, Math.round(((event.clientX - bounds.left) / bounds.width) * (length - 1))),
  );
}

function listeningTime(seconds) {
  if (seconds < 60) return `${Math.floor(seconds)} с`;
  const minutes = Math.floor(seconds / 60);
  return minutes < 60 ? `${minutes} мин` : `${Math.floor(minutes / 60)} ч ${minutes % 60} мин`;
}

export default function ListeningChart({ daily, additions = false }) {
  const [requestedIndex, setIndex] = useState(daily.length - 1);
  const [inspecting, setInspecting] = useState(false);
  const dragging = useRef(false);
  const index = Math.min(requestedIndex, daily.length - 1);
  const selected = daily[index];
  const peak = Math.max(1, ...daily.map((day) => day.seconds));
  const points = daily
    .map((day, i) => `${(i * 100) / (daily.length - 1 || 1)},${100 - (day.seconds * 100) / peak}`)
    .join(' ');
  const selectedX = (index * 100) / (daily.length - 1 || 1);
  const label = (day) => dateLabel.format(new Date(day.date.slice(0, 10) + 'T12:00:00'));
  const description = additions
    ? `${label(selected)} · добавлено треков: ${count.format(selected.seconds)}`
    : `${label(selected)} · ${listeningTime(selected.seconds)}`;
  return (
    <div className="lc-listening-chart">
      <div
        className="lc-listening-bars"
        onPointerDown={(event) => {
          if (event.pointerType === 'mouse' && event.button !== 0) return;
          dragging.current = true;
          event.currentTarget.setPointerCapture(event.pointerId);
          setInspecting(true);
          setIndex(indexAtPointer(event, daily.length));
        }}
        onPointerMove={(event) => {
          if (dragging.current || event.pointerType === 'mouse') {
            setInspecting(true);
            setIndex(indexAtPointer(event, daily.length));
          }
        }}
        onPointerUp={() => {
          dragging.current = false;
        }}
        onPointerCancel={() => {
          dragging.current = false;
        }}
        onPointerLeave={(event) => {
          if (event.pointerType === 'mouse' && !dragging.current) setInspecting(false);
        }}
      >
        <svg viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true">
          <polygon points={`0,100 ${points} 100,100`} fill="#242428" />
          <polyline
            points={points}
            fill="none"
            stroke="#f0f0f2"
            strokeWidth="2"
            vectorEffect="non-scaling-stroke"
            strokeLinejoin="round"
          />
          {inspecting && (
            <line
              x1={selectedX}
              x2={selectedX}
              y1="0"
              y2="100"
              stroke="#8a8b90"
              strokeWidth="1"
              vectorEffect="non-scaling-stroke"
            />
          )}
        </svg>
        {inspecting && (
          <div
            className="lc-listening-tooltip"
            style={{ '--chart-position': `${selectedX}%` }}
            aria-hidden="true"
          >
            <span>
              <AnimatedNumber value={Number(selected.date.slice(8, 10))} />{' '}
              {
                fullChartDate
                  .formatToParts(new Date(selected.date.slice(0, 10) + 'T12:00:00'))
                  .find((part) => part.type === 'month')?.value
              }
            </span>
            {additions ? (
              <strong>
                <AnimatedNumber value={selected.seconds} />{' '}
                {
                  { one: 'трек', few: 'трека', many: 'треков', other: 'трека' }[
                    pluralRules.select(selected.seconds)
                  ]
                }
              </strong>
            ) : (
              <>
                <strong>
                  <AnimatedTime seconds={selected.seconds} />
                </strong>
              </>
            )}
          </div>
        )}
        <input
          type="range"
          min="0"
          max={daily.length - 1}
          value={index}
          onChange={(event) => {
            setInspecting(true);
            setIndex(Number(event.target.value));
          }}
          onFocus={() => setInspecting(true)}
          aria-label={additions ? 'День добавления' : 'День прослушивания'}
          aria-valuetext={description}
        />
      </div>
      <div className="lc-stats-dates">
        <span>{label(daily[0])}</span>
        <span>{label(daily.at(-1))}</span>
      </div>
      {!additions && <p aria-live="polite">{description}</p>}
    </div>
  );
}
