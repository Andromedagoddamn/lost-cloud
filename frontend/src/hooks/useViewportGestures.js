import { useEffect } from 'react';

export function useViewportGestures() {
  useEffect(() => {
    try {
      if (navigator.audioSession) navigator.audioSession.type = 'playback';
    } catch {}
  }, []);
  useEffect(() => {
    let startY = 0;
    const preventZoom = (event) => event.preventDefault();
    const start = (event) => {
      if (event.touches.length > 1) {
        event.preventDefault();
        return;
      }
      if (event.touches.length === 1) startY = event.touches[0].clientY;
    };
    const move = (event) => {
      if (event.touches.length > 1) {
        event.preventDefault();
        return;
      }
      if (event.touches.length !== 1 || !(event.target instanceof Element)) return;
      if (
        event.target.closest(
          'input,textarea,select,[contenteditable="true"],.eq-chart,.track-scroll,.artist-scroll',
        )
      )
        return;
      const scrollable = event.target.closest(
        '.track-scroll,.history-list,.eq-dialog,.dialog,.lc-stats',
      );
      const dy = event.touches[0].clientY - startY;
      if (
        !scrollable ||
        (dy > 0 && scrollable.scrollTop <= 0) ||
        (dy < 0 && scrollable.scrollTop + scrollable.clientHeight >= scrollable.scrollHeight - 1)
      )
        event.preventDefault();
    };
    document.addEventListener('touchstart', start, { passive: false });
    document.addEventListener('touchmove', move, { passive: false });
    const gestures = ['gesturestart', 'gesturechange', 'gestureend'];
    gestures.forEach((name) => document.addEventListener(name, preventZoom, { passive: false }));
    return () => {
      document.removeEventListener('touchstart', start);
      document.removeEventListener('touchmove', move);
      gestures.forEach((name) => document.removeEventListener(name, preventZoom));
    };
  }, []);
}
