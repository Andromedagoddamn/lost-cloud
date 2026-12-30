import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { afterEach, describe, test } from 'node:test';
import vm from 'node:vm';
import { dbRequest } from '../src/lib/offline-db.ts';

function createFakeIndexedDB() {
  const storeData = new Map();
  const state = {
    openCount: 0,
    closeCount: 0,
    txCount: 0,
    txModes: [],
    lastDb: null,
    nextOpenBehavior: 'success', // 'success' | 'error' | 'blocked'
    throwNextTx: false,
  };

  function makeDb() {
    const db = {
      closed: false,
      onclose: null,
      onabort: null,
      onversionchange: null,
      objectStoreNames: {
        contains: () => true,
      },
      createObjectStore: () => ({}),
      close() {
        if (!this.closed) {
          this.closed = true;
          state.closeCount++;
        }
      },
      transaction(_storeName, mode) {
        if (state.throwNextTx) {
          state.throwNextTx = false;
          throw new DOMException('The database connection is closing.', 'InvalidStateError');
        }
        state.txCount++;
        state.txModes.push(mode);
        const tx = {
          oncomplete: null,
          onabort: null,
          onerror: null,
          error: null,
          objectStore() {
            const ops = [];
            const scheduleComplete = () => {
              if (ops.length === 1) {
                queueMicrotask(() => {
                  for (const fn of ops) fn();
                  tx.oncomplete?.();
                });
              }
            };
            return {
              get(key) {
                const req = { result: undefined, error: null };
                ops.push(() => {
                  req.result = storeData.get(key);
                });
                scheduleComplete();
                return req;
              },
              getAll() {
                const req = { result: undefined, error: null };
                ops.push(() => {
                  req.result = Array.from(storeData.values());
                });
                scheduleComplete();
                return req;
              },
              put(value) {
                const req = { result: value.id, error: null };
                ops.push(() => {
                  storeData.set(value.id, value);
                });
                scheduleComplete();
                return req;
              },
              delete(key) {
                const req = { result: undefined, error: null };
                ops.push(() => {
                  storeData.delete(key);
                });
                scheduleComplete();
                return req;
              },
            };
          },
        };
        return tx;
      },
    };
    state.lastDb = db;
    return db;
  }

  const fakeIDB = {
    open() {
      state.openCount++;
      const behavior = state.nextOpenBehavior;
      state.nextOpenBehavior = 'success';
      const request = {
        result: null,
        error: null,
        onupgradeneeded: null,
        onsuccess: null,
        onerror: null,
        onblocked: null,
      };
      queueMicrotask(() => {
        if (behavior === 'error') {
          request.error = new Error('IDB open failed');
          request.onerror?.();
          return;
        }
        if (behavior === 'blocked') {
          request.onblocked?.();
          return;
        }
        request.result = makeDb();
        request.onsuccess?.();
      });
      return request;
    },
  };

  return { fakeIDB, state, storeData };
}

