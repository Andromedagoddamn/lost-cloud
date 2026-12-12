import { dbRequest } from './lib/offline-db';
import { audioUrl, artworkUrl } from './lib/api';

// Shared names are also used by public/sw.js. Downloaded media is never
// removed by a service-worker update.
const MEDIA_CACHE = 'lostcloud-media-v1';
const pendingSaves = new Map<string, Promise<void>>();

export type OfflineTrack = {
  id: string | number;
  title: string;
  artist: string;
  duration: number;
  artwork_url: string | null;
  downloaded: boolean;
  downloaded_at: string | null;
  added_at?: string | null;
  liked_at?: string | null;
  likes_position?: number | null;
  released_at?: number | null;
  permalink_url: string | null;
  availability?: 'available' | 'unavailable' | 'unliked' | 'unknown';
};

function friendlyError(error: unknown): Error {
  if (
    error instanceof DOMException &&
    (error.name === 'QuotaExceededError' || error.name === 'NS_ERROR_DOM_QUOTA_REACHED')
  ) {
    return new Error('Не удалось сохранить трек: недостаточно места в хранилище браузера.');
  }
  return error instanceof Error ? error : new Error('Не удалось сохранить трек на устройстве.');
}

export async function initOffline(): Promise<void> {
  if (!('serviceWorker' in navigator) || !('caches' in window) || !('indexedDB' in window)) {
    throw new Error('Офлайн-режим недоступен в этом браузере или на этом адресе.');
  }
  const existing = await navigator.serviceWorker.getRegistration('/');
  if (!existing?.active) await navigator.serviceWorker.register('/sw.js');
  else if (navigator.onLine) void existing.update().catch(() => undefined);
  // A failed install leaves ready pending; surface that rather than hanging forever.
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    await Promise.race([
      navigator.serviceWorker.ready,
      new Promise<never>((_, reject) => {
        timer = setTimeout(
          () =>
            reject(
              new Error(
                'Не удалось подготовить офлайн-режим. Проверьте соединение и обновите страницу.',
              ),
            ),
          30000,
        );
      }),
    ]);
  } finally {
    if (timer) clearTimeout(timer);
  }
}

export async function listOfflineTracks(): Promise<OfflineTrack[]> {
  const tracks = await dbRequest<OfflineTrack[]>('readonly', (store) => store.getAll());
  const cache = await caches.open(MEDIA_CACHE);
  if (!tracks.length) return tracks;
  const urls = new Set((await cache.keys()).map((request) => request.url));
  return tracks.filter((track) => urls.has(new URL(audioUrl(track.id), location.origin).href));
}

export async function isTrackOffline(id: string | number): Promise<boolean> {
  const record = await dbRequest<OfflineTrack | undefined>('readonly', (store) =>
    store.get(String(id)),
  );
  if (!record) return false;
  const cache = await caches.open(MEDIA_CACHE);
  return Boolean(await cache.match(audioUrl(id)));
}

export async function saveTrackOffline(track: OfflineTrack): Promise<void> {
  const id = String(track.id);
  const pending = pendingSaves.get(id);
  if (pending) return pending;
  const save = saveTrack(track, id);
  pendingSaves.set(id, save);
  try {
    await save;
  } finally {
    pendingSaves.delete(id);
  }
}

async function saveArtwork(cache: Cache, id: string): Promise<string | undefined> {
  const url = artworkUrl(id);
  try {
    const response = await fetch(url, { cache: 'no-store' });
    if (response.ok) {
      await cache.put(url, response);
      return url;
    }
  } catch (error) {
    // Artwork is optional, but quota exhaustion must roll back the save.
    if (error instanceof DOMException && error.name === 'QuotaExceededError') throw error;
  }
}

async function saveTrack(track: OfflineTrack, id: string): Promise<void> {
  // Do not report a successful save before the application shell is installed.
  await initOffline();
  const cache = await caches.open(MEDIA_CACHE);
  if (await isTrackOffline(id)) return;
  const url = audioUrl(id);
  let storedAudio = false;
  let storedArtwork: string | undefined;
  try {
    const response = await fetch(url, { cache: 'no-store' });
    if (response.status !== 200 || !response.body)
      throw new Error('Не удалось скачать аудио. Проверьте, что трек доступен на сервере.');
    // Cache.put consumes the response stream and resolves only after it is stored.
    const [audio, cover] = await Promise.allSettled([
      cache.put(url, response),
      track.artwork_url ? saveArtwork(cache, id) : undefined,
    ]);
    storedAudio = audio.status === 'fulfilled';
    if (cover.status === 'fulfilled') storedArtwork = cover.value;
    if (audio.status === 'rejected') throw audio.reason;
    if (cover.status === 'rejected') throw cover.reason;
    await dbRequest('readwrite', (store) => store.put({ ...track, id }));
    // Persistent storage is best effort: the browser may refuse the request.
    if (navigator.storage?.persist) void navigator.storage.persist().catch(() => false);
  } catch (error) {
    await Promise.allSettled([
      ...(storedAudio ? [cache.delete(url)] : []),
      ...(storedArtwork ? [cache.delete(storedArtwork)] : []),
    ]);
    throw friendlyError(error);
  }
}

export async function removeTrackOffline(id: string | number): Promise<void> {
  const key = String(id);
  const record = await dbRequest<OfflineTrack | undefined>('readonly', (store) => store.get(key));
  const cache = await caches.open(MEDIA_CACHE);
  // Remove metadata first so a failed/partial removal cannot display a false badge.
  await dbRequest('readwrite', (store) => store.delete(key));
  await cache.delete(audioUrl(key));
  if (record?.artwork_url) {
    const artwork = new URL(artworkUrl(key), location.origin);
    await cache.delete(artwork.href);
  }
}
