import Fuse from 'fuse.js';

const ru = 'йцукенгшщзхъфывапролджэячсмитьбю';
const en = "qwertyuiop[]asdfghjkl;'zxcvbnm,.";
const translit = {
  а: 'a',
  б: 'b',
  в: 'v',
  г: 'g',
  д: 'd',
  е: 'e',
  ё: 'e',
  ж: 'zh',
  з: 'z',
  и: 'i',
  й: 'i',
  к: 'k',
  л: 'l',
  м: 'm',
  н: 'n',
  о: 'o',
  п: 'p',
  р: 'r',
  с: 's',
  т: 't',
  у: 'u',
  ф: 'f',
  х: 'h',
  ц: 'ts',
  ч: 'ch',
  ш: 'sh',
  щ: 'shch',
  ъ: '',
  ы: 'y',
  ь: '',
  э: 'e',
  ю: 'yu',
  я: 'ya',
};
const normalize = (s) =>
  String(s || '')
    .normalize('NFKD')
    .toLocaleLowerCase()
    .replace(/\p{M}/gu, '')
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .trim()
    .replace(/\s+/g, ' ');
const latin = (s) =>
  [...s]
    .map((c) => translit[c] ?? c)
    .join('')
    .replace(/ay/g, 'ai')
    .replace(/ey/g, 'ei')
    .replace(/oy/g, 'oi');
const keyboard = (s, from, to) =>
  [...s]
    .map((c) => {
      const i = from.indexOf(c);
      return i < 0 ? c : to[i];
    })
    .join('');
const variants = (s) => [
  ...new Set(
    [normalize(s), normalize(keyboard(s, ru, en)), normalize(keyboard(s, en, ru))]
      .flatMap((v) => [v, latin(v)])
      .filter(Boolean),
  ),
];

export function makeSearch(tracks) {
  let docs;
  let fuse;
  const wordMatches = new Map();

  function matchWord(word) {
    if (wordMatches.has(word)) {
      const cached = wordMatches.get(word);
      wordMatches.delete(word);
      wordMatches.set(word, cached);
      return cached;
    }
    fuse ??= new Fuse(docs, {
      keys: ['raw', 'latin'],
      threshold: 0.34,
      ignoreLocation: true,
      includeScore: true,
      minMatchCharLength: 2,
    });
    const hits = new Map(fuse.search(word).map((hit) => [hit.item, hit.score ?? 1]));
    if (wordMatches.size >= 48) wordMatches.delete(wordMatches.keys().next().value);
    wordMatches.set(word, hits);
    return hits;
  }

  return (query) => {
    const normalized = normalize(query);
    if (!normalized) return tracks;
    docs ??= tracks.map((track) => {
      const raw = normalize(`${track.title || ''} ${track.artist || ''}`);
      return { track, raw, latin: latin(raw) };
    });
    const normalizedLatin = latin(normalized);
    const options = variants(query);
    const ranked = new Map();
    for (const candidate of options) {
      const words = candidate.split(' ').filter(Boolean);
      let matches;
      if (words.length === 1 && words[0].length === 1)
        matches = docs
          .filter((doc) => doc.raw.includes(words[0]) || doc.latin.includes(words[0]))
          .map((item) => ({ item, score: 0 }));
      else {
        const sets = words.map(matchWord);
        if (!sets.length) continue;
        matches = [...sets[0]]
          .filter(([doc]) => sets.every((set) => set.has(doc)))
          .map(([item]) => ({
            item,
            score: sets.reduce((sum, set) => sum + set.get(item), 0) / sets.length,
          }));
      }
      for (const { item, score } of matches) {
        const exact = item.raw.includes(normalized)
          ? -2
          : item.latin.includes(normalizedLatin)
            ? -1
            : 0;
        const value = exact + score;
        if (!ranked.has(item) || value < ranked.get(item)) ranked.set(item, value);
      }
    }
    return [...ranked].sort((a, b) => a[1] - b[1]).map(([doc]) => doc.track);
  };
}