describe('offline-db singleton IDBDatabase', () => {
  const originalIDB = globalThis.indexedDB;
  let currentFake = null;

  afterEach(() => {
    currentFake?.state.lastDb?.onclose?.();
    currentFake = null;
    if (originalIDB === undefined) delete globalThis.indexedDB;
    else globalThis.indexedDB = originalIDB;
  });

  test('reuses a single IDBDatabase across sequential and concurrent requests without closing', async () => {
    currentFake = createFakeIndexedDB();
    globalThis.indexedDB = currentFake.fakeIDB;

    await dbRequest('readwrite', (store) => store.put({ id: '1', title: 'Track 1' }));
    const [a, b] = await Promise.all([
      dbRequest('readonly', (store) => store.get('1')),
      dbRequest('readonly', (store) => store.getAll()),
    ]);
    assert.equal(a.title, 'Track 1');
    assert.equal(b.length, 1);
    assert.equal(currentFake.state.openCount, 1);
    assert.equal(currentFake.state.closeCount, 0);
  });

  test('resets singleton cache on onclose, onversionchange, and onabort', async () => {
    currentFake = createFakeIndexedDB();
    globalThis.indexedDB = currentFake.fakeIDB;

    await dbRequest('readonly', (store) => store.getAll());
    assert.equal(currentFake.state.openCount, 1);

    // onclose clears cached connection
    currentFake.state.lastDb.onclose();
    await dbRequest('readonly', (store) => store.getAll());
    assert.equal(currentFake.state.openCount, 2);

    // onversionchange clears cached connection and closes handle
    const beforeVersionChange = currentFake.state.lastDb;
    beforeVersionChange.onversionchange();
    assert.equal(beforeVersionChange.closed, true);
    await dbRequest('readonly', (store) => store.getAll());
    assert.equal(currentFake.state.openCount, 3);

    // onabort clears cached connection
    currentFake.state.lastDb.onabort();
    await dbRequest('readonly', (store) => store.getAll());
    assert.equal(currentFake.state.openCount, 4);
  });

  test('clears singleton cache on open failure and retries cleanly when transaction throws', async () => {
    currentFake = createFakeIndexedDB();
    globalThis.indexedDB = currentFake.fakeIDB;

    currentFake.state.nextOpenBehavior = 'error';
    await assert.rejects(() => dbRequest('readonly', (store) => store.getAll()), /IDB open failed/);
    assert.equal(currentFake.state.openCount, 1);

    currentFake.state.nextOpenBehavior = 'blocked';
    await assert.rejects(
      () => dbRequest('readonly', (store) => store.getAll()),
      /закройте другие вкладки/,
    );
    assert.equal(currentFake.state.openCount, 2);

    // Next open recovers cleanly
    await dbRequest('readwrite', (store) => store.put({ id: '2', title: 'Track 2' }));
    assert.equal(currentFake.state.openCount, 3);

    // If cached handle throws on transaction(), resets and retries once
    currentFake.state.throwNextTx = true;
    const item = await dbRequest('readonly', (store) => store.get('2'));
    assert.equal(item.title, 'Track 2');
    assert.equal(currentFake.state.openCount, 4);
  });

  test('supports combined get + delete in one readwrite transaction', async () => {
    currentFake = createFakeIndexedDB();
    globalThis.indexedDB = currentFake.fakeIDB;

    await dbRequest('readwrite', (store) => store.put({ id: '9', artwork_url: '/api/artwork/9' }));
    const txBefore = currentFake.state.txCount;

    const removed = await dbRequest('readwrite', (store) => {
      const getReq = store.get('9');
      store.delete('9');
      return getReq;
    });
    assert.equal(removed.id, '9');
    assert.equal(removed.artwork_url, '/api/artwork/9');
    assert.equal(currentFake.state.txCount - txBefore, 1);
    assert.equal(await dbRequest('readonly', (store) => store.get('9')), undefined);
  });
});

