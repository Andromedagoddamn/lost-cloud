// Amplitude envelope loading, percentile normalisation, bounded LRU caching,
// and capped exponential backoff retry helpers for CloudscapeVisualizer.

// The backend's amplitude envelope: 25 samples per second, 8-bit absolute
// amplitude (the same data the old three-bar beat indicator drew from).
export const ENVELOPE_RATE = 25;
export const ENVELOPE_CACHE_LIMIT = 32;
export const ENVELOPE_RETRY_BASE_MS = 2000;
export const ENVELOPE_MAX_RETRIES = 3;

// Reused 256-bin histogram so peak computation allocates zero heap memory.
const HISTOGRAM = new Uint32Array(256);

// Exact O(N) 98th percentile over 8-bit samples (matches sorting a copy of
// `data` ascending and taking `Math.max(1, sorted[Math.floor((n - 1) * 0.98)])`).
export function computeEnvelopePeak(data) {
  const length = data.length;
  if (!length) return 0;
  HISTOGRAM.fill(0);
  for (let i = 0; i < length; i++) {
    HISTOGRAM[data[i]] += 1;
  }
  const target = Math.floor((length - 1) * 0.98);
  let cumulative = 0;
  for (let value = 0; value < 256; value++) {
    cumulative += HISTOGRAM[value];
    if (cumulative > target) {
      return Math.max(1, value);
    }
  }
  return 1;
}

export function createLruCache(maxSize = ENVELOPE_CACHE_LIMIT) {
  const entries = new Map();
  return {
    get(key) {
      if (!entries.has(key)) return undefined;
      const value = entries.get(key);
      entries.delete(key);
      entries.set(key, value);
      return value;
    },
    set(key, value) {
      if (entries.has(key)) entries.delete(key);
      entries.set(key, value);
      while (entries.size > maxSize) {
        const oldest = entries.keys().next().value;
        entries.delete(oldest);
      }
    },
    has(key) {
      return entries.has(key);
    },
    delete(key) {
      return entries.delete(key);
    },
    clear() {
      entries.clear();
    },
    keys() {
      return Array.from(entries.keys());
    },
    get size() {
      return entries.size;
    },
  };
}

// Exponential backoff (2s -> 4s -> 8s -> null) capped at `maxRetries` retries.
export function getEnvelopeRetryDelay(
  failureCount,
  { baseDelayMs = ENVELOPE_RETRY_BASE_MS, maxRetries = ENVELOPE_MAX_RETRIES } = {},
) {
  if (failureCount <= 0 || failureCount > maxRetries) return null;
  return baseDelayMs * 2 ** (failureCount - 1);
}

export function createEnvelopeLoader({
  fetchImpl = (...args) => fetch(...args),
  urlForTrack,
  maxEntries = ENVELOPE_CACHE_LIMIT,
  baseDelayMs = ENVELOPE_RETRY_BASE_MS,
  maxRetries = ENVELOPE_MAX_RETRIES,
} = {}) {
  const cache = createLruCache(maxEntries);
  const failures = createLruCache(maxEntries);

  function getFailureCount(trackId) {
    return failures.get(String(trackId)) || 0;
  }

  function nextRetryDelay(trackId) {
    return getEnvelopeRetryDelay(getFailureCount(trackId), { baseDelayMs, maxRetries });
  }

  function load(trackId) {
    const key = String(trackId);
    const cached = cache.get(key);
    if (cached) return cached;
    if ((failures.get(key) || 0) > maxRetries) {
      return Promise.resolve(null);
    }

    const pending = fetchImpl(urlForTrack(key))
      .then((response) => {
        if (!response.ok) throw new Error(`levels ${response.status}`);
        return response.arrayBuffer();
      })
      .then((buffer) => {
        const data = new Uint8Array(buffer);
        if (!data.length) {
          cache.delete(key);
          failures.set(key, (failures.get(key) || 0) + 1);
          return null;
        }
        failures.delete(key);
        const peak = computeEnvelopePeak(data);
        return { data, peak };
      })
      .catch(() => {
        cache.delete(key);
        failures.set(key, (failures.get(key) || 0) + 1);
        return null;
      });

    cache.set(key, pending);
    return pending;
  }

  return {
    load,
    nextRetryDelay,
    getFailureCount,
    get cacheSize() {
      return cache.size;
    },
    clear() {
      cache.clear();
      failures.clear();
    },
  };
}
