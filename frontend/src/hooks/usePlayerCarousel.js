import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { artworkUrl } from '../lib/api.js';
import { navigationQueue } from '../lib/playback-queue.js';

export const SWIPE_AXIS_THRESHOLD = 8;
export const SWIPE_COMMIT_THRESHOLD = 55;
export const SWIPE_SETTLE_MS = 300;
export const SWIPE_CARD_GAP = 10;

export function getCarouselSlideWidth(element) {
  return (element?.clientWidth || 300) + SWIPE_CARD_GAP;
}

export function computeSwipeOffset(dx, width, hasNeighbor) {
  return Math.max(-width, Math.min(width, hasNeighbor ? dx : dx * 0.2));
}

export function sameSwipePreview(a, b) {
  if (a === b) return true;
  if (!a || !b) return false;
  return a.direction === b.direction && (a.track?.id ?? null) === (b.track?.id ?? null);
}

export function applySwipeOffset(element, offset) {
  if (element) element.style.setProperty('--swipe-offset', `${offset}px`);
}

export function createSwipeHandlers({
  carousel,
  gesture,
  suppressSwipeClick,
  swipeOffsetRef,
  previewRef,
  swipeSettlingRef,
  swipeTimer,
  getContext,
  setSwipePreview,
  setSwipeSettling,
  setSlideFrom,
  isReducedMotion = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches,
  setTimer = setTimeout,
  clearTimer = clearTimeout,
}) {
  const onPlayerTouchStart = (event) => {
    const { slideFrom, swipeSettling, current } = getContext();
    if (
      slideFrom ||
      swipeSettling ||
      !current ||
      event.touches.length !== 1 ||
      event.target?.closest?.('input,.play-toggle,.output')
    )
      return;
    const t = event.touches[0];
    gesture.current = { x: t.clientX, y: t.clientY, dx: 0, axis: null };
    suppressSwipeClick.current = false;
  };

  const onPlayerTouchMove = (event) => {
    if (!gesture.current || event.touches.length !== 1) return;
    const t = event.touches[0];
    const dx = t.clientX - gesture.current.x;
    const dy = t.clientY - gesture.current.y;
    if (!gesture.current.axis && Math.max(Math.abs(dx), Math.abs(dy)) > SWIPE_AXIS_THRESHOLD)
      gesture.current.axis = Math.abs(dx) > Math.abs(dy) ? 'x' : 'y';
    if (gesture.current.axis !== 'x') return;
    const { swipeQueue, swipeIndex } = getContext();
    const direction = dx < 0 ? 1 : -1;
    const track = swipeQueue[swipeIndex + direction];
    const width = getCarouselSlideWidth(carousel.current);
    const offset = computeSwipeOffset(dx, width, Boolean(track));
    gesture.current.dx = dx;
    swipeOffsetRef.current = offset;
    applySwipeOffset(carousel.current, offset);
    suppressSwipeClick.current = true;
    const nextPreview = { direction, track: track || null };
    if (!sameSwipePreview(previewRef.current, nextPreview)) {
      previewRef.current = nextPreview;
      setSwipePreview(nextPreview);
    }
  };

  const onPlayerTouchEnd = () => {
    if (!gesture.current) return;
    const activeGesture = gesture.current;
    gesture.current = null;
    if (activeGesture.axis !== 'x') return;
    const { current, swipeQueue, swipeIndex, startTrack } = getContext();
    const dx = activeGesture.dx;
    const next = swipeIndex + (dx < 0 ? 1 : -1);
    const commit = Math.abs(dx) >= SWIPE_COMMIT_THRESHOLD && next >= 0 && next < swipeQueue.length;
    const width = getCarouselSlideWidth(carousel.current);
    clearTimer(swipeTimer.current);
    swipeOffsetRef.current = commit ? (dx < 0 ? -width : width) : 0;
    setSwipeSettling(true);
    if (commit) {
      setSlideFrom({ track: current, queue: swipeQueue, index: swipeIndex });
      // Call play during touchend while Safari still grants user activation.
      startTrack(swipeQueue, next);
    }
    swipeTimer.current = setTimer(
      () => {
        swipeOffsetRef.current = 0;
        previewRef.current = null;
        setSlideFrom(null);
        setSwipeSettling(false);
        setSwipePreview(null);
        suppressSwipeClick.current = false;
      },
      isReducedMotion() ? 0 : SWIPE_SETTLE_MS,
    );
  };

  const onPlayerTouchCancel = () => {
    if (!gesture.current) return;
    gesture.current = null;
    previewRef.current = null;
    suppressSwipeClick.current = false;
    swipeOffsetRef.current = 0;
    if (!swipeSettlingRef.current) {
      applySwipeOffset(carousel.current, 0);
    }
    setSwipePreview(null);
  };

  return {
    onPlayerTouchStart,
    onPlayerTouchMove,
    onPlayerTouchEnd,
    onPlayerTouchCancel,
  };
}

