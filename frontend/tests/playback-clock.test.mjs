import test from 'node:test';
import assert from 'node:assert/strict';
import { createPlaybackClock } from '../src/lib/playback-clock.js';
import {
  PLAYER_PREFERENCES,
  QUERY_SAVE_DEBOUNCE_MS,
  TIMEUPDATE_SAVE_INTERVAL_MS,
  createPlayerPreferencesController,
} from '../src/lib/player-preferences.js';

test('playback clock sanitizes initial values and keeps snapshot reference stable on no-ops', () => {
  const invalid = createPlaybackClock({ elapsed: -4, duration: Number.NaN });
  assert.deepEqual(invalid.getSnapshot(), { elapsed: 0, duration: 0 });
  assert.equal(invalid.getElapsedSecond(), 0);

  const clock = createPlaybackClock({ elapsed: 5.4, duration: 180 });
  const initial = clock.getSnapshot();
  assert.deepEqual(initial, { elapsed: 5.4, duration: 180 });
  assert.equal(clock.getElapsedSecond(), 5);

  let ticks = 0;
  let secondTicks = 0;
  clock.subscribe(() => ticks++);
  clock.subscribeSecond(() => secondTicks++);

  clock.setElapsed(5.4);
  clock.setDuration(180);
  clock.reset({ elapsed: 5.4, duration: 180 });
  assert.equal(clock.getSnapshot(), initial);
  assert.equal(ticks, 0);
  assert.equal(secondTicks, 0);
});

test('playback clock notifies second subscribers only on integer second boundaries', () => {
  const clock = createPlaybackClock({ elapsed: 12.1, duration: 240 });
  let ticks = 0;
  let secondTicks = 0;
  const unsub = clock.subscribe(() => ticks++);
  const unsubSecond = clock.subscribeSecond(() => secondTicks++);

  clock.setElapsed(12.35);
  clock.setElapsed(12.6);
  clock.setElapsed(12.85);
  assert.equal(ticks, 3);
  assert.equal(secondTicks, 0);
  assert.equal(clock.getElapsedSecond(), 12);

  clock.setElapsed(13.05);
  assert.equal(ticks, 4);
  assert.equal(secondTicks, 1);
  assert.equal(clock.getElapsedSecond(), 13);

  // Duration changes do not re-render whole-second row listeners.
  clock.setDuration(241.2);
  assert.equal(ticks, 5);
  assert.equal(secondTicks, 1);
  assert.equal(clock.getDuration(), 241.2);

  // Atomic reset notifies timeline once and whole-second once.
  clock.reset({ elapsed: 0, duration: 95 });
  assert.equal(ticks, 6);
  assert.equal(secondTicks, 2);
  assert.deepEqual(clock.getSnapshot(), { elapsed: 0, duration: 95 });
  assert.equal(clock.getElapsedSecond(), 0);

  unsub();
  unsubSecond();
  clock.setElapsed(25);
  assert.equal(ticks, 6);
  assert.equal(secondTicks, 2);
});

function createFakeTimers() {
  let nextId = 1;
  const pending = new Map();
  return {
    setTimer(fn, delay) {
      const id = nextId++;
      pending.set(id, { fn, delay });
      return id;
    },
    clearTimer(id) {
      pending.delete(id);
    },
    count() {
      return pending.size;
    },
    runAll() {
      const entries = [...pending.entries()];
      pending.clear();
      for (const [, { fn }] of entries) fn();
    },
    delays() {
      return [...pending.values()].map((entry) => entry.delay);
    },
  };
}

function createPreferencesFixture({ withSrc = true, initialElapsed = 5.5 } = {}) {
  let nowMs = 1000;
  const writes = [];
  const storage = {
    setItem(key, value) {
      writes.push({ key, data: JSON.parse(value), at: nowMs });
    },
  };
  const element = new EventTarget();
  element.currentTime = initialElapsed;
  let src = withSrc ? '/api/audio/42' : null;
  element.getAttribute = (name) => (name === 'src' ? src : null);
  element.setSrc = (value) => {
    src = value;
  };
  const doc = new EventTarget();
  doc.visibilityState = 'visible';
  const win = new EventTarget();
  const track = {
    id: '42',
    title: 'Cloud Nine',
    artist: 'Artist',
    duration: 180,
    artwork_url: '/api/artwork/42',
    downloaded: true,
  };
  const playback = { queue: [track], index: 0 };
  const state = { view: 'library', query: '', sort: 'downloaded', current: track };
  const clock = createPlaybackClock({ elapsed: initialElapsed, duration: track.duration });
  const timers = createFakeTimers();
  const controller = createPlayerPreferencesController({
    getElement: () => element,
    getPlayback: () => playback,
    getClock: () => clock,
    getState: () => state,
    storage,
    now: () => nowMs,
    setTimer: timers.setTimer,
    clearTimer: timers.clearTimer,
  });
  const unbind = controller.bind(element, doc, win);
  return {
    element,
    doc,
    win,
    playback,
    state,
    clock,
    timers,
    writes,
    controller,
    unbind,
    advance(ms) {
      nowMs += ms;
    },
  };
}

