# Architecture

The React/Vite SPA is compiled to `frontend/dist`; FastAPI serves it from the
same origin as `/api`. One process owns the sync worker and the SQLite archive.

- `backend/storage.py` opens the archive and applies schema migrations.
- `backend/routes/` handles library, settings, media, playback history and sync.
- `backend/provider.py` talks to SoundCloud through yt-dlp; the demo and tests use synthetic data.
- `frontend/src/hooks/` and `frontend/src/lib/` manage the player, library and browser-side metadata.
- `frontend/public/sw.js` serves cached app and audio assets offline. Media
  requests support range responses so seeking works with cached tracks.

A default localhost setup is intentional. The app is for one trusted user or
network; add authentication outside the app if exposing it to other devices.
