const readJson = async (response) => {
  if (!response.ok) {
    let message = `Ошибка сервера (${response.status})`;
    try {
      const data = await response.json();
      message = data.detail || data.error || message;
    } catch {
      /* response is not JSON */
    }
    throw new Error(typeof message === 'string' ? message : JSON.stringify(message));
  }
  return response.json();
};
export const request = async (path, options) => readJson(await fetch(path, options));
export const api = (path, method, body) =>
  request(path, {
    method,
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
export const audioUrl = (id, equalizer) =>
  `/api/audio/${encodeURIComponent(id)}${equalizer ? `?eq=${equalizer}` : ''}`;
export const artworkUrl = (id) => `/api/artwork/${encodeURIComponent(id)}`;
export const levelsUrl = (id) => `/api/levels/${encodeURIComponent(id)}`;

export async function loadLibraryTracks(signal) {
  const response = await fetch('/api/tracks/snapshot', { signal });
  if (response.status !== 404) return readJson(response);

  // The installed app may load a newer UI while the archive server is still running older code.
  const pageSize = 200;
  const batchSize = 4;
  const page = (offset) => request(`/api/tracks?offset=${offset}&limit=${pageSize}`, { signal });
  const first = await page(0);
  const items = [...(first.items || [])];
  const total = Number(first.total) || 0;
  for (let offset = pageSize; offset < total; offset += pageSize * batchSize) {
    const pending = [];
    for (let i = 0; i < batchSize && offset + i * pageSize < total; i++) {
      pending.push(page(offset + i * pageSize));
    }
    for (const result of await Promise.all(pending)) items.push(...(result.items || []));
  }
  return { items, total };
}
