import { useLayoutEffect, useState } from 'react';

export function useModalPresence(openValue) {
  const [retained, setRetained] = useState(null);
  useLayoutEffect(() => {
    if (openValue) {
      setRetained(openValue);
      return;
    }
    if (!retained) return;
    const motion = window.matchMedia('(prefers-reduced-motion: reduce)');
    const finish = () => setRetained(null);
    if (motion.matches) {
      finish();
      return;
    }
    const timer = setTimeout(finish, 160);
    motion.addEventListener('change', finish);
    return () => {
      clearTimeout(timer);
      motion.removeEventListener('change', finish);
    };
  }, [openValue, retained]);
  return { value: openValue || retained, closing: !openValue };
}
