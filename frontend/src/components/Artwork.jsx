import React, { useLayoutEffect, useRef, useState } from 'react';
import { Music2 } from 'lucide-react';
import { artworkUrl } from '../lib/api';

const loadedArtwork = new Set();
export default function Artwork({ track, className = '', loading }) {
  return (
    <ArtworkImage
      key={`${track?.id || ''}:${track?.artwork_url || ''}`}
      track={track}
      className={className}
      loading={loading}
    />
  );
}
function ArtworkImage({ track, className, loading }) {
  const url = track?.artwork_url ? artworkUrl(track.id) : '';
  const [failed, setFailed] = useState(false);
  const [loaded, setLoaded] = useState(() => loadedArtwork.has(url));
  const image = useRef(null);
  const ready = () => {
    loadedArtwork.add(url);
    setLoaded(true);
  };
  useLayoutEffect(() => {
    if (image.current?.complete && image.current.naturalWidth > 0) {
      loadedArtwork.add(url);
      setLoaded(true);
    }
  }, [url]);
  return (
    <div className={`artwork ${className}`}>
      {track?.artwork_url && !failed ? (
        <img
          ref={image}
          className={loaded ? 'artwork-loaded' : ''}
          src={url}
          alt=""
          decoding="async"
          loading={loading}
          onLoad={ready}
          onError={() => setFailed(true)}
        />
      ) : (
        <Music2 size={18} />
      )}
    </div>
  );
}
