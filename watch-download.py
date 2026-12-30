"""Expose the actively growing yt-dlp partial file to the local frontend."""

import re
import time

from maintenance import project_root, publish_snapshot

SNAPSHOT = "current-download.json"


def partial_files(audio):
    for path in audio.glob("*.part"):
        match = re.match(r"^(\d+)\.", path.name)
        if match:
            yield path, match.group(1)


def current_download(audio, now, candidates=None):
    if candidates is None:
        candidates = partial_files(audio)
    recent = []
    for path, track_id in candidates:
        try:
            modified = path.stat().st_mtime
        except FileNotFoundError:
            continue  # The downloader finished this file during the scan.
        if now - modified < 60:
            recent.append((modified, track_id))
    return max(recent)[1] if recent else None


class DownloadWatcher:
    def __init__(self, root):
        self.audio = root / "data/audio"
        self.dist = root / "frontend/dist"
        self.directory_stamp = None
        self.candidates = []
        self.last_published = object()  # None is itself a valid initial snapshot.

    def tick(self, now):
        try:
            info = self.audio.stat()
        except FileNotFoundError:
            stamp = None
        else:
            stamp = (info.st_dev, info.st_ino, info.st_mtime_ns)

        # Directory timestamps track entry changes, but not writes to existing files.
        if stamp != self.directory_stamp:
            self.candidates = list(partial_files(self.audio)) if stamp else []
            self.directory_stamp = stamp

        current = current_download(self.audio, now, self.candidates)
        if current != self.last_published or not (self.dist / SNAPSHOT).is_file():
            publish_snapshot(self.dist, SNAPSHOT, {"id": current})
            self.last_published = current


def main():
    watcher = DownloadWatcher(project_root())
    while True:
        try:
            watcher.tick(time.time())
        except OSError:
            pass
        time.sleep(1)


if __name__ == "__main__":
    main()