export function usePlayerCarousel({ navigation, current, playback, startTrack, changeTrack }) {
  const swipeDirection = 1;
  const gesture = useRef(null);
  const suppressSwipeClick = useRef(false);
  const swipeOffsetRef = useRef(0);
  const previewRef = useRef(null);
  const [swipePreview, setSwipePreview] = useState(null);
  const { queue: swipeQueue, index: swipeIndex } = navigation;
  const [slideFrom, setSlideFrom] = useState(null);
  const autoFrame = useRef(0);
  const playerTrack = slideFrom?.track || current;
  const displayQueue = slideFrom?.queue || swipeQueue;
  const displayIndex = slideFrom?.index ?? swipeIndex;
  useEffect(() => {
    const images = swipeQueue
      .slice(Math.max(0, swipeIndex - 2), swipeIndex + 4)
      .filter((t) => t.artwork_url)
      .map((track) => {
        const image = new Image();
        image.src = artworkUrl(track.id);
        image.decode?.().catch(() => {});
        return image;
      });
    return () => {
      images.length = 0;
    };
  }, [swipeQueue, swipeIndex]);
  const carousel = useRef(null);
  const swipeTimer = useRef(null);
  const [swipeSettling, setSwipeSettling] = useState(false);
  const swipeSettlingRef = useRef(false);
  useLayoutEffect(() => {
    swipeSettlingRef.current = swipeSettling;
    applySwipeOffset(carousel.current, swipeOffsetRef.current);
  }, [swipeSettling, slideFrom, swipePreview]);
  useEffect(
    () => () => {
      clearTimeout(swipeTimer.current);
      cancelAnimationFrame(autoFrame.current);
    },
    [],
  );
  function advanceAutomatically() {
    const state = playback.current;
    const { queue: list, index } = navigationQueue(state);
    const track = state.queue[state.index];
    clearTimeout(swipeTimer.current);
    cancelAnimationFrame(autoFrame.current);
    gesture.current = null;
    previewRef.current = null;
    swipeOffsetRef.current = 0;
    if (!swipeSettlingRef.current) {
      applySwipeOffset(carousel.current, 0);
    }
    setSwipePreview(null);
    setSwipeSettling(false);
    setSlideFrom(null);
    if (
      index >= 0 &&
      list[index + 1] &&
      document.visibilityState === 'visible' &&
      !window.matchMedia('(prefers-reduced-motion: reduce)').matches
    ) {
      const nextPreview = { direction: 1, track: list[index + 1] };
      previewRef.current = nextPreview;
      setSlideFrom({ track, queue: list, index });
      setSwipePreview(nextPreview);
      // Start sound immediately. Only the visual snapshot waits for the slide.
      autoFrame.current = requestAnimationFrame(() => {
        autoFrame.current = requestAnimationFrame(() => {
          swipeOffsetRef.current = -getCarouselSlideWidth(carousel.current);
          setSwipeSettling(true);
          swipeTimer.current = setTimeout(() => {
            swipeOffsetRef.current = 0;
            previewRef.current = null;
            setSlideFrom(null);
            setSwipeSettling(false);
            setSwipePreview(null);
          }, SWIPE_SETTLE_MS);
        });
      });
    }
    changeTrack(1);
  }
  const { onPlayerTouchStart, onPlayerTouchMove, onPlayerTouchEnd, onPlayerTouchCancel } =
    createSwipeHandlers({
      carousel,
      gesture,
      suppressSwipeClick,
      swipeOffsetRef,
      previewRef,
      swipeSettlingRef,
      swipeTimer,
      getContext: () => ({ current, swipeQueue, swipeIndex, slideFrom, swipeSettling, startTrack }),
      setSwipePreview,
      setSwipeSettling,
      setSlideFrom,
    });
  return {
    carousel,
    suppressSwipeClick,
    swipeDirection,
    swipePreview,
    swipeSettling,
    playerTrack,
    displayQueue,
    displayIndex,
    onPlayerTouchStart,
    onPlayerTouchMove,
    onPlayerTouchEnd,
    onPlayerTouchCancel,
    advanceAutomatically,
  };
}
