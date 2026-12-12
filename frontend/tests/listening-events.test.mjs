import test from 'node:test';
import assert from 'node:assert/strict';
import { createListeningCollector, listeningEventId } from '../src/lib/listening-events.js';

test('counts advancing media time and excludes paused, seeks, and long gaps', () => {
  let time = 0;
  const sent = [];
  const storage = {
    value: '[]',
    getItem() {
      return this.value;
    },
    setItem(_, value) {
      this.value = value;
    },
  };
  const collector = createListeningCollector({
    storage,
    now: () => time,
    randomUUID: () => 'event',
    fetchImpl: async (_, options) => {
      sent.push(JSON.parse(options.body));
      return { ok: true };
    },
  });
  collector.playing('7', 0);
  time = 5000;
  collector.tick(true, '7', 5);
  time = 10000;
  collector.tick(true, '7', 100);
  time = 11000;
  collector.pause();
  return new Promise((resolve) =>
    setImmediate(async () => {
      await collector.flush();
      assert.equal(sent[0].track_id, '7');
      assert.equal(sent[0].seconds, 5);
      assert.equal(sent[0].event_id, 'event');
      resolve();
    }),
  );
});

test('retains failed events for retry with same id', async () => {
  let stored = '[]';
  let calls = 0;
  const storage = {
    getItem: () => stored,
    setItem: (_, value) => {
      stored = value;
    },
  };
  let time = 0;
  const collector = createListeningCollector({
    storage,
    now: () => time,
    randomUUID: () => 'stable',
    fetchImpl: async () => {
      calls++;
      if (calls === 1) throw Error('offline');
      return { ok: true };
    },
  });
  collector.playing('2', 0);
  time = 2000;
  collector.tick(true, '2', 2);
  collector.pause();
  await collector.flush();
  await collector.flush();
  assert.equal(calls, 2);
});

test('creates event IDs when randomUUID is unavailable on LAN HTTP', () => {
  const crypto = { getRandomValues: (bytes) => bytes.fill(0) };
  assert.equal(listeningEventId(crypto), '00000000-0000-4000-8000-000000000000');
});
