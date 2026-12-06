import React, { useEffect, useRef, useState } from 'react';

export default function Brand() {
  const name = useRef(null);
  const [width, setWidth] = useState(0);
  useEffect(() => {
    const element = name.current;
    if (!element) return;
    const update = () => setWidth(element.getBoundingClientRect().width);
    update();
    const observer = new ResizeObserver(update);
    observer.observe(element);
    return () => observer.disconnect();
  }, []);
  return (
    <div className="brand" aria-label="LostCloud" style={{ '--brand-name-width': `${width}px` }}>
      <span ref={name} className="brand-name">
        lostcloud
      </span>
      <span className="brand-dot" aria-hidden="true" />
    </div>
  );
}
