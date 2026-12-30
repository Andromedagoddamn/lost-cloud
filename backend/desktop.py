"""Read the account view published by the local desktop helper."""

import json
import os
import re
import secrets
import time
from pathlib import Path

from fastapi import HTTPException


class Desktop:
    def __init__(self, path):
        self.root = Path(path)
        self.file = self.root / "library.json"
        self.command = self.root / "command"

    def snapshot(self):
        try:
            data = json.loads(self.file.read_text())
            generation = self.command.read_text() if self.command.exists() else ""
            if generation.startswith("stop") or (
                data.get("generation") != generation and not generation.startswith("refresh-")
            ):
                return {}
            if time.time() - data["updated"] / 1000 > 660:
                return {"state": "expired"}
            return data
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            return {}

    def send(self, action):
        self.root.mkdir(mode=0o700, parents=True, exist_ok=True)
        tmp = self.root / "command.tmp"
        tmp.write_text(action + "-" + secrets.token_hex(16))
        os.replace(tmp, self.command)
        if action == "stop":
            self.file.unlink(missing_ok=True)

    def library(self):
        data = self.snapshot()
        if data.get("state") != "connected":
            raise HTTPException(401, "Войдите в SoundCloud в окне на сервере.")
        items = []
        for group in data["items"]:
            entries = [
                e
                for e in group["entries"]
                if re.fullmatch(r"https://soundcloud\.com/[\w./%:-]+", e["url"])
            ]
            if entries:
                items.append({"title": group["title"], "entries": entries})
        return {"items": items}
