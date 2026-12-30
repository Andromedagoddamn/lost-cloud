# LostCloud

Self-hosted SoundCloud likes archive with a responsive web player, offline playback, listening statistics, and a native iOS/iPadOS client. Built with FastAPI, SQLite, FFmpeg, yt-dlp, React, Vite, and SwiftUI/UIKit/AVFoundation.

The current app interface is in Russian.

## Highlights

- **Archive & Sync:** Mirrors public SoundCloud likes locally (`audio` + `artwork` + SQLite metadata), preserves original likes ordering and unavailable tracks, and supports direct public track/artist search and archive saves.
- **Web Player & Offline PWA:** Virtualized track list, pure-JS Bigram-Bitset + 32-bit Myers search (offloaded to a Web Worker for large libraries), IndexedDB + Service Worker offline playback with HTTP `Range` (`206`/`416`), 5-band equalizer, ASCII Cloudscape canvas visualizer, and listening statistics.
- **Native iOS / iPadOS Client (`ios/`):** Zero third-party dependencies, iOS 15.4+, modular SwiftUI/UIKit/AVFoundation client (`v2.22`), bounded 512 KiB HTTP `Range` streaming + offline auto-cache, dynamic C DSP 5-band equalizer (`MTAudioProcessingTap` attached only when EQ is active), synchronized lyrics, discovery mixes, and monthly/timezone listening statistics. See [ios/README.md](ios/README.md).
- **Discovery & Optional SoundCloud Account:** Local recommendations from listening history, public SoundCloud station mixes and link resolution, plus optional SoundCloud OAuth (`LOSTCLOUD_SC_*`) or desktop session helper.

## Quick start

Requirements: Python 3.11+, Node.js 22.12+ (with npm), and FFmpeg.

```sh
umask 077
python3 -m venv .venv
. .venv/bin/activate
python -m pip install -r backend/requirements.txt
npm --prefix frontend ci
npm --prefix frontend run build
python -m uvicorn backend.app:app --host 127.0.0.1 --port 8765 --no-access-log
```

Open [http://127.0.0.1:8765](http://127.0.0.1:8765). On Windows, activate `.venv\Scripts\Activate.ps1` in PowerShell.

A fresh instance starts with an empty library. Open **Settings**, enter a public profile URL (`https://soundcloud.com/username`), and run sync. Archive only content you have permission to download or keep.

### Try it without SoundCloud (demo mode)

Stop the server first if it is running, then generate synthetic tones and SVG covers in an isolated directory:

```sh
export LOSTCLOUD_DATA="$PWD/demo-data"
python demo.py
python -m uvicorn backend.app:app --host 127.0.0.1 --port 8765 --no-access-log
```

The demo makes no external requests and refuses to modify a non-empty directory.

## Deployment & Private Network Access

- **Data directory:** Defaults to `./data`. Override with `LOSTCLOUD_DATA`.
- **Single worker:** Always run a single Uvicorn process so sync locks and SQLite revision caches stay consistent.
- **Access control:** LostCloud has no built-in client authentication and treats all callers as one trusted user. Bind to `127.0.0.1` and expose only over a private authenticated network (for example, `tailscale serve --bg http://127.0.0.1:8765`; do **not** enable Tailscale Funnel or public internet exposure).
- **Offline playback in browser:** Requires `localhost` or HTTPS. Save tracks to the device before going offline.
- **Systemd (Linux):** A consolidated unit template is included in [lostcloud.service](lostcloud.service) (`LOSTCLOUD_EMBED_LIKES_ORDER=1` runs the likes-order refresher inside the server process, and `SyncService` publishes active download status directly). Standalone templates (`lostcloud-likes-order.service`, `lostcloud-download-watch.service`, `lostcloud-soundcloud.service`) remain available if needed.

### Optional SoundCloud OAuth

1. Register an app at [soundcloud.com/you/apps](https://soundcloud.com/you/apps) with redirect URI `https://<your-private-host>/api/soundcloud/callback`.
2. Copy [.env.example](.env.example) outside the repository (mode `600`) and populate `LOSTCLOUD_SC_CLIENT_ID`, `LOSTCLOUD_SC_CLIENT_SECRET`, and `LOSTCLOUD_SC_REDIRECT_URI`.
3. Pass `--env-file` to Uvicorn (or configure `EnvironmentFile` in `lostcloud.service`). Never commit `.env`, `data/`, SQLite files, or signing assets.

### Optional Flags

- `LOSTCLOUD_EMBED_LIKES_ORDER=1` — run the background likes-order snapshot loop inside `backend.app`.
- `LOSTCLOUD_EQ_FAST=1` — pass `-afterburner 0` to FFmpeg for faster cold AAC equalizer renders (off by default for full encoder quality).

## Native iOS / iPadOS App

Open `ios/LostCloud.xcodeproj` in Xcode (minimum deployment target iOS 15.4). For an unsigned diagnostic build:

```sh
xcodebuild -project ios/LostCloud.xcodeproj -scheme LostCloud \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build
```

A Codemagic workflow for unsigned IPA builds is provided in [codemagic.yaml](codemagic.yaml). Detailed release notes and architecture are in [ios/README.md](ios/README.md) and [ARCHITECTURE.md](ARCHITECTURE.md).

## Development & Tests

```sh
python -m pip install -r requirements-dev.txt
python -m ruff check backend *.py
python -m pytest -q backend/tests

cd frontend
npm run check          # eslint + tsc --noEmit + prettier + unit & search parity tests + vite build
npx playwright install chromium
npm run test:e2e
npm run test:offline
```

For iOS unit and C DSP tests (can also be executed on Linux with Swift 6 + a C11 compiler; see `ios/Tests/`):

```sh
cc -std=c11 -O3 -Wall -Wextra -Werror -fsanitize=undefined ios/Tests/EqualizerTests.c -I ios/LostCloud -lm -o /tmp/eq-tests && /tmp/eq-tests
cc -std=c11 -O3 -Wall -Wextra -Werror -fsanitize=undefined ios/Tests/PlaybackLevelTests.c -I ios/LostCloud -lm -o /tmp/lvl-tests && /tmp/lvl-tests
```

## License

[MIT](LICENSE) for original LostCloud source code. Third-party dependencies retain their own licenses. No SoundCloud media is included.