test('player preferences throttles timeupdate to 5s and saves immediately on lifecycle events', () => {
  const fx = createPreferencesFixture({ withSrc: true, initialElapsed: 1 });
  fx.controller.saveNow();
  assert.equal(fx.writes.length, 1);
  assert.equal(fx.writes[0].key, PLAYER_PREFERENCES);
  assert.equal(fx.writes[0].data.elapsed, 1);

  // 4 Hz timeupdate ticks inside the 5-second window produce zero writes.
  for (let i = 1; i <= 19; i++) {
    fx.advance(250);
    fx.element.currentTime = 1 + i * 0.25;
    fx.element.dispatchEvent(new Event('timeupdate'));
  }
  assert.equal(fx.writes.length, 1);

  // Crossing the 5-second boundary persists once.
  fx.advance(250);
  fx.element.currentTime = 6;
  fx.element.dispatchEvent(new Event('timeupdate'));
  assert.equal(fx.writes.length, 2);
  assert.equal(fx.writes.at(-1).data.elapsed, 6);

  // Immediate persistence on pause, seeked, ended, hidden visibilitychange, and pagehide.
  for (const [label, trigger, nextTime] of [
    ['pause', () => fx.element.dispatchEvent(new Event('pause')), 6.2],
    ['seeked', () => fx.element.dispatchEvent(new Event('seeked')), 30.5],
    ['ended', () => fx.element.dispatchEvent(new Event('ended')), 180],
    [
      'visibilitychange-hidden',
      () => {
        fx.doc.visibilityState = 'hidden';
        fx.doc.dispatchEvent(new Event('visibilitychange'));
      },
      45,
    ],
    ['pagehide', () => fx.win.dispatchEvent(new Event('pagehide')), 50],
  ]) {
    const before = fx.writes.length;
    fx.advance(100);
    fx.element.currentTime = nextTime;
    trigger();
    assert.equal(fx.writes.length, before + 1, `${label} must persist immediately`);
    assert.equal(fx.writes.at(-1).data.elapsed, nextTime);
  }

  // visibilitychange when visible does not write needlessly.
  const beforeVisible = fx.writes.length;
  fx.doc.visibilityState = 'visible';
  fx.doc.dispatchEvent(new Event('visibilitychange'));
  assert.equal(fx.writes.length, beforeVisible);

  // Verify default interval constant matches spec.
  assert.equal(TIMEUPDATE_SAVE_INTERVAL_MS, 5000);
  fx.unbind();
});

test('player preferences debounces query saves and cancels pending debounce on immediate save', () => {
  const fx = createPreferencesFixture({ withSrc: false, initialElapsed: 12.7 });
  fx.state.query = 'a';
  fx.controller.scheduleQuerySave();
  fx.state.query = 'ab';
  fx.controller.scheduleQuerySave();
  fx.state.query = 'abc';
  fx.controller.scheduleQuerySave();

  assert.equal(fx.writes.length, 0);
  assert.equal(fx.timers.count(), 1);
  assert.deepEqual(fx.timers.delays(), [QUERY_SAVE_DEBOUNCE_MS]);

  // Firing the debounced timer writes once with latest query and clock fallback elapsed.
  fx.timers.runAll();
  assert.equal(fx.writes.length, 1);
  assert.equal(fx.writes[0].data.query, 'abc');
  assert.equal(fx.writes[0].data.elapsed, 12.7);

  // Immediate save (e.g. pagehide) flushes latest query and cancels the pending debounce timer.
  fx.state.query = 'abcd';
  fx.controller.scheduleQuerySave();
  assert.equal(fx.timers.count(), 1);
  fx.win.dispatchEvent(new Event('pagehide'));
  assert.equal(fx.timers.count(), 0);
  assert.equal(fx.writes.length, 2);
  assert.equal(fx.writes[1].data.query, 'abcd');

  // Cleanup removes all listeners and cancels timers.
  fx.controller.scheduleQuerySave();
  fx.unbind();
  assert.equal(fx.timers.count(), 0);
  fx.element.dispatchEvent(new Event('pause'));
  fx.win.dispatchEvent(new Event('pagehide'));
  assert.equal(fx.writes.length, 2);
});

test('player preferences still throttles timeupdate when storage throws', () => {
  let nowMs = 0;
  let attempts = 0;
  const controller = createPlayerPreferencesController({
    getElement: () => null,
    getPlayback: () => ({ queue: [], index: -1 }),
    getClock: () => createPlaybackClock(),
    getState: () => ({ view: 'library', query: '', sort: 'downloaded' }),
    storage: {
      setItem() {
        attempts++;
        throw new Error('QuotaExceededError');
      },
    },
    now: () => nowMs,
  });

  controller.saveNow();
  assert.equal(attempts, 1);

  nowMs = 1000;
  controller.onTimeUpdate();
  assert.equal(attempts, 1);

  nowMs = 5000;
  controller.onTimeUpdate();
  assert.equal(attempts, 2);
});
