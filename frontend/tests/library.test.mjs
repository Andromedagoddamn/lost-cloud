import assert from 'node:assert/strict';
import { test } from 'node:test';
import { loadLibraryTracks } from '../src/lib/api.js';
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
