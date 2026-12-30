import { useEffect } from 'react';

const NATIVE_TOUCH_SELECTOR =
  'input,textarea,select,[contenteditable="true"],.eq-chart,.track-scroll,.artist-scroll,.history-list,.settings-dialog,.eq-dialog,.dialog,.lc-stats';

export function useViewportGestures() {
  useEffect(() => {
    try {
      if (navigator.audioSession) navigator.audioSession.type = 'playback';
    } catch {}
  }, []);
  useEffect(() => {
    let blockingMove = false;
    const preventZoom = (event) => event.preventDefault();
    const preventOuterBounce = (event) => {
      if (event.touches.length > 1) {
        event.preventDefault();
        return;
      }
      if (event.touches.length !== 1 || !(event.target instanceof Element)) return;
      if (event.target.closest(NATIVE_TOUCH_SELECTOR)) return;
      event.preventDefault();
    };
    const releaseMove = (event) => {
      if (!blockingMove || event.touches.length > 0) return;
      document.removeEventListener('touchmove', preventOuterBounce);
      blockingMove = false;
    };
    const start = (event) => {
      const target = event.target instanceof Element ? event.target : null;
      const shouldBlock =
        event.touches.length > 1 || !target || !target.closest(NATIVE_TOUCH_SELECTOR);
      if (shouldBlock && !blockingMove) {
        document.addEventListener('touchmove', preventOuterBounce, { passive: false });
        blockingMove = true;
      }
    };
    // Keep document touchstart passive so compositor scrolling inside scrollable
    // containers is never blocked by the main thread.
    document.addEventListener('touchstart', start, { passive: true });
    document.addEventListener('touchend', releaseMove, { passive: true });
    document.addEventListener('touchcancel', releaseMove, { passive: true });
    const gestures = ['gesturestart', 'gesturechange', 'gestureend'];
    gestures.forEach((name) => document.addEventListener(name, preventZoom, { passive: false }));
    return () => {
      document.removeEventListener('touchstart', start);
      document.removeEventListener('touchend', releaseMove);
      document.removeEventListener('touchcancel', releaseMove);
      if (blockingMove) document.removeEventListener('touchmove', preventOuterBounce);
      gestures.forEach((name) => document.removeEventListener(name, preventZoom));
    };
  }, []);
}
