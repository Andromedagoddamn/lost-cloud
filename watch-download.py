"""Expose the actively growing yt-dlp partial file to the local frontend."""

import re
import time

from maintenance import project_root, publish_snapshot


def current_download(audio, now):
    candidates = []
    for path in audio.glob("*.part"):
        match = re.match(r"^(\d+)\.", path.name)
        if match:
            try:
                modified = path.stat().st_mtime
            except FileNotFoundError:
                continue  # The downloader finished this file during the scan.
            if now - modified < 60:
                candidates.append((modified, match.group(1)))
    return max(candidates)[1] if candidates else None


def main():
    root = project_root()
    while True:
        try:
            current = current_download(root / "data/audio", time.time())
            dist = root / "frontend/dist"
            publish_snapshot(dist, "current-download.json", {"id": current})
        except OSError:
            pass
        time.sleep(1)


if __name__ == "__main__":
    main()
