export const formatTime = (seconds) => {
  const value = Number.isFinite(Number(seconds)) ? Math.max(0, Math.floor(Number(seconds))) : 0;
  return `${Math.floor(value / 60)}:${String(value % 60).padStart(2, '0')}`;
};
const defaultDateTimeFormat = new Intl.DateTimeFormat('ru-RU', {
  day: 'numeric',
  month: 'short',
  hour: '2-digit',
  minute: '2-digit',
});

export const createDateTimeFormat = () => defaultDateTimeFormat;

export const dateTime = (value, formatter) => {
  if (!value) return 'ещё не было';
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? String(value)
    : (formatter ?? defaultDateTimeFormat).format(date);
};
