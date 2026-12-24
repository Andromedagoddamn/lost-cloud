"""Create and upgrade the archive schema on startup."""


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
    CREATE INDEX IF NOT EXISTS run_tracks_status_track ON run_tracks(status, track_id);
    CREATE INDEX IF NOT EXISTS run_tracks_run_status ON run_tracks(run_id, status);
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
    CREATE INDEX IF NOT EXISTS listening_events_started_at
      ON listening_events (started_at);
    CREATE INDEX IF NOT EXISTS tracks_library_order ON tracks (added_at DESC, id DESC)
      WHERE permalink_url NOT LIKE '%/sets/%';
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
