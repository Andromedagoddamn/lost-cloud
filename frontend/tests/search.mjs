import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { makeSearch } from '../src/search.js';
import { SearchEngine } from '../src/lib/search-engine.js';

const fixture = JSON.parse(
  readFileSync(new URL('./fixtures/search-parity.json', import.meta.url), 'utf8'),
);
const find = makeSearch(fixture.tracks);

// Verify buildFromColumns (used by search.worker.js) matches makeSearch identically.
const columnEngine = new SearchEngine();
columnEngine.buildFromColumns(
  fixture.tracks.map((t) => t.title),
  fixture.tracks.map((t) => t.artist),
);

for (const tc of fixture.cases) {
  const hits = find(tc.query);
  const colIndices = columnEngine.searchIndices(tc.query);
  const colHits =
    colIndices === null ? fixture.tracks : Array.from(colIndices, (i) => fixture.tracks[i]);
  assert.deepEqual(
    colHits.map((t) => t.id),
    hits.map((t) => t.id),
    `columnEngine parity: ${tc.name} (${tc.query})`,
  );

  if (tc.expectAll) {
    assert.equal(hits.length, fixture.tracks.length, `${tc.name} (${tc.query})`);
  }
  if (tc.expectFirstId !== undefined) {
    assert.equal(hits[0]?.id, tc.expectFirstId, `${tc.name} (${tc.query})`);
  }
  if (tc.expectIds !== undefined) {
    assert.deepEqual(
      hits.map((track) => track.id),
      tc.expectIds,
      `${tc.name} (${tc.query})`,
    );
  }
  if (tc.expectNonEmpty) {
    assert.ok(hits.length > 0, `${tc.name} (${tc.query})`);
  }
}

// Extended engine edge-case assertions
const extraTracks = [
  { id: 'e1', title: 'Supercalifragilisticexpialidocious', artist: 'LongWord' },
  { id: 'e2', title: 'Ёлка в лесу', artist: 'Кино' },
  { id: 'e3', title: 'Елка зимой', artist: 'Сплин' },
  { id: 'e4', title: '東京 Remix', artist: '星' },
  { id: 'e5', title: 'Sample Remix', artist: 'Other' },
  { id: 'e6', title: 'Night Drive', artist: 'Kavinsky' },
  { id: 'e7', title: 'Nights Driven', artist: 'Other' },
  { id: 'e8', title: 'Моя любовь', artist: 'Тест' },
  { id: 'e9', title: 'Café del Mar', artist: 'José' },
];
const findExtra = makeSearch(extraTracks);

// Long single word > 32 chars with typos (DP fallback)
assert.equal(findExtra('Supercalifraglisticexpialidocius')[0]?.id, 'e1');

// ё/Ё folding equivalence
const elkaIds = findExtra('елка').map((t) => t.id);
const yolkaIds = findExtra('ёлка').map((t) => t.id);
assert.deepEqual(elkaIds.slice(0, 2), ['e2', 'e3']);
assert.deepEqual(yolkaIds, elkaIds);

// Mixed CJK + ASCII query must not drop the CJK token
assert.deepEqual(
  findExtra('東京 remix').map((t) => t.id),
  ['e4'],
);
assert.deepEqual(
  findExtra('京都 remix').map((t) => t.id),
  [],
);

// Exact-match boost ranks exact raw substring before fuzzy match
assert.equal(findExtra('night drive')[0]?.id, 'e6');

// Keyboard layout flip with punctuation keys ('.' -> 'ю', ',' -> 'б')
assert.equal(findExtra('k.,jdm')[0]?.id, 'e8');

// NFD decomposed diacritics
assert.equal(findExtra('Cafe\u0301 Jose\u0301')[0]?.id, 'e9');

// Empty catalog handling
const findEmpty = makeSearch([]);
assert.deepEqual(findEmpty(''), []);
assert.deepEqual(findEmpty('night'), []);

console.log(
  `Search: ${fixture.cases.length} parity cases + extended edge cases passed (typos, reordered words, transliteration, keyboard layout, diacritics, symbols, CJK, whitespace).`,
);
