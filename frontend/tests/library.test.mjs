import assert from 'node:assert/strict';
import { test } from 'node:test';
import { loadLibraryTracks } from '../src/lib/api.js';
import { createDateTimeFormat, dateTime } from '../src/lib/format.js';
import { selectTracks } from '../src/lib/library.js';
import { readPreferences } from '../src/lib/preferences.js';

const tracks = [
  {
    id: '1',
    duration: 200,
    downloaded: true,
    downloaded_at: '2026-01-01',
    availability: 'available',
  },
  { id: '2', duration: null, downloaded: false, availability: 'unliked' },
  { id: '3', duration: 100, downloaded: true, downloaded_at: '2026-02-01' },
];
const select = (options = {}) =>
  selectTracks({
    tracks,
    view: 'library',
    searchTracks: () => tracks,
    searchOffline: () => [],
    deferredQuery: '',
    offlineIds: new Set(['3']),
    storageFilter: 'all',
    availabilityFilter: 'all',
    durationFilter: 'all',
    sort: 'downloaded',
    ...options,
  });
const ids = (items) => items.map((item) => item.id);

test('Loads the snapshot in one request and uses pages with older servers', async (t) => {
  const saved = Array.from({ length: 201 }, (_, index) => ({ id: String(index) }));
  const snapshot = { items: saved, total: saved.length };
  let hasSnapshot = true;
  const fetch = t.mock.method(globalThis, 'fetch', async (path) => {
    const url = new URL(path, 'http://localhost');
    if (url.pathname === '/api/tracks/snapshot')
      return hasSnapshot ? Response.json(snapshot) : new Response(null, { status: 404 });
    const start = Number(url.searchParams.get('offset'));
    return Response.json({ items: saved.slice(start, start + 200), total: saved.length });
  });

  assert.deepEqual(await loadLibraryTracks(), snapshot);
  assert.equal(fetch.mock.callCount(), 1);

  hasSnapshot = false;
  fetch.mock.resetCalls();
  assert.deepEqual(await loadLibraryTracks(), snapshot);
  assert.equal(fetch.mock.callCount(), 3);
});

test('Likes uses saved positions, keeps local saves on top, and places unknown history after', () => {
  const ranked = [
    { ...tracks[0], likes_position: 2 },
    tracks[2],
    { ...tracks[1], likes_position: 1 },
    { id: 'first', likes_position: 0 },
    { id: 'local-old', local_only: 1, added_at: '2026-03-01' },
    { id: 'local-new', local_only: 1, added_at: '2026-04-01' },
  ];
  assert.deepEqual(ids(select({ sort: 'likes', searchTracks: () => ranked })), [
    'local-new',
    'local-old',
    'first',
    '2',
    '1',
    '3',
  ]);
  const offline = [
    { id: '1', likes_position: 0 },
    { id: '2', likes_position: 4 },
  ];
  assert.deepEqual(
    ids(select({ tracks: ranked, sort: 'likes', view: 'offline', searchOffline: () => offline })),
    ['2', '1'],
  );
});

test('sorting preserves the source queue and puts unknown durations last', () => {
  assert.deepEqual(ids(select({ sort: 'shortest' })), ['3', '1', '2']);
  assert.deepEqual(ids(select({ sort: 'longest' })), ['1', '3', '2']);
  assert.deepEqual(ids(select()), ['3', '1', '2']);
  assert.deepEqual(ids(tracks), ['1', '2', '3']);
});

test('search results use the selected sort and offline metadata keeps snapshot semantics', () => {
  assert.deepEqual(ids(select({ deferredQuery: 'ranked' })), ['3', '1', '2']);
  const offline = [
    { id: '1', availability: 'unavailable' },
    { id: '9', availability: 'unliked' },
  ];
  const result = select({ view: 'offline', searchOffline: () => offline });
  assert.equal(result[0].availability, 'available');
  assert.equal(result[0].availabilitySnapshot, false);
  assert.equal(result[1].availability, 'unliked');
  assert.equal(result[1].availabilitySnapshot, true);
  assert.equal(offline[0].availability, 'unavailable');
});

test('storage, availability and duration filters combine', () => {
  assert.deepEqual(ids(select({ storageFilter: 'device', durationFilter: 'short' })), ['3']);
  assert.deepEqual(ids(select({ storageFilter: 'missing' })), ['2']);
  assert.deepEqual(ids(select({ availabilityFilter: 'unknown' })), ['3']);
  assert.deepEqual(ids(select({ durationFilter: 'medium' })), ['1']);
});

test('preferences tolerate unavailable storage, malformed JSON and null', () => {
  const previous = globalThis.localStorage;
  try {
    for (const value of ['null', '[]', 'false', 'broken']) {
      globalThis.localStorage = { getItem: () => value };
      assert.deepEqual(readPreferences('test'), {});
    }
    globalThis.localStorage = {
      getItem: () => {
        throw new Error('disabled');
      },
    };
    assert.deepEqual(readPreferences('test'), {});
    globalThis.localStorage = { getItem: () => '{"volume":0.5}' };
    assert.deepEqual(readPreferences('test'), { volume: 0.5 });
  } finally {
    if (previous === undefined) delete globalThis.localStorage;
    else globalThis.localStorage = previous;
  }
});

