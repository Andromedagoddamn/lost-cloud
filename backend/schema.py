"""Create and upgrade the archive schema on startup."""

# The catalog also honors the likes revision published through settings.
READ_DOMAINS = {
    "catalog": ("tracks", "settings"),
    "status": ("tracks", "settings", "runs"),
    "listening": ("listening_events", "tracks", "artist_tracks", "run_tracks"),
    "recommendations": ("tracks", "listening_events"),
    "sync": ("runs", "run_tracks"),
}


def initialize_schema(con):
    con.executescript("""
    PRAGMA journal_mode=WAL;
    CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS deleted_tracks (id TEXT PRIMARY KEY, deleted_at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS tracks (
      id TEXT PRIMARY KEY, title TEXT NOT NULL, artist TEXT NOT NULL,
      duration REAL, artwork_source TEXT, artwork_file TEXT, permalink_url TEXT NOT NULL,
      audio_file TEXT, downloaded_at TEXT, added_at TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS runs (
      id INTEGER PRIMARY KEY AUTOINCREMENT, started_at TEXT NOT NULL, finished_at TEXT,
      status TEXT NOT NULL, error TEXT
    );
    CREATE TABLE IF NOT EXISTS run_tracks (
      run_id INTEGER NOT NULL, track_id TEXT NOT NULL, title TEXT NOT NULL,
      artist TEXT NOT NULL, status TEXT NOT NULL, error TEXT,
      PRIMARY KEY (run_id, track_id)
    );
    CREATE INDEX IF NOT EXISTS run_tracks_downloaded ON run_tracks(run_id)
      WHERE status='downloaded';
    CREATE INDEX IF NOT EXISTS run_tracks_run_status ON run_tracks(run_id, status);
    CREATE INDEX IF NOT EXISTS run_tracks_status_track ON run_tracks(status, track_id);
    CREATE TABLE IF NOT EXISTS artist_tracks (
      id TEXT PRIMARY KEY, title TEXT NOT NULL, artist TEXT NOT NULL,
      duration REAL, artwork_url TEXT, permalink_url TEXT NOT NULL, released_at INTEGER, audio_file TEXT
    );
    CREATE TABLE IF NOT EXISTS listening_events (
      event_id TEXT NOT NULL PRIMARY KEY,
      track_id TEXT NOT NULL,
      started_at TEXT NOT NULL,
      seconds INTEGER NOT NULL CHECK (seconds BETWEEN 1 AND 2147483647)
    );
    CREATE INDEX IF NOT EXISTS listening_events_range
      ON listening_events (started_at, track_id, seconds);
    DROP INDEX IF EXISTS listening_events_started_at;
    -- Store the playlist check once so status can read audio_file from
    -- the catalog's ordering index without duplicating permalink URLs.
    CREATE INDEX IF NOT EXISTS tracks_library_catalog
      ON tracks ((permalink_url NOT LIKE '%/sets/%'), added_at DESC, id DESC, audio_file);
    DROP INDEX IF EXISTS tracks_library_order;
    CREATE TABLE IF NOT EXISTS read_revisions (
      name TEXT PRIMARY KEY, version INTEGER NOT NULL
    ) WITHOUT ROWID;
    UPDATE runs SET status='interrupted', finished_at=datetime('now'),
      error='Синхронизация прервана перезапуском сервера.' WHERE status='running';
    """)
    columns = {row["name"] for row in con.execute("PRAGMA table_info(tracks)")}
    for name, definition in (
        ("availability", "TEXT NOT NULL DEFAULT 'unknown'"),
        ("liked_at", "TEXT"),
        ("released_at", "INTEGER"),
        ("likes_position", "INTEGER"),
        ("local_only", "INTEGER NOT NULL DEFAULT 0"),
    ):
        if name not in columns:
            con.execute(f"ALTER TABLE tracks ADD COLUMN {name} {definition}")

    # Persistent triggers run in the writer's transaction, including external
    # writers such as likes-order.py. A rollback undoes the increment too.
    for table in sorted(set().union(*READ_DOMAINS.values())):
        con.execute("INSERT OR IGNORE INTO read_revisions VALUES (?, 0)", (table,))
        for operation in ("INSERT", "UPDATE", "DELETE"):
            con.execute(f"""
                CREATE TRIGGER IF NOT EXISTS revision_{table}_{operation}
                AFTER {operation} ON {table}
                BEGIN
                  UPDATE read_revisions SET version = version + 1 WHERE name = '{table}';
                END
            """)