async function loadServiceWorkerHarness() {
  const swSource = await readFile(new URL('../public/sw.js', import.meta.url), 'utf8');
  const listeners = new Map();
  const cacheStores = new Map();
  const cacheOpenCounts = new Map();
  const fetchCalls = [];
  let fetchHandler = async () => new Response('network', { status: 200 });

  function getOrCreateCache(name) {
    if (!cacheStores.has(name)) cacheStores.set(name, new Map());
    const map = cacheStores.get(name);
    return {
      async match(requestOrUrl) {
        const key = new URL(
          typeof requestOrUrl === 'string' ? requestOrUrl : requestOrUrl.url,
          'https://lostcloud.test',
        ).href;
        return map.get(key);
      },
      async put(requestOrUrl, response) {
        const key = new URL(
          typeof requestOrUrl === 'string' ? requestOrUrl : requestOrUrl.url,
          'https://lostcloud.test',
        ).href;
        map.set(key, response);
      },
      async delete(requestOrUrl) {
        const key = new URL(
          typeof requestOrUrl === 'string' ? requestOrUrl : requestOrUrl.url,
          'https://lostcloud.test',
        ).href;
        return map.delete(key);
      },
    };
  }

  const caches = {
    async open(name) {
      cacheOpenCounts.set(name, (cacheOpenCounts.get(name) || 0) + 1);
      return getOrCreateCache(name);
    },
  };

  const self = {
    location: new URL('https://lostcloud.test/sw.js'),
    addEventListener(type, fn) {
      if (!listeners.has(type)) listeners.set(type, []);
      listeners.get(type).push(fn);
    },
    skipWaiting: async () => undefined,
    clients: { claim: async () => undefined },
  };

  const context = vm.createContext({
    self,
    caches,
    fetch: async (input, init) => {
      const url = typeof input === 'string' ? input : input.url;
      fetchCalls.push({ url, init });
      return fetchHandler(input, init);
    },
    Response,
    Request,
    Headers,
    URL,
    Blob,
    Map,
    Set,
    Array,
    Number,
    Math,
    Promise,
    Error,
    Object,
    String,
  });

  vm.runInContext(swSource, context, { filename: 'public/sw.js' });

  function makeCachedAudio(bytes, { includeContentLength = true, contentType = 'audio/wav' } = {}) {
    let blobCalls = 0;
    const headers = new Headers({ 'Content-Type': contentType });
    if (includeContentLength) headers.set('Content-Length', String(bytes.length));
    const entry = {
      headers,
      async blob() {
        blobCalls++;
        return new Blob([bytes], { type: contentType });
      },
      get blobCalls() {
        return blobCalls;
      },
    };
    return entry;
  }

  async function dispatchFetch(url, { headers = {}, mode = 'cors' } = {}) {
    const request = {
      url: new URL(url, 'https://lostcloud.test').href,
      method: 'GET',
      mode,
      headers: new Headers(headers),
    };
    let responsePromise = null;
    const waitUntilPromises = [];
    const event = {
      request,
      respondWith(promise) {
        responsePromise = promise;
      },
      waitUntil(promise) {
        waitUntilPromises.push(promise);
      },
    };
    for (const fn of listeners.get('fetch') || []) fn(event);
    const response = await responsePromise;
    return { response, waitUntilPromises };
  }

  function dispatchMessage(data) {
    for (const fn of listeners.get('message') || []) fn({ data });
  }

  function setFetchHandler(fn) {
    fetchHandler = fn;
  }

  return {
    cacheStores,
    cacheOpenCounts,
    fetchCalls,
    getOrCreateCache,
    makeCachedAudio,
    dispatchFetch,
    dispatchMessage,
    setFetchHandler,
  };
}

