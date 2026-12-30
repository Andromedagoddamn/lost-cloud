import math
import os
import shutil
import sqlite3
import subprocess
import wave
from array import array
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Event
from unittest.mock import Mock

import pytest
from fastapi.testclient import TestClient

from backend import equalizer
from backend.app import create_app
from backend.equalizer import EqualizedAudio, WarmupBusy


def test_rapid_equalizer_hits_only_refresh_stale_atime_once(tmp_path, monkeypatch):
    processor = EqualizedAudio(tmp_path / "cache")
    source = tmp_path / "source.wav"
    source.touch()
    gains = (5, 0, 0, 0, 0)
    monkeypatch.setattr(processor, "_encode", lambda source, gains, target: target.touch())
    target = processor.render(source, gains)
    mtime = target.stat().st_mtime_ns
    utime = Mock(wraps=os.utime)
    monkeypatch.setattr(os, "utime", utime)
    assert processor.render(source, gains) == target
    utime.assert_not_called()
    os.utime(target, ns=(0, mtime))
    utime.reset_mock()
    for _ in range(5):
        assert processor.render(source, gains) == target
    utime.assert_called_once()
    assert target.stat().st_mtime_ns == mtime


def test_pruning_allows_hits_and_rechecks_stale_candidates(tmp_path, monkeypatch):
    processor = EqualizedAudio(tmp_path / "cache")
    ready, new = tmp_path / "ready.wav", tmp_path / "new.wav"
    ready.touch()
    new.touch()
    gains = (5, 0, 0, 0, 0)
    monkeypatch.setattr(processor, "_encode", lambda src, gains, path: path.write_bytes(b"aac"))
    cached = processor.render(ready, gains)
    stale = processor.directory / "stale.m4a"
    stale.write_bytes(b"old")
    recent = processor.directory / "recent.m4a"
    recent.write_bytes(b"recent")
    os.utime(cached, (1, 1))
    os.utime(stale, (2, 2))
    scanned, resume = Event(), Event()
    glob = Path.glob

    def paused_scan(directory, pattern):
        if directory == processor.directory and pattern == "*.m4a":
            yield cached
            scanned.set()
            assert resume.wait(5)
            yield directory / "already-gone.m4a"
        yield from (path for path in glob(directory, pattern) if path != cached)

    monkeypatch.setattr(Path, "glob", paused_scan)
    monkeypatch.setattr(equalizer, "CACHE_BYTES", 1)
    with ThreadPoolExecutor(2) as pool:
        rendering = pool.submit(processor.render, new, gains)
        try:
            assert scanned.wait(2)
            assert pool.submit(processor.render, ready, gains).result(2) == cached
        finally:
            resume.set()
        assert rendering.result(2).is_file()
    assert cached.is_file() and recent.is_file()
    assert not stale.exists()


def test_throttled_hit_still_protects_stream_for_a_minute(tmp_path, monkeypatch):
    processor = EqualizedAudio(tmp_path / "cache")
    source = tmp_path / "source.wav"
    source.touch()
    gains = (5, 0, 0, 0, 0)
    monkeypatch.setattr(processor, "_encode", lambda src, gains, path: path.write_bytes(b"aac"))
    cached = processor.render(source, gains)
    atime = cached.stat().st_atime_ns
    clock = Mock()
    monkeypatch.setattr(equalizer, "time", clock)
    monkeypatch.setattr(equalizer, "CACHE_BYTES", 0)
    clock.time_ns.return_value = atime + 59_000_000_000
    assert processor.render(source, gains) == cached
    assert cached.stat().st_atime_ns == atime
    clock.time_ns.return_value = atime + 61_000_000_000
    processor._prune(None)
    assert cached.exists()
    clock.time_ns.return_value = atime + 120_000_000_000
    processor._prune(None)
    assert not cached.exists()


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


def test_fast_mode_is_opt_in_and_uses_a_separate_cache(tmp_path, monkeypatch):
    source = tmp_path / "audio.wav"
    source.touch()
    directory = tmp_path / "render"
    gains = (1, 0, 0, 0, 0)
    commands = []

    def encode(args, **kwargs):
        commands.append(args)

    monkeypatch.setattr(subprocess, "check_output", lambda *args, **kwargs: b" A....D libfdk_aac ")
    monkeypatch.setattr(subprocess, "run", encode)
    equalizer.encoder_options.cache_clear()
    try:
        monkeypatch.delenv("LOSTCLOUD_EQ_FAST", raising=False)
        full = EqualizedAudio(directory).render(source, gains)
        assert "libfdk_aac" in commands[0] and "-afterburner" not in commands[0]
        monkeypatch.setenv("LOSTCLOUD_EQ_FAST", "1")
        fast = EqualizedAudio(directory).render(source, gains)
        assert fast != full and commands[1][commands[1].index("-afterburner") + 1] == "0"
        monkeypatch.setenv("LOSTCLOUD_EQ_FAST", "0")
        assert EqualizedAudio(directory).render(source, gains) == full
        assert len(commands) == 2
        equalizer.encoder_options.cache_clear()
        monkeypatch.setattr(subprocess, "check_output", lambda *args, **kwargs: b" A....D aac ")
        assert equalizer.encoder_options(True) == ["-c:a", "aac"]
    finally:
        equalizer.encoder_options.cache_clear()
