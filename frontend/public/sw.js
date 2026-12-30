const SHELL_CACHE = 'lostcloud-shell-v1';
const MEDIA_CACHE = 'lostcloud-media-v1';
const ARTWORK_CACHE = 'lostcloud-artwork-v1';
const SHELL_URL = '/';
const MAX_BLOB_LRU_ENTRIES = 2;

const cachePromises = new Map();
const blobLru = new Map();
const blobInFlight = new Map();
let blobCacheEpoch = 0;
let shellStoreInFlight = null;

function openCache(name) {
  let promise = cachePromises.get(name);
  if (!promise) {
    promise = caches.open(name).catch((error) => {
      cachePromises.delete(name);
      throw error;
    });
    cachePromises.set(name, promise);
  }
  return promise;
}

function normalizeUrl(url) {
  try {
    return new URL(url, self.location.origin).href;
  } catch {
    return String(url);
  }
}

function getBlobLru(key) {
  const entry = blobLru.get(key);
  if (!entry) return null;
  blobLru.delete(key);
  blobLru.set(key, entry);
  return entry;
}

function setBlobLru(key, entry) {
  if (blobLru.has(key)) blobLru.delete(key);
  blobLru.set(key, entry);
  while (blobLru.size > MAX_BLOB_LRU_ENTRIES) {
    const oldestKey = blobLru.keys().next().value;
    blobLru.delete(oldestKey);
  }
}

function invalidateBlobUrls(urls) {
  blobCacheEpoch++;
  if (!Array.isArray(urls)) return;
  for (const url of urls) {
    const key = normalizeUrl(url);
    blobLru.delete(key);
    blobInFlight.delete(key);
  }
}

function clearBlobLru() {
  blobCacheEpoch++;
  blobLru.clear();
  blobInFlight.clear();
}

async function loadCachedBlob(key, cached) {
  const existing = getBlobLru(key);
  if (existing) return existing;
  const pending = blobInFlight.get(key);
  if (pending) return pending;
  const epoch = blobCacheEpoch;
  const promise = cached
    .blob()
    .then((blob) => {
      const entry = {
        blob,
        contentType: blob.type || cached.headers.get('Content-Type') || '',
        size: blob.size,
      };
      if (blobCacheEpoch === epoch) setBlobLru(key, entry);
      return entry;
    })
    .finally(() => {
      if (blobInFlight.get(key) === promise) blobInFlight.delete(key);
    });
  blobInFlight.set(key, promise);
  return promise;
}

function parseRangeSyntax(rangeHeader) {
  // Browsers normally ask for a single byte range for seeking audio.
  const match = /^bytes=(\d*)-(\d*)$/i.exec(rangeHeader.trim());
  if (!match) return { valid: false, start: null, end: null };
  const start = match[1] ? Number(match[1]) : null;
  const end = match[2] ? Number(match[2]) : null;
  if (start === null && end === null) return { valid: false, start: null, end: null };
  if (start === null && end === 0) return { valid: false, start: null, end: null };
  if (start !== null && !Number.isSafeInteger(start))
    return { valid: false, start: null, end: null };
  if (end !== null && !Number.isSafeInteger(end)) return { valid: false, start: null, end: null };
  if (start !== null && end !== null && start > end)
    return { valid: false, start: null, end: null };
  return { valid: true, start, end };
}

function resolveByteRange(parsed, size) {
  if (!parsed.valid || size <= 0) return null;
  let start = parsed.start;
  let end = parsed.end;
  if (start === null) {
    start = Math.max(0, size - end);
    end = size - 1;
  } else if (end === null) {
    end = size - 1;
  } else {
    end = Math.min(end, size - 1);
  }
  if (start >= size || start > end) return null;
  return { start, end };
}

function knownContentLength(response) {
  if (response.headers.has('Content-Encoding')) return null;
  const raw = response.headers.get('Content-Length');
  if (raw === null || !/^\d+$/.test(raw.trim())) return null;
  const length = Number(raw.trim());
  return Number.isSafeInteger(length) ? length : null;
}