describe('sw.js Range handling, Blob LRU, invalidation, hoisting, and non-blocking navigation', () => {
  test('hoists caches.open promises per cache name', async () => {
    const sw = await loadServiceWorkerHarness();
    const media = sw.getOrCreateCache('lostcloud-media-v1');
    const bytes = Uint8Array.from({ length: 100 }, (_, i) => i);
    await media.put('/api/audio/1', sw.makeCachedAudio(bytes));

    await sw.dispatchFetch('/api/audio/1', { headers: { Range: 'bytes=0-9' } });
    await sw.dispatchFetch('/api/audio/1', { headers: { Range: 'bytes=10-19' } });
    await sw.dispatchFetch('/api/audio/1', { headers: { Range: 'bytes=20-29' } });

    assert.equal(sw.cacheOpenCounts.get('lostcloud-media-v1'), 1);
  });

  test('validates Range syntax and bounds with exact 206/416 without reading body on invalid Range', async () => {
    const sw = await loadServiceWorkerHarness();
    const media = sw.getOrCreateCache('lostcloud-media-v1');
    const bytes = Uint8Array.from({ length: 100 }, (_, i) => i);
    const cached = sw.makeCachedAudio(bytes);
    await media.put('/api/audio/1', cached);

    // Malformed & out-of-bounds ranges must return 416 with Content-Range: bytes */100
    // BEFORE reading cached.blob().
    for (const badRange of [
      'bytes=abc-def',
      'bytes=-',
      'bytes=-0',
      'bytes=50-10',
      'items=0-5',
      'bytes=0-1, 2-3',
      'bytes=100-',
      'bytes=999999-',
    ]) {
      const { response } = await sw.dispatchFetch('/api/audio/1', { headers: { Range: badRange } });
      assert.equal(response.status, 416, `expected 416 for ${badRange}`);
      assert.equal(response.headers.get('Content-Range'), 'bytes */100');
    }
    assert.equal(cached.blobCalls, 0, 'invalid/out-of-bounds ranges should not read cached.blob()');

    // Valid ranges: closed, open-ended, clamped end, suffix, oversized suffix
    const part = await sw.dispatchFetch('/api/audio/1', { headers: { Range: 'bytes=10-19' } });
    assert.equal(part.response.status, 206);
    assert.equal(part.response.headers.get('Content-Range'), 'bytes 10-19/100');
    assert.equal(part.response.headers.get('Content-Length'), '10');
    assert.equal(part.response.headers.get('Accept-Ranges'), 'bytes');
    assert.deepEqual(
      [...new Uint8Array(await part.response.arrayBuffer())],
      [...bytes.slice(10, 20)],
    );

    const open = await sw.dispatchFetch('/api/audio/1', { headers: { Range: 'bytes=90-' } });
    assert.equal(open.response.status, 206);
    assert.equal(open.response.headers.get('Content-Range'), 'bytes 90-99/100');
    assert.deepEqual([...new Uint8Array(await open.response.arrayBuffer())], [...bytes.slice(90)]);

    const clamped = await sw.dispatchFetch('/api/audio/1', { headers: { Range: 'bytes=95-500' } });
    assert.equal(clamped.response.status, 206);
    assert.equal(clamped.response.headers.get('Content-Range'), 'bytes 95-99/100');

    const suffix = await sw.dispatchFetch('/api/audio/1', { headers: { Range: 'bytes=-5' } });
    assert.equal(suffix.response.status, 206);
    assert.equal(suffix.response.headers.get('Content-Range'), 'bytes 95-99/100');
    assert.deepEqual(
      [...new Uint8Array(await suffix.response.arrayBuffer())],
      [...bytes.slice(-5)],
    );

    const bigSuffix = await sw.dispatchFetch('/api/audio/1', { headers: { Range: 'bytes=-500' } });
    assert.equal(bigSuffix.response.status, 206);
    assert.equal(bigSuffix.response.headers.get('Content-Range'), 'bytes 0-99/100');

    // All 5 valid Range requests shared the single cached Blob!
    assert.equal(cached.blobCalls, 1);

    // Without Content-Length header, invalid Range still preserves exact Content-Range: bytes */<size>
    const noLength = sw.makeCachedAudio(bytes, { includeContentLength: false });
    await media.put('/api/audio/no-len', noLength);
    const badNoLen = await sw.dispatchFetch('/api/audio/no-len', {
      headers: { Range: 'bytes=50-10' },
    });
    assert.equal(badNoLen.response.status, 416);
    assert.equal(badNoLen.response.headers.get('Content-Range'), 'bytes */100');
  });

  test('enforces bounded 2-entry Blob LRU and evicts on CACHE_INVALIDATE and CACHE_CLEAR', async () => {
    const sw = await loadServiceWorkerHarness();
    const media = sw.getOrCreateCache('lostcloud-media-v1');

    const t1 = sw.makeCachedAudio(Uint8Array.from({ length: 32 }, () => 1));
    const t2 = sw.makeCachedAudio(Uint8Array.from({ length: 32 }, () => 2));
    const t3 = sw.makeCachedAudio(Uint8Array.from({ length: 32 }, () => 3));
    await media.put('/api/audio/1', t1);
    await media.put('/api/audio/2', t2);
    await media.put('/api/audio/3', t3);

    // Load 1, load 2, touch 1 (so 2 is LRU), then load 3 -> evicts 2
    await sw.dispatchFetch('/api/audio/1', { headers: { Range: 'bytes=0-3' } });
    await sw.dispatchFetch('/api/audio/2', { headers: { Range: 'bytes=0-3' } });
    await sw.dispatchFetch('/api/audio/1', { headers: { Range: 'bytes=4-7' } });
    await sw.dispatchFetch('/api/audio/3', { headers: { Range: 'bytes=0-3' } });

    assert.equal(t1.blobCalls, 1);
    assert.equal(t2.blobCalls, 1);
    assert.equal(t3.blobCalls, 1);

    // Track 1 is still hot in LRU; track 2 was evicted and must re-read
    await sw.dispatchFetch('/api/audio/1', { headers: { Range: 'bytes=8-11' } });
    assert.equal(t1.blobCalls, 1);

    await sw.dispatchFetch('/api/audio/2', { headers: { Range: 'bytes=0-3' } });
    assert.equal(t2.blobCalls, 2);

    // Overwrite track 1 in Cache Storage and send CACHE_INVALIDATE -> never serves stale bytes
    const t1Fresh = sw.makeCachedAudio(Uint8Array.from({ length: 32 }, () => 9));
    await media.put('/api/audio/1', t1Fresh);
    sw.dispatchMessage({ type: 'CACHE_INVALIDATE', urls: ['/api/audio/1'] });

    const freshRes = await sw.dispatchFetch('/api/audio/1', { headers: { Range: 'bytes=0-3' } });
    assert.deepEqual([...new Uint8Array(await freshRes.response.arrayBuffer())], [9, 9, 9, 9]);
    assert.equal(t1Fresh.blobCalls, 1);

    // CACHE_CLEAR evicts all entries
    sw.dispatchMessage({ type: 'CACHE_CLEAR' });
    await sw.dispatchFetch('/api/audio/1', { headers: { Range: 'bytes=0-3' } });
    assert.equal(t1Fresh.blobCalls, 2);
  });

  test('navigation returns HTML immediately without blocking on storeShell and deduplicates concurrent updates', async () => {
    const sw = await loadServiceWorkerHarness();
    let releaseAsset;
    const assetGate = new Promise((resolve) => {
      releaseAsset = resolve;
    });
    let assetFetchCount = 0;

    sw.setFetchHandler(async (input) => {
      const url = new URL(typeof input === 'string' ? input : input.url, 'https://lostcloud.test');
      if (url.pathname === '/') {
        return new Response('<html><script src="/assets/app-12345678.js"></script></html>', {
          status: 200,
          headers: { 'Content-Type': 'text/html' },
        });
      }
      if (url.pathname === '/assets/app-12345678.js') {
        assetFetchCount++;
        await assetGate;
        return new Response('console.log("ok")', {
          status: 200,
          headers: { 'Content-Type': 'text/javascript' },
        });
      }
      return new Response('not found', { status: 404 });
    });

    // Both navigations resolve immediately even while asset fetch is blocked
    const nav1 = await sw.dispatchFetch('/', { mode: 'navigate' });
    assert.equal(nav1.response.status, 200);
    assert.equal(nav1.waitUntilPromises.length, 1);

    const nav2 = await sw.dispatchFetch('/', { mode: 'navigate' });
    assert.equal(nav2.response.status, 200);
    assert.equal(nav2.waitUntilPromises.length, 1);
    assert.equal(nav2.waitUntilPromises[0], nav1.waitUntilPromises[0]);

    // Release asset fetch and await background waitUntil
    releaseAsset();
    await Promise.all(nav1.waitUntilPromises);
    assert.equal(assetFetchCount, 1, 'concurrent navigations must deduplicate storeShell');
    assert.ok(await sw.getOrCreateCache('lostcloud-shell-v1').match('/'));
  });
});
