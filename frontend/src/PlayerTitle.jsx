import React, { useEffect, useRef, useState } from 'react';

export default function PlayerTitle({ title, playing = false }) {
  const container = useRef(null);
  const text = useRef(null);
  const [overflow, setOverflow] = useState(0);
  useEffect(() => {
    let active = true;
    const measure = () => {
      if (active && container.current && text.current)
        setOverflow(
          Math.max(
            0,
            text.current.scrollWidth -
              parseFloat(getComputedStyle(text.current).paddingRight || '0') -
              container.current.clientWidth,
          ),
        );
    };
    const observer = new ResizeObserver(measure);
    if (container.current) observer.observe(container.current);
    if (text.current) observer.observe(text.current);
    measure();
    document.fonts?.ready.then(measure);
    return () => {
      active = false;
      observer.disconnect();
    };
  }, [title]);
  return (
    <strong
      ref={container}
      className={`player-title ${overflow > 1 ? 'title-overflow' : ''}`}
      title={title}
      style={{
        '--title-distance': `${-overflow}px`,
        '--title-duration': `${Math.max(8, overflow / 24 + 4)}s`,
      }}
    >
      <span
        key={`${title}:${Math.round(overflow)}`}
        ref={text}
        className={overflow > 1 && playing ? 'title-scrolling' : ''}
      >
        {title}
      </span>
    </strong>
  );
}
