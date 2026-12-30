import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  SWIPE_CARD_GAP,
  SWIPE_SETTLE_MS,
  computeSwipeOffset,
  createSwipeHandlers,
  sameSwipePreview,
} from '../src/hooks/usePlayerCarousel.js';

function createCarouselFixture({
  queue = [
    { id: '1', title: 'Track 1' },
    { id: '2', title: 'Track 2' },
    { id: '3', title: 'Track 3' },
  ],
  index = 1,
  clientWidth = 360,
  reducedMotion = false,
} = {}) {
  const styleWrites = [];
  const styleMap = new Map();
  const element = {
    clientWidth,
    style: {
      setProperty(name, value) {
        styleMap.set(name, value);
        styleWrites.push({ name, value });
      },
      getPropertyValue(name) {
        return styleMap.get(name) ?? '';
      },
    },
  };
  const carousel = { current: element };
  const gesture = { current: null };
  const suppressSwipeClick = { current: false };
  const swipeOffsetRef = { current: 0 };
  const previewRef = { current: null };
  const swipeSettlingRef = { current: false };
  const swipeTimer = { current: null };

  const previewCalls = [];
  const settlingCalls = [];
  const slideFromCalls = [];
  const startTrackCalls = [];
  const timers = [];

  const context = {
    current: queue[index] || null,
    swipeQueue: queue,
    swipeIndex: index,
    slideFrom: null,
    swipeSettling: false,
    startTrack(nextQueue, nextIndex) {
      startTrackCalls.push({
        queue: nextQueue,
        index: nextIndex,
        settlingAtCall: context.swipeSettling,
        slideFromAtCall: context.slideFrom,
      });
    },
  };

  const handlers = createSwipeHandlers({
    carousel,
    gesture,
    suppressSwipeClick,
    swipeOffsetRef,
    previewRef,
    swipeSettlingRef,
    swipeTimer,
    getContext: () => context,
    setSwipePreview(value) {
      previewCalls.push(value);
    },
    setSwipeSettling(value) {
      context.swipeSettling = value;
      swipeSettlingRef.current = value;
      settlingCalls.push(value);
    },
    setSlideFrom(value) {
      context.slideFrom = value;
      slideFromCalls.push(value);
    },
    isReducedMotion: () => reducedMotion,
    setTimer(fn, delay) {
      const id = timers.length + 1;
      timers.push({ id, fn, delay, cleared: false });
      return id;
    },
    clearTimer(id) {
      const entry = timers.find((item) => item.id === id);
      if (entry) entry.cleared = true;
    },
  });

  const touchEvent = (clientX, clientY = 100, { selector = null, count = 1 } = {}) => ({
    touches: Array.from({ length: count }, () => ({ clientX, clientY })),
    target: {
      closest(match) {
        return selector && match.includes(selector) ? {} : null;
      },
    },
  });

  return {
    element,
    gesture,
    suppressSwipeClick,
    swipeOffsetRef,
    previewRef,
    context,
    handlers,
    touchEvent,
    styleWrites,
    previewCalls,
    settlingCalls,
    slideFromCalls,
    startTrackCalls,
    timers,
  };
}

test('touchmove mutates --swipe-offset via DOM ref and deduplicates swipePreview state updates', () => {
  const fx = createCarouselFixture({ index: 1, clientWidth: 360 });

  fx.handlers.onPlayerTouchStart(fx.touchEvent(250, 100));

  // Sub-threshold movement stays inert.
  fx.handlers.onPlayerTouchMove(fx.touchEvent(244, 100));
  assert.equal(fx.styleWrites.length, 0);
  assert.equal(fx.previewCalls.length, 0);

  // 60 horizontal touchmove frames in the same direction mutate DOM directly
  // while calling setSwipePreview only once.
  for (let i = 1; i <= 60; i++) {
    fx.handlers.onPlayerTouchMove(fx.touchEvent(240 - i * 2, 100));
  }
  assert.equal(fx.styleWrites.length, 60);
  assert.equal(fx.element.style.getPropertyValue('--swipe-offset'), '-130px');
  assert.equal(fx.swipeOffsetRef.current, -130);
  assert.equal(fx.suppressSwipeClick.current, true);
  assert.equal(fx.previewCalls.length, 1);
  assert.deepEqual(fx.previewCalls[0], {
    direction: 1,
    track: { id: '3', title: 'Track 3' },
  });

  // Reversing drag direction updates swipePreview once for the new target,
  // then stays silent across subsequent frames in that direction.
  for (let i = 1; i <= 25; i++) {
    fx.handlers.onPlayerTouchMove(fx.touchEvent(250 + i * 3, 100));
  }
  assert.equal(fx.previewCalls.length, 2);
  assert.deepEqual(fx.previewCalls[1], {
    direction: -1,
    track: { id: '1', title: 'Track 1' },
  });
  assert.equal(fx.element.style.getPropertyValue('--swipe-offset'), '75px');
});

