"""Archive directories, database lifecycle and schema migrations."""

import os
import sqlite3
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path

from .schema import initialize_schema


def now():
    return datetime.now(timezone.utc).isoformat()


def config(con):
    return {row["key"]: row["value"] for row in con.execute("SELECT key,value FROM settings")}


def safe_file(folder, filename):
    if not filename or Path(filename).name != filename:
        return None
    target = (folder / filename).resolve()
    return target if target.parent == folder.resolve() and target.is_file() else None


@contextmanager
def connect_database(path, *, row_factory=None):
    connection = sqlite3.connect(path, timeout=30)
    connection.row_factory = row_factory
    try:
        with connection:
            yield connection
    finally:
        connection.close()


class Archive:
    def __init__(self, data_dir=None):
        self.data = Path(data_dir or os.environ.get("LOSTCLOUD_DATA", "./data")).resolve()
        self.audio = self.data / "audio"
        self.artwork = self.data / "artwork"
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
