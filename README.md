# Lost Cloud

A self-hosted library for SoundCloud likes, with a web player, local audio,
and an offline cache. Built with React, Vite, FastAPI, SQLite, and yt-dlp.
The current app interface is in Russian.

## Quick start

Requirements: Python 3.11+, an npm-compatible Node.js release (22+ recommended),
and FFmpeg for the server-side equalizer and media operations.

From a new checkout:

```sh
python3 -m venv .venv
. .venv/bin/activate
python -m pip install -r backend/requirements.lock.txt
npm --prefix frontend ci
npm --prefix frontend run build
python -m uvicorn backend.app:app --host 127.0.0.1 --port 8765
```

Open [localhost:8765](http://127.0.0.1:8765). On Windows, activate the virtual
environment using `.venv\Scripts\Activate.ps1` in PowerShell instead.

A fresh instance has an empty library. Configure the public SoundCloud profile
you want to sync in Settings. Archive only content you have permission to
download or keep. Provider availability can change independently of this app.

### Try it without SoundCloud

Stop the server first if it is running. Use a separate data directory:

```sh
export LOSTCLOUD_DATA="$PWD/demo-data"
python demo.py
python -m uvicorn backend.app:app --host 127.0.0.1 --port 8765
```

The demo creates original short tone clips and generated cover art. It makes
no provider requests. It refuses to modify a nonempty data directory.

## Data and access

- App data defaults to `./data`. Set `LOSTCLOUD_DATA` to change this.
- Keep a single Uvicorn worker. Run locally or behind a private authenticated
  proxy/network; this app does **not** authenticate web clients itself.
  Do not expose the port to the public internet.
- For browser offline playback, localhost or an HTTPS origin is required.
  Download a track to the device from the library before going offline.
- Do not commit the data directory, authentication values or cookies.
  If migrating an existing instance, make a consistent SQLite backup and
  preserve the media directories separately.

## Development

```sh
python -m pip install -r backend/requirements-test.txt
python -m pytest -q backend/tests
npm --prefix frontend run check
cd frontend
npx playwright install chromium
npm run test:offline
npm run test:e2e
```

MIT for original Lost Cloud source. Third-party dependencies retain their
own licenses. No SoundCloud media is included.
