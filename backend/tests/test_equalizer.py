import math
import shutil
import sqlite3
import subprocess
import wave
from array import array
from concurrent.futures import ThreadPoolExecutor
from threading import Event

import pytest
from fastapi.testclient import TestClient

from backend.app import create_app
from backend.equalizer import EqualizedAudio, WarmupBusy


def test_ready_and_independent_tracks_do_not_wait_for_active_encoding(tmp_path, monkeypatch):
    processor = EqualizedAudio(tmp_path / "cache")
    sources = [tmp_path / name for name in ("ready.wav", "warming.wav", "requested.wav")]
    for source in sources:
        source.touch()
    ready, warming, requested = sources
    started, finish = Event(), Event()

    def encode(source, gains, target):
        if source == warming:
            started.set()
            assert finish.wait(5)
        target.write_bytes(source.name.encode())

    monkeypatch.setattr(processor, "_encode", encode)
    gains = (5, 0, 0, 0, 0)
    cached = processor.render(ready, gains)
    with ThreadPoolExecutor(max_workers=3) as pool:
        prefetch = pool.submit(processor.warm, warming, gains)
        try:
            assert started.wait(2)
            with pytest.raises(WarmupBusy):
                processor.warm(requested, gains)
            assert pool.submit(processor.render, ready, gains).result(timeout=2) == cached
            result = pool.submit(processor.render, requested, gains).result(timeout=2)
            assert result.read_bytes() == b"requested.wav"
        finally:
            finish.set()
        assert prefetch.result(timeout=2).read_bytes() == b"warming.wav"


def test_equalized_audio_is_filtered_and_supports_ranges(tmp_path):
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        pytest.skip("FFmpeg is required to encode equalized audio.")

    client = TestClient(create_app(tmp_path))
    rate = 48000
    samples = array(
        "h",
        (
            round(
                4000 * (math.sin(math.tau * 45 * i / rate) + math.sin(math.tau * 1000 * i / rate))
            )
            for i in range(rate)
        ),
    )
    source = tmp_path / "audio" / "1.wav"
    with wave.open(str(source), "wb") as file:
        file.setparams((1, 2, rate, 0, "NONE", ""))
        file.writeframes(samples.tobytes())
    with sqlite3.connect(tmp_path / "lostcloud.sqlite3") as db:
        db.execute(
            """INSERT INTO tracks (id, title, artist, permalink_url, audio_file, added_at)
               VALUES ('1', 'Test', 'Test', 'https://soundcloud.com/test/track', '1.wav', '2026')"""
        )

    original = client.get("/api/audio/1")
    assert original.content == source.read_bytes()
    assert client.get("/api/audio/1?eq=13,0,0,0,0").status_code == 422
    url = "/api/audio/1?eq=12,0,0,0,0"
    prepared = client.head(url)
    filtered = client.get(url)
    assert prepared.status_code == filtered.status_code == 200
    assert filtered.headers["Content-Type"] == "audio/mp4"
    partial = client.get(url, headers={"Range": "bytes=0-15", "If-Range": prepared.headers["ETag"]})
    assert partial.status_code == 206
    assert partial.content == filtered.content[:16]
    assert len(list((tmp_path / "equalized-audio").glob("*.m4a"))) == 1

    decoded = subprocess.run(
        [ffmpeg, "-v", "error", "-i", "pipe:0", "-f", "s16le", "pipe:1"],
        input=filtered.content,
        capture_output=True,
        check=True,
    ).stdout
    pcm = array("h", decoded)
    window = pcm[rate // 4 : rate * 3 // 4]

    def level(frequency):
        return abs(
            sum(
                sample * math.sin(math.tau * frequency * i / rate)
                for i, sample in enumerate(window)
            )
            + 1j
            * sum(
                sample * math.cos(math.tau * frequency * i / rate)
                for i, sample in enumerate(window)
            )
        )

    assert level(45) > 2 * level(1000)
