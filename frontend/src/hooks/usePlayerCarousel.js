import { useEffect, useRef, useState } from 'react';
import { artworkUrl } from '../lib/api';
import { navigationQueue } from '../lib/playback-queue';

export function usePlayerCarousel({ navigation, current, playback, startTrack, changeTrack }) {
  const [swipeOffset, setSwipeOffset] = useState(0);
  const swipeDirection = 1;
  const gesture = useRef(null);
  const suppressSwipeClick = useRef(false);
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
    setSwipeOffset(0);
    setSwipePreview(null);
    setSwipeSettling(false);
    setSlideFrom(null);
    if (
      index >= 0 &&
      list[index + 1] &&
      document.visibilityState === 'visible' &&
      !window.matchMedia('(prefers-reduced-motion: reduce)').matches
    ) {
      setSlideFrom({ track, queue: list, index });
      setSwipePreview({ direction: 1, track: list[index + 1] });
      // Start sound immediately. Only the visual snapshot waits for the slide.
      autoFrame.current = requestAnimationFrame(() => {
        autoFrame.current = requestAnimationFrame(() => {
          setSwipeSettling(true);
          setSwipeOffset(-((carousel.current?.clientWidth || 300) + 10));
          swipeTimer.current = setTimeout(() => {
            setSlideFrom(null);
            setSwipeSettling(false);
            setSwipePreview(null);
            setSwipeOffset(0);
          }, 300);
        });
      });
    }
    changeTrack(1);
  }
  const onPlayerTouchStart = (event) => {
    if (
      slideFrom ||
      swipeSettling ||
      !current ||
      event.touches.length !== 1 ||
      event.target.closest('input,.play-toggle,.output')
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
    if (!gesture.current.axis && Math.max(Math.abs(dx), Math.abs(dy)) > 8)
      gesture.current.axis = Math.abs(dx) > Math.abs(dy) ? 'x' : 'y';
    if (gesture.current.axis !== 'x') return;
    const direction = dx < 0 ? 1 : -1;
    const track = swipeQueue[swipeIndex + direction];
    const width = (carousel.current?.clientWidth || 300) + 10;
    gesture.current.dx = dx;
    setSwipeOffset(Math.max(-width, Math.min(width, track ? dx : dx * 0.2)));
    suppressSwipeClick.current = true;
    setSwipePreview({ direction, track: track || null });
  };
  const onPlayerTouchEnd = () => {
    if (!gesture.current) return;
    const dx = gesture.current.dx;
    const next = swipeIndex + (dx < 0 ? 1 : -1);
    const commit = Math.abs(dx) >= 55 && next >= 0 && next < swipeQueue.length;
    const width = (carousel.current?.clientWidth || 300) + 10;
    gesture.current = null;
    setSwipeSettling(true);
    setSwipeOffset(commit ? (dx < 0 ? -width : width) : 0);
    if (commit) {
      setSlideFrom({ track: current, queue: swipeQueue, index: swipeIndex });
      // Call play during touchend while Safari still grants user activation.
      startTrack(swipeQueue, next);
    }
    swipeTimer.current = setTimeout(
      () => {
        setSlideFrom(null);
        setSwipeSettling(false);
        setSwipePreview(null);
        setSwipeOffset(0);
        suppressSwipeClick.current = false;
      },
      window.matchMedia('(prefers-reduced-motion: reduce)').matches ? 0 : 300,
    );
  };
  return {
    carousel,
    gesture,
    suppressSwipeClick,
    swipeOffset,
    setSwipeOffset,
    swipeDirection,
    swipePreview,
    setSwipePreview,
    swipeSettling,
    playerTrack,
    displayQueue,
    displayIndex,
    onPlayerTouchStart,
    onPlayerTouchMove,
    onPlayerTouchEnd,
    advanceAutomatically,
  };
}
