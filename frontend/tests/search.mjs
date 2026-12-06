import assert from 'node:assert/strict';
import { makeSearch } from '../src/search.js';
const find = makeSearch([
  { id: '1', title: 'Sky', artist: 'Playboi Carti' },
  { id: '2', title: 'Hello', artist: 'Adele' },
  { id: '3', title: 'Моя любовь', artist: 'Тест' },
  { id: '4', title: '✧ Night—Drive ✧', artist: 'Sample' },
]);
for (const [query, id] of [
  ['palyboi carti', '1'],
  ['carti sky', '1'],
  ['плейбой карти', '1'],
  ['руддщ', '2'],
  ['МОЯ ЛЮБОВЬ', '3'],
  ['night drive', '4'],
])
  assert.equal(find(query)[0]?.id, id, query);
console.log(
  'Search: typos, reordered words, transliteration, keyboard layout, Unicode and punctuation passed.',
);
