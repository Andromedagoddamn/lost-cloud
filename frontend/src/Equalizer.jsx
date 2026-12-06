import React, { useRef, useState } from 'react';
import { X, Check } from 'lucide-react';
import AnimatedNumber from './components/AnimatedNumber';
import PopoverMenu from './components/PopoverMenu';
import { frequencies, presets } from './lib/equalizer';
export function EqualizerIcon({ size = 16 }) {
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth="1.8"
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden="true"
    >
      <path d="M2 12c3 0 3-5 7-5s4 10 8 10 3-5 5-5" />
      <circle cx="9" cy="7" r="2" fill="#1d1d1d" />
      <circle cx="17" cy="17" r="2" fill="#1d1d1d" />
    </svg>
  );
}
export default function Equalizer({
  nativeEqualizer,
  enabled,
  setEnabled,
  gains,
  setGains,
  closing,
  close,
}) {
  const svg = useRef(null);
  const [drag, setDrag] = useState(null);
  const points = gains.map((g, i) => ({ x: 50 + i * 100, y: 120 - g * 7 }));
  const curve = points
    .map((p, i) =>
      i
        ? `C ${points[i - 1].x + 50} ${points[i - 1].y}, ${p.x - 50} ${p.y}, ${p.x} ${p.y}`
        : `M ${p.x} ${p.y}`,
    )
    .join(' ');
  const adjust = (i, value) =>
    setGains((old) =>
      old.map((v, n) => (n === i ? Math.max(-12, Math.min(12, Math.round(value))) : v)),
    );
  const move = (event) => {
    if (drag === null || !svg.current) return;
    const point = svg.current.createSVGPoint();
    point.x = event.clientX;
    point.y = event.clientY;
    const local = point.matrixTransform(svg.current.getScreenCTM().inverse());
    adjust(drag, (120 - local.y) / 7);
  };
  const selected =
    Object.entries(presets).find(([, p]) => p.every((v, i) => v === gains[i]))?.[0] || 'Свой';
  return (
    <div
      className="backdrop"
      data-closing={closing || undefined}
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) close();
      }}
    >
      <section
        className="eq-dialog"
        inert={closing ? '' : undefined}
        role="dialog"
        aria-modal="true"
        aria-labelledby="eq-title"
        onKeyDown={(e) => {
          if (e.key === 'Escape') close();
        }}
      >
        <header>
          <div>
            <h2 id="eq-title">
              Equalizer<span className="eq-title-dot">.</span>
            </h2>
          </div>
          <label className="eq-switch">
            <input
              type="checkbox"
              checked={enabled}
              onChange={(e) => setEnabled(e.target.checked)}
            />
            <span className="eq-switch-track" aria-hidden="true" />
            <span className="eq-switch-text">{enabled ? 'Включён' : 'Выключен'}</span>
          </label>
          <button className="icon-button" aria-label="Закрыть" onClick={close}>
            <X size={19} />
          </button>
        </header>
        {nativeEqualizer && (
          <p>Сервер обрабатывает трек для воспроизведения с эквалайзером, в том числе в фоне.</p>
        )}
        <div className="eq-tools">
          <div className="eq-preset">
            <PopoverMenu
              className="sort-menu eq-preset-menu"
              label={`Пресет эквалайзера: ${selected}`}
              selected={selected}
              optionsLabel="Пресеты эквалайзера"
            >
              {(closePreset) => (
                <>
                  {selected === 'Свой' && (
                    <button
                      type="button"
                      className="sort-active"
                      aria-pressed="true"
                      onClick={closePreset}
                    >
                      Свой
                      <Check size={15} />
                    </button>
                  )}
                  {Object.keys(presets).map((preset) => (
                    <button
                      type="button"
                      key={preset}
                      className={selected === preset ? 'sort-active' : undefined}
                      aria-pressed={selected === preset}
                      onClick={() => {
                        setGains([...presets[preset]]);
                        closePreset();
                      }}
                    >
                      <span>{preset}</span>
                      {selected === preset && <Check size={15} />}
                    </button>
                  ))}
                </>
              )}
            </PopoverMenu>
          </div>
          <button onClick={() => setGains([0, 0, 0, 0, 0])}>Сбросить</button>
        </div>
        <div className="eq-chart">
          <svg
            ref={svg}
            viewBox="0 0 500 240"
            role="img"
            aria-label="Кривая эквалайзера; значения также можно изменить ползунками ниже"
            onPointerMove={move}
            onPointerUp={(e) => {
              setDrag(null);
              if (e.currentTarget.hasPointerCapture(e.pointerId))
                e.currentTarget.releasePointerCapture(e.pointerId);
            }}
            onPointerCancel={() => setDrag(null)}
          >
            <g stroke="#393939" strokeWidth="1">
              <path d="M30 36H470M30 78H470M30 120H470M30 162H470M30 204H470" />
              {points.map((p, i) => (
                <path key={i} d={`M${p.x} 30V210`} />
              ))}
            </g>
            <g fill="#999" fontSize="11">
              <text x="0" y="40">
                +12
              </text>
              <text x="8" y="124">
                0
              </text>
              <text x="0" y="208">
                −12
              </text>
            </g>
            <path d={curve} stroke="#ff733b" strokeWidth="3" fill="none" />
            {points.map((p, i) => (
              <g key={i}>
                <circle
                  cx={p.x}
                  cy={p.y}
                  r="20"
                  fill="transparent"
                  onPointerDown={(e) => {
                    e.preventDefault();
                    e.currentTarget.ownerSVGElement.setPointerCapture(e.pointerId);
                    setDrag(i);
                  }}
                />
                <circle
                  cx={p.x}
                  cy={p.y}
                  r="8"
                  fill="#1c1c1c"
                  stroke="#ff8956"
                  strokeWidth="3"
                  pointerEvents="none"
                />
              </g>
            ))}
          </svg>
        </div>
        <div className="eq-band-heading">
          <span>ЧАСТОТЫ</span>
          <span>−12 / +12 дБ</span>
        </div>
        <div className="eq-bands">
          {frequencies.map((f, i) => (
            <label key={f}>
              <span>{f >= 1000 ? `${f / 1000} кГц` : `${f} Гц`}</span>
              <strong>
                <AnimatedNumber value={gains[i]} format={{ signDisplay: 'exceptZero' }} />{' '}
                <small>дБ</small>
              </strong>
              <input
                type="range"
                min="-12"
                max="12"
                step="1"
                value={gains[i]}
                onChange={(e) => adjust(i, Number(e.target.value))}
                aria-label={`${f} герц`}
              />
            </label>
          ))}
        </div>
      </section>
    </div>
  );
}
