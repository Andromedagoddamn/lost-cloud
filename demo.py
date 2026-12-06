"""Generate a local demo library using only original test tones and graphics."""

import math
import os
import struct
import wave
from datetime import datetime, timedelta, timezone
from pathlib import Path

from backend.storage import Archive

TRACKS = (
    ("Soft Signal", "Vela North", "#342b56", "#ddf296"),
    ("Glass Arcade", "Form Field", "#173e50", "#74e4c4"),
    ("Night Transit", "Luma Coast", "#5a3052", "#f6ba8b"),
    ("Low Orbit", "Vela North", "#333853", "#a4c6ff"),
    ("Still Water", "Mira Vale", "#244531", "#e4acf3"),
    ("Copper Light", "Polaris Club", "#683c36", "#ffcda9"),
)


def make_demo():
    dest = Path(os.environ.get("LOSTCLOUD_DATA", "demo-data")).resolve()
    if dest.exists() and (not dest.is_dir() or any(dest.iterdir())):
        raise SystemExit("Demo requires an empty directory; set LOSTCLOUD_DATA to a new path.")
    archive = Archive(dest)
    rate = 16_000
    with archive.connect() as con:
        for i, (title, artist, dark, light) in enumerate(TRACKS, start=1):
            audio = f"tone-{i}.wav"
            art = f"cover-{i}.svg"
            duration = 8 + i
            with wave.open(str(archive.audio / audio), "wb") as track:
                track.setparams((1, 2, rate, 0, "NONE", "not compressed"))
                track.writeframes(
                    b"".join(
                        struct.pack(
                            "<h",
                            int(1900 * math.sin(2 * math.pi * (110 + i * 19) * n / rate)
                                * min(1.0, n / 1200, (rate * duration - n) / 1800)),
                        )
                        for n in range(rate * duration)
                    )
                )
            (archive.artwork / art).write_text(
                f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256">'
                f'<rect width="256" height="256" fill="{dark}"/>'
                f'<circle cx="{82 + i * 13}" cy="119" r="{31 + i * 8}" fill="{light}"/>'
                f'<path d="M25 214H231M25 225H180" stroke="{light}" opacity=".7"/>'
                f'</svg>',
                encoding="utf-8",
            )
            now = (datetime.now(timezone.utc) - timedelta(days=i)).isoformat()
            con.execute(
                """INSERT INTO tracks
                   (id,title,artist,duration,artwork_file,permalink_url,audio_file,
                   downloaded_at,added_at,availability,liked_at,likes_position)
                   VALUES (?,?,?,?,?,?,?,?,?,?,?,?)""",
                (str(100 + i), title, artist, duration, art,
                 f"https://example.invalid/demo/{i}", audio, now, now, "available", now, i),
            )
    print("Demo created. Run the server with LOSTCLOUD_DATA pointing to the same directory.")


if __name__ == "__main__":
    make_demo()
