import React from 'react';
import { Check } from 'lucide-react';
import PopoverMenu from './PopoverMenu';

export const sortOptions = [
  ['likes', 'Недавно в Likes'],
  ['downloaded', 'Недавно скачанные'],
  ['shortest', 'Сначала короткие'],
  ['longest', 'Сначала длинные'],
  ['released', 'По дате выхода'],
];
export default function SortMenu({ value, onChange }) {
  const selected = sortOptions.find(([key]) => key === value)?.[1];
  return (
    <PopoverMenu
      label={`Сортировка: ${selected}`}
      selected={selected}
      optionsLabel="Варианты сортировки"
    >
      {(close) =>
        sortOptions.map(([key, label]) => (
          <button
            key={key}
            type="button"
            className={value === key ? 'sort-active' : ''}
            aria-pressed={value === key}
            onClick={() => {
              onChange(key);
              close();
            }}
          >
            <span>{label}</span>
            {value === key && <Check size={15} aria-hidden="true" />}
          </button>
        ))
      }
    </PopoverMenu>
  );
}