test('dateTime reuses singleton Intl.DateTimeFormat and preserves formatting', () => {
  const f1 = createDateTimeFormat();
  const f2 = createDateTimeFormat();
  assert.equal(f1, f2);
  assert.equal(dateTime(''), 'ещё не было');
  assert.equal(dateTime(null), 'ещё не было');
  assert.equal(dateTime('not-a-date'), 'not-a-date');
  const iso = '2026-03-15T14:30:00Z';
  assert.equal(dateTime(iso), f1.format(new Date(iso)));
  assert.equal(dateTime(iso, null), f1.format(new Date(iso)));
});

test('timestamp sort caches parsed values and preserves tie-breaking for downloaded and likes', () => {
  const list = [
    { id: 'a', downloaded_at: '2026-01-01T00:00:00Z', likes_position: 1, liked_at: '2026-01-02Z' },
    { id: 'b', downloaded_at: '2026-01-01T00:00:00Z', likes_position: 1, liked_at: '2026-01-05Z' },
    { id: 'c', downloaded_at: null, added_at: '2026-02-01T00:00:00Z' },
    { id: 'd', downloaded_at: 'invalid', added_at: '2026-03-01T00:00:00Z' },
    { id: 'e', downloaded_at: '2026-05-01T00:00:00Z', local_only: true, added_at: '2026-01-10Z' },
    { id: 'f', downloaded_at: '2026-04-01T00:00:00Z', local_only: true, added_at: '2026-01-20Z' },
  ];
  const byDownloaded = select({ tracks: list, searchTracks: () => list, sort: 'downloaded' });
  assert.deepEqual(ids(byDownloaded), ['e', 'f', 'a', 'b', 'c', 'd']);
  const byDownloadedAgain = select({ tracks: list, searchTracks: () => list, sort: 'downloaded' });
  assert.deepEqual(ids(byDownloadedAgain), ['e', 'f', 'a', 'b', 'c', 'd']);

  const byLikes = select({ tracks: list, searchTracks: () => list, sort: 'likes' });
  assert.deepEqual(ids(byLikes), ['f', 'e', 'b', 'a', 'd', 'c']);
  const byLikesAgain = select({ tracks: list, searchTracks: () => list, sort: 'likes' });
  assert.deepEqual(ids(byLikesAgain), ['f', 'e', 'b', 'a', 'd', 'c']);

  // Verify storageFilter === 'all' does not touch offlineIds
  let touched = false;
  const guardSet = {
    has() {
      touched = true;
      return false;
    },
  };
  select({ tracks: list, searchTracks: () => list, offlineIds: guardSet, storageFilter: 'all' });
  assert.equal(touched, false);
});

test('search worker indexes datasets, transfers Int32Array indices, and handles missing-index', async () => {
  const posted = [];
  const prevSelf = globalThis.self;
  const mockSelf = {
    postMessage(data, transfer) {
      posted.push({ data, transfer });
    },
    onmessage: null,
  };
  globalThis.self = mockSelf;
  try {
    await import('../src/workers/search.worker.js');
    assert.equal(typeof mockSelf.onmessage, 'function');

    // Missing index returns missing-index without throwing
    mockSelf.onmessage({ data: { type: 'search', requestId: 1, datasetId: 99, query: 'sky' } });
    assert.deepEqual(posted.pop().data, {
      type: 'missing-index',
      requestId: 1,
      datasetId: 99,
    });

    // Index dataset 1 and search with typo + transliteration
    mockSelf.onmessage({
      data: {
        type: 'index',
        datasetId: 1,
        titles: ['Sky', 'Hello', 'Гармония'],
        artists: ['Playboi Carti', 'Adele', 'Тест'],
      },
    });
    mockSelf.onmessage({
      data: { type: 'search', requestId: 2, datasetId: 1, query: 'плейбой карти' },
    });
    const reply = posted.pop();
    assert.equal(reply.data.type, 'result');
    assert.equal(reply.data.requestId, 2);
    assert.equal(reply.data.datasetId, 1);
    assert.ok(reply.data.indices instanceof Int32Array);
    assert.deepEqual(Array.from(reply.data.indices), [0]);
    assert.equal(reply.transfer[0], reply.data.indices.buffer);

    // LRU 2-slot eviction: indexing datasets 2 and 3 evicts dataset 1
    mockSelf.onmessage({
      data: { type: 'index', datasetId: 2, titles: ['Alpha'], artists: ['One'] },
    });
    mockSelf.onmessage({
      data: { type: 'index', datasetId: 3, titles: ['Beta'], artists: ['Two'] },
    });
    mockSelf.onmessage({
      data: { type: 'search', requestId: 3, datasetId: 1, query: 'sky' },
    });
    assert.equal(posted.pop().data.type, 'missing-index');
  } finally {
    if (prevSelf === undefined) delete globalThis.self;
    else globalThis.self = prevSelf;
  }
});
