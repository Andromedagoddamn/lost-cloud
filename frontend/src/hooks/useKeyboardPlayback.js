import { useEffect, useRef } from 'react';

export function useKeyboardPlayback(togglePlay) {
  const togglePlayRef = useRef(togglePlay);
  togglePlayRef.current = togglePlay;
  useEffect(() => {
    const isText = (target) =>
      target instanceof Element &&
      (target.closest('textarea,[contenteditable]:not([contenteditable="false"])') ||
        (target instanceof HTMLInputElement &&
          ['text', 'search', 'url', 'email', 'password', 'tel'].includes(target.type)));
    const handle = (event) => {
      if (
        event.code !== 'Space' ||
        event.ctrlKey ||
        event.altKey ||
        event.metaKey ||
        event.isComposing ||
        isText(event.target)
      )
        return;
      event.preventDefault();
      if (event.type === 'keydown' && !event.repeat) {
        if (event.target instanceof HTMLElement) event.target.blur();
        togglePlayRef.current();
      }
    };
    window.addEventListener('keydown', handle, true);
    window.addEventListener('keyup', handle, true);
    return () => {
      window.removeEventListener('keydown', handle, true);
      window.removeEventListener('keyup', handle, true);
    };
  }, []);
}
