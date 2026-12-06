import React from 'react';

export default function DeleteTrackDialog({ track, closing, deleting, onCancel, onConfirm }) {
  return (
    <div className="backdrop" data-closing={closing || undefined}>
      <section
        className="dialog"
        inert={closing ? '' : undefined}
        role="dialog"
        aria-modal="true"
        aria-labelledby="delete-title"
      >
        <h2 id="delete-title">Удалить трек?</h2>
        <p>
          <strong>{track.title}</strong>
          <br />
          Аудиофайл будет удалён с сервера, а трек — из LostCloud. Следующая синхронизация его не
          вернёт. Лайк в SoundCloud сохранится.
        </p>
        <div className="dialog-actions">
          <button className="secondary" disabled={deleting} onClick={onCancel}>
            Отмена
          </button>
          <button className="primary" disabled={deleting} onClick={onConfirm}>
            {deleting ? 'Удаляем…' : 'Удалить с сервера'}
          </button>
        </div>
      </section>
    </div>
  );
}
