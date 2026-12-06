"""Refresh the archived order between manual synchronizations."""

import time

from backend import provider
from backend.likes import save_likes_order
from backend.storage import connect_database
from maintenance import project_root, publish_snapshot


def read_revision(con):
    settings = dict(
        con.execute("SELECT key,value FROM settings WHERE key IN ('profile_url', 'oauth_token')")
    )
    latest = con.execute("SELECT id, status FROM runs ORDER BY id DESC LIMIT 1").fetchone()
    return settings, latest


def refresh_order(db_path, revision, dist):
    settings, _ = revision
    likes = list(provider.likes(settings["profile_url"], settings.get("oauth_token")))
    with connect_database(db_path) as con:
        con.execute("BEGIN IMMEDIATE")
        if read_revision(con) != revision:
            return False
        ids = save_likes_order(con, likes)
    publish_snapshot(dist, "likes-order.json", {"ids": ids})
    return True


def main():
    root = project_root()
    db_path = root / "data/lostcloud.sqlite3"
    dist = root / "frontend/dist"
    last, last_revision = 0, None
    retry_at = 0
    while True:
        try:
            with connect_database(db_path) as con:
                settings, latest = read_revision(con)
            revision = (settings, latest)
            if (
                time.monotonic() >= retry_at
                and settings.get("profile_url")
                and (latest is None or latest[1] != "running")
                and (time.monotonic() - last >= 300 or revision != last_revision)
            ):
                if refresh_order(db_path, revision, dist):
                    last, last_revision = time.monotonic(), revision
        except Exception:
            retry_at = time.monotonic() + 30
        time.sleep(5)


if __name__ == "__main__":
    main()
