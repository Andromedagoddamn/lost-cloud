"""Apply a tested staged backend only after the current sync has finished."""

import json
import shutil
import subprocess
import time
import urllib.request
from datetime import datetime, timezone

from maintenance import project_root


def read_status():
    with urllib.request.urlopen("http://127.0.0.1:8765/api/status", timeout=10) as response:
        return json.load(response)


def wait_until_idle():
    while True:
        try:
            if not read_status()["sync_running"]:
                return
        except Exception:
            pass
        time.sleep(30)


def main():
    root = project_root()
    staged = root / "staging/backend"
    if not (staged / "app.py").is_file():
        raise RuntimeError("No staged backend/app.py found.")
    wait_until_idle()

    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    backup = root / ("backend-before-update-" + stamp)
    backend = root / "backend"
    ignore = shutil.ignore_patterns("__pycache__")
    shutil.copytree(backend, backup, ignore=ignore)
    shutil.copytree(staged, backend, dirs_exist_ok=True, ignore=ignore)
    subprocess.run(["systemctl", "--user", "restart", "lostcloud.service"], check=True)
    for _ in range(30):
        try:
            read_status()
            print("Backend update deployed; archive preserved. Backup: " + str(backup), flush=True)
            return
        except Exception:
            time.sleep(1)
    raise RuntimeError(
        "Updated service did not become ready; inspect journal. Backup: " + str(backup)
    )


if __name__ == "__main__":
    main()
