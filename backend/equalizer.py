"""Cache seekable AAC versions for players that use native audio output."""

import hashlib
import os
import re
import stat
import subprocess
import tempfile
import time
from concurrent.futures import Future
from functools import lru_cache
from pathlib import Path
from threading import BoundedSemaphore, Lock

FREQUENCIES = (60, 250, 1000, 4000, 12000)
CACHE_BYTES = 256 * 1024 * 1024
RECENT_NS = 60 * 1_000_000_000
RENDER_TIMEOUT = 45


@lru_cache(maxsize=2)
def encoder_options(fast=False):
    encoders = subprocess.check_output(
        ["ffmpeg", "-hide_banner", "-encoders"], stderr=subprocess.DEVNULL, timeout=5
    )
    if b" libfdk_aac " in encoders:
        return ["-c:a", "libfdk_aac"] + (["-afterburner", "0"] if fast else [])
    return ["-c:a", "aac"]


def parse_gains(profile):
    if not re.fullmatch(r"-?\d{1,2}(,-?\d{1,2}){4}", profile, flags=re.ASCII):
        raise ValueError("Expected five gains")
    gains = tuple(map(int, profile.split(",")))
    if any(abs(gain) > 12 for gain in gains):
        raise ValueError("Gain outside range")
    return gains


def audio_filters(gains):
    filters = ["aresample=48000", f"volume={-max(0, *gains)}dB"]
    for frequency, gain, kind in zip(
        FREQUENCIES, gains, ("bass", "equalizer", "equalizer", "equalizer", "treble")
    ):
        if gain:
            filters.append(f"{kind}=f={frequency}:t=q:w=1:g={gain}")
    filters.append("alimiter=limit=0.98:level=false:latency=true")
    return ",".join(filters)


class WarmupBusy(Exception):
    pass


class EqualizedAudio:
    def __init__(self, directory):
        self.directory = directory
        self.fast = os.getenv("LOSTCLOUD_EQ_FAST") == "1"
        self.lock = Lock()
        self.prune_lock = Lock()
        self.slots = BoundedSemaphore(2)
        self.pending = {}
        self.last_hits = {}

        self.warmup_slot = Lock()

    def warm(self, source, gains):
        if not self.warmup_slot.acquire(blocking=False):
            raise WarmupBusy
        try:
            return self.render(source, gains)
        finally:
            self.warmup_slot.release()

    def render(self, source, gains):
        info = source.stat()
        identity = (source.name, info.st_ino, info.st_size, info.st_mtime_ns)
        # Keep existing full-quality renders, and never serve a fast render as one.
        key = hashlib.sha256(
            repr(("fast" if self.fast else 1, identity, gains)).encode()
        ).hexdigest()
        target = self.directory / (key + ".m4a")
        with self.lock:
            try:
                cached = target.stat()
            except FileNotFoundError:
                cached = None
            if cached and stat.S_ISREG(cached.st_mode):
                now = time.time_ns()
                # Keep the full streaming grace period even between disk updates.
                self.last_hits[target] = now
                if now - cached.st_atime_ns >= RECENT_NS:
                    os.utime(target, ns=(now, cached.st_mtime_ns))
                return target
            pending = self.pending.get(key)
            if pending is None:
                job = self.pending[key] = Future()
        if pending is not None:
            return pending.result()
        try:
            with self.slots:
                self.directory.mkdir(mode=0o700, parents=True, exist_ok=True)
                self._encode(source, gains, target)
            with self.prune_lock:
                self._prune(target)
            job.set_result(target)
            return target
        except Exception as exc:
            job.set_exception(exc)
            raise
        finally:
            with self.lock:
                del self.pending[key]

    def _encode(self, source, gains, target):
        with tempfile.NamedTemporaryFile(suffix=".tmp", dir=self.directory, delete=False) as file:
            temporary = Path(file.name)
        try:
            subprocess.run(
                [
                    "ffmpeg",
                    "-nostdin",
                    "-v",
                    "error",
                    "-y",
                    "-filter_threads",
                    "1",
                    "-i",
                    str(source),
                    "-map",
                    "0:a:0",
                    "-af",
                    audio_filters(gains),
                    *encoder_options(self.fast),
                    "-b:a",
                    "192k",
                    "-movflags",
                    "+faststart",
                    "-f",
                    "ipod",
                    str(temporary),
                ],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=RENDER_TIMEOUT,
                check=True,
            )
            temporary.replace(target)
        finally:
            temporary.unlink(missing_ok=True)

    def _prune(self, target):
        # Snapshot without the render lock. A hit can refresh an eviction candidate
        # during the scan, so check it again under the lock before unlinking it.
        cutoff = time.time_ns() - RECENT_NS
        with self.lock:
            self.last_hits = {path: hit for path, hit in self.last_hits.items() if hit >= cutoff}
        files = []
        for path in self.directory.glob("*.m4a"):
            try:
                files.append((path, path.stat()))
            except FileNotFoundError:
                continue
        total = sum(info.st_size for _, info in files)
        for path, info in sorted(files, key=lambda item: item[1].st_atime_ns):
            if total <= CACHE_BYTES or info.st_atime_ns >= cutoff:
                break
            if path == target:
                continue
            with self.lock:
                if path in self.last_hits:
                    continue
                try:
                    current = path.stat()
                    if current.st_atime_ns >= cutoff or current.st_ino != info.st_ino:
                        continue
                    path.unlink()
                except FileNotFoundError:
                    pass
            total -= info.st_size
