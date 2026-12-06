import React, { useCallback, useEffect, useRef } from 'react';
import { ChevronDown } from 'lucide-react';

export default function PopoverMenu({
  className = 'sort-menu',
  label,
  selected,
  optionsLabel,
  children,
}) {
  const menu = useRef(null);
  const options = useRef(null);
  const closing = useRef(null);
  const close = useCallback((focus = false) => {
    const element = menu.current;
    if (!element?.open || closing.current) return;
    if (focus || options.current.contains(document.activeElement)) {
      element.querySelector('summary')?.focus();
    }
    if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) {
      element.open = false;
      return;
    }
    options.current.inert = true;
    element.dataset.closing = 'true';
    closing.current = setTimeout(() => {
      element.open = false;
      options.current.inert = false;
      delete element.dataset.closing;
      closing.current = null;
    }, 160);
  }, []);
  useEffect(() => {
    const outside = (event) => {
      if (menu.current && !menu.current.contains(event.target)) close();
    };
    document.addEventListener('pointerdown', outside);
    return () => {
      document.removeEventListener('pointerdown', outside);
      clearTimeout(closing.current);
    };
  }, [close]);
  return (
    <details
      className={className}
      ref={menu}
      onKeyDown={(event) => {
        if (event.key === 'Escape' && menu.current.open) {
          event.preventDefault();
          event.stopPropagation();
          close(true);
        }
      }}
    >
      <summary
        onClick={(event) => {
          if (menu.current.open) {
            event.preventDefault();
            if (closing.current) {
              clearTimeout(closing.current);
              closing.current = null;
              options.current.inert = false;
              delete menu.current.dataset.closing;
            } else close();
          }
        }}
        aria-label={label}
      >
        <span>{selected}</span>
        <ChevronDown size={16} />
      </summary>
      <div className="sort-popover" ref={options} role="group" aria-label={optionsLabel}>
        {children(() => close(true))}
      </div>
    </details>
  );
}
