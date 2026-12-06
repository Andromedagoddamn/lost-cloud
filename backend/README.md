# Backend

See the [project quick start](../README.md) for running FastAPI and building
the frontend. The backend uses one Uvicorn worker and stores SQLite, audio and
artwork in the directory configured by `LOSTCLOUD_DATA`. Keep that directory
private. Provider settings may contain sensitive authentication data in an
older imported database.

Sync adds missing files and updates source availability. It does not delete
previously saved tracks merely because they disappeared from Likes. The API
and its browsers assume a trusted user; bind it to localhost by default.
