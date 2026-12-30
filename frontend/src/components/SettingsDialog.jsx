import React, { useEffect, useState } from 'react';
import { X, ExternalLink } from 'lucide-react';
import { api, request } from '../lib/api';

export default function SettingsDialog({ status, loadStatus, closing, onClose, onSaved }) {
  const [draft, setProfile] = useState(null);
  const profile = draft ?? status?.profile_url ?? '';
  const auth = status?.soundcloud_auth;
  const connected = auth === 'connected';
  const expired = auth === 'expired';
  useEffect(() => {
    window.addEventListener('focus', loadStatus);
    return () => window.removeEventListener('focus', loadStatus);
  }, [loadStatus]);
  const [error, setError] = useState('');
  const [saving, setSaving] = useState(false);
  async function updateAccount(action) {
    setSaving(true);
    setError('');
    try {
      await request('/api/soundcloud/' + action, {
        method: 'POST',
        headers: { 'X-LostCloud': '1' },
      });
    } catch (err) {
      setError(err.message);
    } finally {
      await loadStatus();
      setSaving(false);
    }
  }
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
        className="dialog settings-dialog"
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
        {auth && (
          <section className="sc-account" aria-label="Аккаунт SoundCloud">
            <strong role="status" data-auth={auth}>
              SoundCloud ·{' '}
              {connected
                ? status.soundcloud_username || 'Подключён'
                : expired
                  ? 'Сессия истекла'
                  : 'Публичный доступ'}
            </strong>
            <p>
              {connected
                ? 'Аккаунт подключён на всех устройствах этого сервера.'
                : status.soundcloud_auth_source === 'desktop'
                  ? 'Войди в SoundCloud в окне Chromium на сервере и оставь его открытым.'
                  : status.soundcloud_configured
                    ? 'Войди на сайте SoundCloud. Там можно выбрать Google, если он доступен.'
                    : 'Для входа настрой SoundCloud OAuth на сервере. Публичный профиль доступен по ссылке.'}
            </p>
            <div className="sc-actions">
              {!connected && status.soundcloud_configured && (
                <a
                  className="secondary"
                  href="/api/soundcloud/connect"
                  target="_blank"
                  rel="noopener noreferrer"
                >
                  {expired ? 'Войти снова' : 'Войти в SoundCloud'} <ExternalLink size={14} />
                </a>
              )}
              {connected && (
                <button
                  className="secondary"
                  disabled={saving}
                  onClick={() => updateAccount('refresh-session')}
                >
                  Обновить сессию
                </button>
              )}
              {(connected || expired) && (
                <button
                  className="secondary"
                  disabled={saving}
                  onClick={() => {
                    if (window.confirm('Отключить SoundCloud для всех устройств этого сервера?'))
                      updateAccount('disconnect');
                  }}
                >
                  Отключить
                </button>
              )}
            </div>
          </section>
        )}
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
