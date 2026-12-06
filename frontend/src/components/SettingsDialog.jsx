import React, { useState } from 'react';
import { X } from 'lucide-react';
import { api } from '../lib/api';

export default function SettingsDialog({ status, closing, onClose, onSaved }) {
  const [profile, setProfile] = useState(status?.profile_url || '');
  const [error, setError] = useState('');
  const [saving, setSaving] = useState(false);
  async function save(event) {
    event.preventDefault();
    setError('');
    setSaving(true);
    try {
      await api('/api/settings', 'PUT', { profile_url: profile.trim() });
      onSaved();
    } catch (err) {
      setError(err.message);
    } finally {
      setSaving(false);
    }
  }
  return (
    <div
      className="backdrop"
      data-closing={closing || undefined}
      onKeyDown={(e) => {
        if (e.key === 'Escape') onClose();
      }}
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        className="dialog"
        inert={closing ? '' : undefined}
        role="dialog"
        aria-modal="true"
        aria-labelledby="settings-title"
      >
        <div className="dialog-head">
          <div>
            <span className="eyebrow">ПОДКЛЮЧЕНИЕ</span>
            <h2 id="settings-title">Настройки</h2>
          </div>
          <button className="icon-button" onClick={onClose} aria-label="Закрыть">
            <X size={18} />
          </button>
        </div>
        <p>Укажи ссылку на свой профиль SoundCloud, чтобы собрать коллекцию Likes.</p>
        <form onSubmit={save}>
          <label>
            Ссылка на профиль
            <input
              autoFocus
              type="url"
              required
              placeholder="https://soundcloud.com/username"
              value={profile}
              onChange={(e) => setProfile(e.target.value)}
            />
          </label>
          {error && (
            <p className="form-error" role="alert">
              {error}
            </p>
          )}
          <div className="dialog-actions">
            <button type="button" className="secondary" onClick={onClose}>
              Отмена
            </button>
            <button className="primary" disabled={saving}>
              {saving ? 'Сохраняем…' : 'Сохранить'}
            </button>
          </div>
        </form>
      </div>
    </div>
  );
}
