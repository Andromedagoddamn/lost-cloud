"""Bounded cache of read responses for the current SQLite generation."""

import sqlite3
from collections import OrderedDict
from contextlib import asynccontextmanager, closing
from threading import Lock

from fastapi.responses import JSONResponse, Response


class ReadCache:
    def __init__(self, path):
        self.path = path
        self.lock = Lock()
        self.connection = None
        self.version = None
        self.entries = OrderedDict()

    @asynccontextmanager
    async def lifespan(self, app):
        with closing(sqlite3.connect(self.path, check_same_thread=False)) as connection:
            self.connection = connection
            try:
                yield
            finally:
                with self.lock:
                    self.connection = None
                    self.version = None
                    self.entries.clear()

    def get(self, key, build, *, revision=None):
        if key is None:
            return build()
        with self.lock:
            connection = self.connection
            if connection is not None:
                # This value is only comparable on one connection. It also detects
                # commits from the standalone likes-order process and other writers.
                version = connection.execute("PRAGMA data_version").fetchone()[0]
                if self.version != version:
                    self.entries.clear()
                    self.version = version
                entry = self.entries.get(key)
                if entry is not None and entry[0] == revision:
                    self.entries.move_to_end(key)
                    return entry[1]

        value = build()
        if connection is not None:
            with self.lock:
                if connection is self.connection and version == self.version:
                    self.entries[key] = (revision, value)
                    self.entries.move_to_end(key)
                    if len(self.entries) > 24:
                        self.entries.popitem(last=False)
        return value

    def json(self, key, build, *, revision=None):
        content = self.get(key, lambda: JSONResponse(build()).body, revision=revision)
        return Response(content, media_type="application/json")