function rangeNotSatisfiable(size) {
  return new Response(null, {
    status: 416,
    statusText: 'Range Not Satisfiable',
    headers: { 'Content-Range': `bytes */${size}` },
  });
}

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
  const cache = await openCache(SHELL_CACHE);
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

function scheduleShellStore(response) {
  if (shellStoreInFlight) return shellStoreInFlight;
  const job = storeShell(response)
    .catch(() => {
      /* retain the last complete shell */
    })
    .finally(() => {
      if (shellStoreInFlight === job) shellStoreInFlight = null;
    });
  shellStoreInFlight = job;
  return job;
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

self.addEventListener('message', (event) => {
  const data = event.data;
  if (!data || typeof data !== 'object') return;
  if (data.type === 'CACHE_INVALIDATE') {
    invalidateBlobUrls(data.urls);
  } else if (data.type === 'CACHE_CLEAR') {
    clearBlobLru();
  }
});

async function navigation(event) {
  try {
    // The online shell must reference the current build, even when Safari has
    // an older HTML response in its HTTP cache.
    const response = await fetch(event.request, { cache: 'no-store' });
    if (!response.ok) throw new Error('Navigation unavailable');
    if (shellStoreInFlight) {
      event.waitUntil(shellStoreInFlight);
    } else {
      event.waitUntil(scheduleShellStore(response.clone()));
    }
    return response;
  } catch {
    return (await (await openCache(SHELL_CACHE)).match(SHELL_URL)) || Response.error();
  }
}

async function audioResponse(request) {
  const cache = await openCache(MEDIA_CACHE);
  const key = normalizeUrl(request.url);
  const cached = await cache.match(request.url);
  if (!cached) {
    blobLru.delete(key);
    return fetch(request);
  }
  const range = request.headers.get('Range');
  if (!range) return cached;

  const parsed = parseRangeSyntax(range);
  const lruEntry = getBlobLru(key);
  const knownSize = lruEntry ? lruEntry.size : knownContentLength(cached);

  if (!parsed.valid) {
    const size = knownSize !== null ? knownSize : (await cached.blob()).size;
    return rangeNotSatisfiable(size);
  }
  if (knownSize !== null && !resolveByteRange(parsed, knownSize)) {
    return rangeNotSatisfiable(knownSize);
  }

  const entry = lruEntry || (await loadCachedBlob(key, cached));
  const resolved = resolveByteRange(parsed, entry.size);
  if (!resolved) return rangeNotSatisfiable(entry.size);

  const headers = new Headers(cached.headers);
  headers.set('Accept-Ranges', 'bytes');
  headers.set('Content-Range', `bytes ${resolved.start}-${resolved.end}/${entry.size}`);
  headers.set('Content-Length', String(resolved.end - resolved.start + 1));
  headers.delete('Content-Encoding');
  return new Response(entry.blob.slice(resolved.start, resolved.end + 1, entry.contentType), {
    status: 206,
    statusText: 'Partial Content',
    headers,
  });
}

async function artworkResponse(request) {
  const saved = await (await openCache(MEDIA_CACHE)).match(request);
  if (saved) return saved;
  const cache = await openCache(ARTWORK_CACHE);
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
  const cache = await openCache(SHELL_CACHE);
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
  // OAuth redirects and callback pages must never replace the offline app shell.
  if (request.mode === 'navigate' && url.pathname.startsWith('/api/')) return;
  if (request.mode === 'navigate') {
    event.respondWith(navigation(event));
  } else if (url.pathname.startsWith('/api/audio/')) {
    event.respondWith(audioResponse(request));
  } else if (url.pathname.startsWith('/api/artwork/')) {
    event.respondWith(artworkResponse(request));
  } else if (url.pathname.startsWith('/assets/')) {
    event.respondWith(assetResponse(request));
  }
});
