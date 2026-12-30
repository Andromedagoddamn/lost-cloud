import { useEffect, useRef } from 'react';
import { PLAYER_PREFERENCES, createPlayerPreferencesController } from '../lib/player-preferences';

export { PLAYER_PREFERENCES };

export function usePlayerPreferences({ audio, playback, clock, current, view, query, sort }) {
  const stateRef = useRef({ view, query, sort, current });
  stateRef.current = { view, query, sort, current };

  const clockRef = useRef(clock);
  clockRef.current = clock;

  const controllerRef = useRef(null);
  if (!controllerRef.current) {
    controllerRef.current = createPlayerPreferencesController({
      getElement: () => audio.current,
      getPlayback: () => playback.current,
      getClock: () => clockRef.current,
      getState: () => stateRef.current,
    });
  }

  useEffect(() => {
    const element = audio.current;
    if (!element) return undefined;
    return controllerRef.current.bind(element, document, window);
  }, [audio]);

  useEffect(() => {
    stateRef.current.view = view;
    stateRef.current.sort = sort;
    stateRef.current.current = current;
    controllerRef.current.saveNow();
  }, [view, sort, current]);

  const previousQuery = useRef(query);
  useEffect(() => {
    stateRef.current.query = query;
    if (previousQuery.current === query) return;
    previousQuery.current = query;
    controllerRef.current.scheduleQuerySave();
  }, [query]);
}