test('touchend commits track synchronously at >=55px and resets cleanly after settle timer', () => {
  const fx = createCarouselFixture({ index: 1, clientWidth: 300 });
  const expectedWidth = 300 + SWIPE_CARD_GAP;

  fx.handlers.onPlayerTouchStart(fx.touchEvent(250, 100));
  fx.handlers.onPlayerTouchMove(fx.touchEvent(170, 100));
  assert.equal(fx.element.style.getPropertyValue('--swipe-offset'), '-80px');

  fx.handlers.onPlayerTouchEnd();

  // Track switch is synchronous during touchend, and settle offset targets -width.
  assert.equal(fx.startTrackCalls.length, 1);
  assert.equal(fx.startTrackCalls[0].index, 2);
  assert.equal(fx.swipeOffsetRef.current, -expectedWidth);
  assert.deepEqual(fx.settlingCalls, [true]);
  assert.equal(fx.slideFromCalls.length, 1);
  assert.equal(fx.slideFromCalls[0].track.id, '2');
  assert.equal(fx.timers.length, 1);
  assert.equal(fx.timers[0].delay, SWIPE_SETTLE_MS);

  // Settle completion clears snapshot, settling flag, preview, and click suppression.
  fx.timers[0].fn();
  assert.equal(fx.swipeOffsetRef.current, 0);
  assert.equal(fx.previewRef.current, null);
  assert.equal(fx.suppressSwipeClick.current, false);
  assert.deepEqual(fx.settlingCalls, [true, false]);
  assert.equal(fx.slideFromCalls.at(-1), null);
  assert.equal(fx.previewCalls.at(-1), null);
});

test('below-threshold swipe snaps back without switching track and reduced motion settles at 0ms', () => {
  const fx = createCarouselFixture({ index: 1, reducedMotion: true });

  fx.handlers.onPlayerTouchStart(fx.touchEvent(200, 100));
  fx.handlers.onPlayerTouchMove(fx.touchEvent(160, 100));
  fx.handlers.onPlayerTouchEnd();

  assert.equal(fx.startTrackCalls.length, 0);
  assert.equal(fx.swipeOffsetRef.current, 0);
  assert.deepEqual(fx.settlingCalls, [true]);
  assert.equal(fx.timers[0].delay, 0);
});

test('edge resistance, clamping, vertical scroll, tap no-op, and touchcancel preserve contract', () => {
  assert.equal(computeSwipeOffset(-100, 310, false), -20);
  assert.equal(computeSwipeOffset(-500, 310, true), -310);
  assert.equal(computeSwipeOffset(500, 310, true), 310);
  assert.equal(
    sameSwipePreview({ direction: 1, track: { id: 0 } }, { direction: 1, track: { id: 0 } }),
    true,
  );
  assert.equal(
    sameSwipePreview({ direction: 1, track: null }, { direction: 1, track: null }),
    true,
  );
  assert.equal(
    sameSwipePreview({ direction: 1, track: null }, { direction: -1, track: null }),
    false,
  );

  // Interactive controls ignore swipe start.
  const ignored = createCarouselFixture({ index: 1 });
  ignored.handlers.onPlayerTouchStart(ignored.touchEvent(200, 100, { selector: '.play-toggle' }));
  assert.equal(ignored.gesture.current, null);

  // Vertical touch locks y-axis and triggers zero state or DOM writes.
  const vertical = createCarouselFixture({ index: 1 });
  vertical.handlers.onPlayerTouchStart(vertical.touchEvent(200, 100));
  vertical.handlers.onPlayerTouchMove(vertical.touchEvent(202, 140));
  vertical.handlers.onPlayerTouchMove(vertical.touchEvent(120, 145));
  vertical.handlers.onPlayerTouchEnd();
  assert.equal(vertical.styleWrites.length, 0);
  assert.equal(vertical.previewCalls.length, 0);
  assert.equal(vertical.settlingCalls.length, 0);

  // Edge swipe applies 0.2 resistance and does not commit when no neighbor exists.
  const edge = createCarouselFixture({ index: 0, clientWidth: 300 });
  edge.handlers.onPlayerTouchStart(edge.touchEvent(100, 100));
  edge.handlers.onPlayerTouchMove(edge.touchEvent(200, 100));
  assert.equal(edge.element.style.getPropertyValue('--swipe-offset'), '20px');
  assert.deepEqual(edge.previewCalls[0], { direction: -1, track: null });
  edge.handlers.onPlayerTouchEnd();
  assert.equal(edge.startTrackCalls.length, 0);
  assert.equal(edge.swipeOffsetRef.current, 0);

  // Touch cancel resets DOM offset and clears preview immediately.
  const cancelled = createCarouselFixture({ index: 1 });
  cancelled.handlers.onPlayerTouchStart(cancelled.touchEvent(250, 100));
  cancelled.handlers.onPlayerTouchMove(cancelled.touchEvent(180, 100));
  assert.equal(cancelled.element.style.getPropertyValue('--swipe-offset'), '-70px');
  cancelled.handlers.onPlayerTouchCancel();
  assert.equal(cancelled.gesture.current, null);
  assert.equal(cancelled.suppressSwipeClick.current, false);
  assert.equal(cancelled.swipeOffsetRef.current, 0);
  assert.equal(cancelled.element.style.getPropertyValue('--swipe-offset'), '0px');
  assert.equal(cancelled.previewCalls.at(-1), null);
});
