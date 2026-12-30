"""Archive directories, database lifecycle and schema migrations."""

import os
import sqlite3
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from threading import Lock

from .schema import initialize_schema


def now():
    return datetime.now(timezone.utc).isoformat()


def config(con):
    return {row["key"]: row["value"] for row in con.execute("SELECT key,value FROM settings")}


def safe_file(folder, filename):
    if not filename or Path(filename).name != filename:
        return None
    target = (folder / filename).resolve()
    # A match with the resolved parent already establishes the canonical
    # directory. Relative paths and symlinked directories still need resolving.
    if target.parent != folder and target.parent != folder.resolve():
        return None
    return target if target.is_file() else None


@dataclass(frozen=True)
class DirectoryFiles:
    folder: Path
    revision: tuple | None
    regular: frozenset
    symlinks: frozenset

    def contains(self, filename):
        if filename in self.regular:
            return True
        return filename in self.symlinks and bool(safe_file(self.folder, filename))


class MediaDirectory:
    """Index directory entries once per metadata change, without a stat per file."""

    def __init__(self, path):
        self.path = path
        self.lock = Lock()
        self.files = DirectoryFiles(path, None, frozenset(), frozenset())

    def snapshot(self):
        with self.lock:
            try:
                info = self.path.stat()
                revision = (info.st_dev, info.st_ino, info.st_mtime_ns, info.st_ctime_ns)
                if self.files.revision != revision:
                    regular, symlinks = set(), set()
                    with os.scandir(self.path) as entries:
                        for entry in entries:
                            if entry.is_file(follow_symlinks=False):
                                regular.add(entry.name)
                            elif entry.is_symlink():
                                symlinks.add(entry.name)
                    self.files = DirectoryFiles(
                        self.path, revision, frozenset(regular), frozenset(symlinks)
                    )
            except (FileNotFoundError, NotADirectoryError):
                self.files = DirectoryFiles(self.path, None, frozenset(), frozenset())
            return self.files


@contextmanager
def connect_database(path, *, row_factory=None):
    connection = sqlite3.connect(path, timeout=30)
    connection.row_factory = row_factory
    try:
        # Share file-backed pages across concurrent readers. This is a mapping
        # limit, not a private page cache reserved for every connection.
        connection.execute("PRAGMA mmap_size=67108864").fetchone()
        with connection:
            yield connection
    finally:
        connection.close()


class Archive:
    def __init__(self, data_dir=None):
        self.data = Path(data_dir or os.environ.get("LOSTCLOUD_DATA", "./data")).resolve()
        self.audio = self.data / "audio"
        self.artwork = self.data / "artwork"
        self.audio_files = MediaDirectory(self.audio)
        self.artwork_files = MediaDirectory(self.artwork)
        for folder in (self.data, self.audio, self.artwork):
            folder.mkdir(parents=True, exist_ok=True)
        self.db_path = self.data / "lostcloud.sqlite3"
        self.initialize()

    def connect(self):
        return connect_database(self.db_path, row_factory=sqlite3.Row)

    def initialize(self):
        with self.connect() as con:
            initialize_schema(con)
        try:
            os.chmod(self.db_path, 0o600)
            os.chmod(self.data, 0o700)
        except OSError:
            pass
