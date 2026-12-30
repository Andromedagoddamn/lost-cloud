import { SearchEngine } from '../lib/search-engine.js';

// Keep two hot dataset slots (typically full library + offline library)
// so toggling views never forces an index rebuild.
const MAX_SLOTS = 2;
const slots = [];

function findSlotIndex(datasetId) {
  for (let i = 0; i < slots.length; i++) {
    if (slots[i].datasetId === datasetId) return i;
  }
  return -1;
}

function getOrBuildSlot(datasetId, titles, artists) {
  const idx = findSlotIndex(datasetId);
  if (idx >= 0) {
    const slot = slots[idx];
    if (idx !== 0) {
      slots.splice(idx, 1);
      slots.unshift(slot);
    }
    return slot;
  }
  const engine = new SearchEngine();
  engine.buildFromColumns(titles, artists);
  const slot = { datasetId, engine };
  slots.unshift(slot);
  if (slots.length > MAX_SLOTS) slots.pop();
  return slot;
}

self.onmessage = (event) => {
  const msg = event.data;
  if (!msg || typeof msg !== 'object') return;

  if (msg.type === 'index') {
    getOrBuildSlot(msg.datasetId, msg.titles, msg.artists);
    return;
  }

  if (msg.type === 'search') {
    const idx = findSlotIndex(msg.datasetId);
    if (idx < 0) {
      self.postMessage({
        type: 'missing-index',
        requestId: msg.requestId,
        datasetId: msg.datasetId,
      });
      return;
    }
    if (idx !== 0) {
      const [slot] = slots.splice(idx, 1);
      slots.unshift(slot);
    }
    const indices = slots[0].engine.searchIndices(msg.query) ?? new Int32Array(0);
    self.postMessage(
      {
        type: 'result',
        requestId: msg.requestId,
        datasetId: msg.datasetId,
        query: msg.query,
        indices,
      },
      [indices.buffer],
    );
  }
};
