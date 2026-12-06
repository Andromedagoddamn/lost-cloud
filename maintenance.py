"""Shared paths and atomic JSON publishing for optional background helpers."""

import json
import os
from pathlib import Path


def project_root():
    return Path(os.environ.get("LOSTCLOUD_ROOT", Path(__file__).resolve().parent)).resolve()


def write_snapshot(path, value):
    path = Path(path)
    temporary = path.with_name("." + path.name + ".tmp")
    temporary.write_text(json.dumps(value), encoding="utf-8")
    os.replace(temporary, path)


def publish_snapshot(dist, filename, value):
    if dist.is_dir():
        write_snapshot(dist / filename, value)
