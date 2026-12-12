const SHELL_CACHE = 'lostcloud-shell-v1';
const MEDIA_CACHE = 'lostcloud-media-v1';
const ARTWORK_CACHE = 'lostcloud-artwork-v1';
const SHELL_URL = '/';

// Keep old hashed assets: an existing offline page may still refer to them.
async function storeShell(response) {
  const html = await response.clone().text();
  const assets = new Set();
  for (const match of html.matchAll(/\b(?:src|href)\s*=\s*["']([^"']+)["']/gi)) {
    const url = new URL(match[1], self.location.origin);
    if (
      url.origin === self.location.origin &&
      (url.pathname.startsWith('/assets/') || /\.(?:js|css)$/.test(url.pathname))
    ) {
      assets.add(url.href);
    }
  }
  const cache = await caches.open(SHELL_CACHE);
  await Promise.all(
    Array.from(assets, async (url) => {
      // Vite includes the content hash in production bundle names.
      if (
        /^\/assets\/[^/]+-[\w-]{8}\.(?:js|css)$/.test(new URL(url).pathname) &&
        (await cache.match(url))
      )
        return;
      const asset = await fetch(url, { cache: 'no-store' });
      if (!asset.ok) throw new Error('App asset unavailable');
      await cache.put(url, asset);
    }),
  );
  // Publish HTML only after every referenced asset was saved successfully.
  await cache.put(SHELL_URL, response);
}

self.addEventListener('install', (event) => {
  event.waitUntil(
    (async () => {
      const response = await fetch(SHELL_URL, { cache: 'no-store' });
      if (!response.ok) throw new Error('App shell unavailable');
      await storeShell(response);
      await self.skipWaiting();
    })(),
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(self.clients.claim());
});

async function navigation(request) {
  try {
    // The online shell must reference the current build, even when Safari has
    // an older HTML response in its HTTP cache.
    const response = await fetch(request, { cache: 'no-store' });
    if (!response.ok) throw new Error('Navigation unavailable');
    try {
      await storeShell(response.clone());
    } catch {
      /* retain the last complete shell */
    }
    return response;
  } catch {
    return (await (await caches.open(SHELL_CACHE)).match(SHELL_URL)) || Response.error();
  }
}

async function audioResponse(request) {
  const cache = await caches.open(MEDIA_CACHE);
  const cached = await cache.match(request.url);
  if (!cached) return fetch(request);
  const range = request.headers.get('Range');
  if (!range) return cached;
  // Browsers normally ask for a single byte range for seeking audio.
  const match = /^bytes=(\d*)-(\d*)$/i.exec(range.trim());
  const blob = await cached.blob();
  const size = blob.size;
  let start = match && match[1] ? Number(match[1]) : null;
  let end = match && match[2] ? Number(match[2]) : null;
  if (match && start === null && end !== null && end > 0) {
    start = Math.max(0, size - end);
    end = size - 1;
  } else if (start !== null && end === null) {
    end = size - 1;
  }
  if (
    !match ||
    start === null ||
    end === null ||
    !Number.isSafeInteger(start) ||
    !Number.isSafeInteger(end) ||
    start >= size ||
    start > end
  ) {
    return new Response(null, { status: 416, headers: { 'Content-Range': `bytes */${size}` } });
  }
  end = Math.min(end, size - 1);
  const headers = new Headers(cached.headers);
  headers.set('Accept-Ranges', 'bytes');
  headers.set('Content-Range', `bytes ${start}-${end}/${size}`);
  headers.set('Content-Length', String(end - start + 1));
  headers.delete('Content-Encoding');
  return new Response(blob.slice(start, end + 1, blob.type), {
    status: 206,
    statusText: 'Partial Content',
    headers,
  });
}

async function artworkResponse(request) {
  const saved = await (await caches.open(MEDIA_CACHE)).match(request);
  if (saved) return saved;
  const cache = await caches.open(ARTWORK_CACHE);
  const cached = await cache.match(request);
  if (cached) return cached;
  const response = await fetch(request);
  if (response.ok) {
    try {
      await cache.put(request, response.clone());
    } catch {
      /* playback and display still work if cache is full */
    }
  }
  return response;
}

async function assetResponse(request) {
  const cache = await caches.open(SHELL_CACHE);
  const cached = await cache.match(request);
  if (cached) return cached;
  const response = await fetch(request);
  if (response.ok) await cache.put(request, response.clone());
  return response;
}

self.addEventListener('fetch', (event) => {
  const request = event.request;
  const url = new URL(request.url);
  if (request.method !== 'GET' || url.origin !== self.location.origin) return;
  if (request.mode === 'navigate') {
    event.respondWith(navigation(request));
  } else if (url.pathname.startsWith('/api/audio/')) {
    event.respondWith(audioResponse(request));
  } else if (url.pathname.startsWith('/api/artwork/')) {
    event.respondWith(artworkResponse(request));
  } else if (url.pathname.startsWith('/assets/')) {
    event.respondWith(assetResponse(request));
  }
});
