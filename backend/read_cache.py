"""Bounded read cache with per-key deduplication and SQLite change detection."""

import sqlite3
from collections import OrderedDict
from concurrent.futures import Future
from contextlib import asynccontextmanager, closing
from threading import Lock

from fastapi.responses import JSONResponse, Response

from .schema import READ_DOMAINS

try:
    import orjson
except ImportError:
    orjson = None


def json_bytes(value):
    if orjson is not None:
        try:
            return orjson.dumps(value)
        except TypeError:
            # Keep JSONResponse support for non-string keys and large integers.
            pass
    return JSONResponse(value).body


class ReadCache:
    def __init__(self, path):
        self.path = path
        self.lock = Lock()
        self.connection = None
        self.version = None
        self.revisions = {}
        self.entries = OrderedDict()
        self.pending = {}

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
                    self.revisions.clear()
                    self.entries.clear()
                    self.pending.clear()

    def _version(self, domain):
        # data_version is comparable only on this long-lived connection. Read
        # counters together, and only when some writer has committed.
        version = self.connection.execute("PRAGMA data_version").fetchone()[0]
        if domain is None:
            return version
        if version != self.version:
            self.revisions = dict(
                self.connection.execute("SELECT name, version FROM read_revisions")
            )
            self.version = version
        return tuple(self.revisions[table] for table in READ_DOMAINS[domain])

    def get(self, key, build, *, revision=None, domain=None):
        """Use any commit by default, or a READ_DOMAINS group plus the caller's revision."""
        if key is None:
            return build()
        key = (domain, key)
        with self.lock:
            connection = self.connection
            if connection is not None:
                stamp = (self._version(domain), revision)
                entry = self.entries.get(key)
                if entry is not None and entry[0] == stamp:
                    self.entries.move_to_end(key)
                    return entry[1]

                flight = self.pending.get(key)
                owner = flight is None or flight[0] != stamp
                if owner:
                    flight = self.pending[key] = (stamp, Future())
                future = flight[1]

        if connection is None:
            return build()
        if not owner:
            return future.result()

        try:
            value = build()
        except BaseException as exc:
            future.set_exception(exc)
            raise
        else:
            future.set_result(value)
            return value
        finally:
            with self.lock:
                # A newer revision or a new lifespan may have replaced our build.
                if self.pending.get(key) is flight:
                    del self.pending[key]
                    if future.exception() is None:
                        self.entries[key] = (stamp, value)
                        self.entries.move_to_end(key)
                        if len(self.entries) > 24:
                            self.entries.popitem(last=False)

    def json(self, key, build, *, revision=None, domain=None):
        content = self.get(key, lambda: json_bytes(build()), revision=revision, domain=domain)
        return Response(content, media_type="application/json")
