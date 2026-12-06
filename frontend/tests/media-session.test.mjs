import { test } from 'node:test';
import assert from 'node:assert/strict';
import { bindMediaSession } from '../src/media-session.js';

function fixture() {
  const player = new EventTarget();
  Object.assign(player, {
    duration: 180,
    currentTime: 30,
    playbackRate: 1,
    paused: false,
    ended: false,
  });
  player.pause = () => {
    player.paused = true;
    player.dispatchEvent(new Event('pause'));
  };
  const handlers = new Map();
  const positions = [];
  const session = {
    setActionHandler: (name, handler) => handlers.set(name, handler),
    setPositionState: (state) => positions.push(state),
  };
  let commands = { play() {}, next() {}, previous() {}, pause: player.pause };
  const dispose = bindMediaSession(player, () => commands, session);
  return {
    player,
    handlers,
    positions,
    session,
    dispose,
    setCommands: (value) => {
      commands = { ...commands, ...value };
    },
  };
}

test('lock-screen seeking reports position, clamps limits, and ignores invalid input', () => {
  const { handlers, player, positions } = fixture();
  handlers.get('seekto')({ seekTime: 90 });
  assert.equal(player.currentTime, 90);
  assert.equal(positions.at(-1).position, 90);
  handlers.get('seekforward')({ seekOffset: 15 });
  assert.equal(player.currentTime, 105);
  handlers.get('seekbackward')({});
  assert.equal(player.currentTime, 95);
  handlers.get('seekto')({ seekTime: -30 });
  assert.equal(player.currentTime, 0);
  handlers.get('seekto')({ seekTime: 300 });
  assert.equal(player.currentTime, 180);
  handlers.get('seekto')({ seekTime: NaN });
  assert.equal(player.currentTime, 180);
  player.duration = NaN;
  handlers.get('seekto')({ seekTime: 20 });
  assert.equal(player.currentTime, 180);
  player.dispatchEvent(new Event('emptied'));
  assert.equal(positions.at(-1), undefined);
});

test('headphone commands read updated actions without re-registering handlers', () => {
  const { handlers, setCommands, player, session, dispose } = fixture();
  const next = handlers.get('nexttrack');
  let index = 0;
  setCommands({
    next: () => ++index,
    previous: () => --index,
    play: () => {
      player.paused = false;
      player.dispatchEvent(new Event('play'));
    },
  });
  next();
  next();
  handlers.get('previoustrack')();
  assert.equal(index, 1);
  setCommands({
    next: () => {
      index += 10;
    },
  });
  next();
  assert.equal(index, 11);
  handlers.get('pause')();
  assert.equal(player.paused, true);
  assert.equal(session.playbackState, 'paused');
  dispose();
  assert.ok([...handlers.values()].every((handler) => handler === null));
});

test('position follows native audio events and cleanup removes listeners', () => {
  const { player, positions, session, dispose } = fixture();
  player.currentTime = 42;
  player.playbackRate = 1.5;
  player.dispatchEvent(new Event('timeupdate'));
  assert.deepEqual(positions.at(-1), { duration: 180, position: 42, playbackRate: 1.5 });
  player.pause();
  assert.equal(session.playbackState, 'paused');
  dispose();
  const count = positions.length;
  player.dispatchEvent(new Event('timeupdate'));
  assert.equal(positions.length, count);
});

test('unsupported OS actions or missing Media Session do not break playback', () => {
  const player = new EventTarget();
  Object.assign(player, { duration: NaN, paused: true });
  assert.doesNotThrow(() => bindMediaSession(player, () => ({}), null)());
  assert.doesNotThrow(() =>
    bindMediaSession(player, () => ({}), {
      setActionHandler() {
        throw new Error('Unsupported');
      },
    })(),
  );
});
