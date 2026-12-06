export function navigationQueue({ queue, index, visibleTracks }) {
  if (queue.length === 1) {
    const id = String(queue[index]?.id);
    const visibleIndex = visibleTracks.findIndex((track) => String(track.id) === id);
    if (visibleIndex >= 0) return { queue: visibleTracks, index: visibleIndex };
  }
  return { queue, index };
}
