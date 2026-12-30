import { SearchEngine } from './lib/search-engine.js';

export function makeSearch(tracks) {
  let engine = null;

  return (query) => {
    const trimmed = String(query || '').trim();
    if (!trimmed) return tracks;
    if (!tracks.length) return [];
    if (engine === null) {
      engine = new SearchEngine();
      engine.buildFromTracks(tracks);
    }
    const indices = engine.searchIndices(trimmed);
    if (indices === null) return tracks;
    const n = indices.length;
    const results = new Array(n);
    for (let i = 0; i < n; i++) results[i] = tracks[indices[i]];
    return results;
  };
}
