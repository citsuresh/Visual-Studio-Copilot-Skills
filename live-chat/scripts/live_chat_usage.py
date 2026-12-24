"""Local numeric VS usage, immutable live-period baseline, and increase-only animation."""
from __future__ import annotations
import argparse
import ctypes
from ctypes import wintypes
from dataclasses import dataclass
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation
import json
import math
import os
from pathlib import Path
import time
from uuid import UUID, uuid4


@dataclass(frozen=True)
class UsageSnapshot:
    state: str
    credits: Decimal | None
    detail: str
    scope: str = ""
    updated: datetime | None = None


def _json(path):
    with open(path, "rb") as handle:
        raw = handle.read(4097)
    if len(raw) > 4096:
        raise ValueError("usage file exceeds its size limit")
    value = json.loads(raw.decode("utf-8-sig"), parse_float=Decimal)
    if not isinstance(value, dict):
        raise ValueError("usage file must be an object")
    return value


def _atomic(path, text):
    temporary = path.with_name(path.name + "." + uuid4().hex + ".tmp")
    try:
        temporary.write_text(text, encoding="utf-8")
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


def _guid(value):
    try:
        return isinstance(value, str) and len(value) == 36 and str(UUID(value)) == value.lower()
    except ValueError:
        return False


def _integer(value, minimum=0):
    return isinstance(value, int) and not isinstance(value, bool) and minimum <= value <= 2147483647


def _stamp(value):
    if not isinstance(value, str):
        raise ValueError("usage timestamp must be text")
    stamp = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if stamp.tzinfo is None:
        raise ValueError("usage timestamp needs a timezone")
    return stamp


def _credits(value, baseline=False):
    if isinstance(value, bool) or not isinstance(value, (int, Decimal, str) if baseline else (int, Decimal)):
        raise ValueError("credits must be a finite nonnegative number")
    credits = Decimal(value)
    if not credits.is_finite() or not 0 <= credits < Decimal("1e15"):
        raise ValueError("credits are outside the supported numeric range")
    return credits


def process_matches(pid, created, session):
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.OpenProcess.argtypes = (wintypes.DWORD, wintypes.BOOL, wintypes.DWORD)
    kernel.OpenProcess.restype = wintypes.HANDLE
    kernel.GetProcessTimes.argtypes = (wintypes.HANDLE,) + (ctypes.POINTER(ctypes.c_ulonglong),) * 4
    kernel.GetProcessTimes.restype = wintypes.BOOL
    kernel.ProcessIdToSessionId.argtypes = (wintypes.DWORD, ctypes.POINTER(wintypes.DWORD))
    kernel.ProcessIdToSessionId.restype = wintypes.BOOL
    kernel.WaitForSingleObject.argtypes = (wintypes.HANDLE, wintypes.DWORD)
    kernel.WaitForSingleObject.restype = wintypes.DWORD
    kernel.CloseHandle.argtypes = (wintypes.HANDLE,)
    kernel.CloseHandle.restype = wintypes.BOOL
    handle = kernel.OpenProcess(0x1000 | 0x100000, False, pid)
    if not handle:
        return False
    try:
        times = [ctypes.c_ulonglong() for _ in range(4)]
        owner_session, current_session = wintypes.DWORD(), wintypes.DWORD()
        return (kernel.WaitForSingleObject(handle, 0) == 258
                and bool(kernel.GetProcessTimes(handle, *(ctypes.byref(value) for value in times)))
                and str(times[0].value) == created
                and bool(kernel.ProcessIdToSessionId(pid, ctypes.byref(owner_session)))
                and bool(kernel.ProcessIdToSessionId(os.getpid(), ctypes.byref(current_session)))
                and owner_session.value == session == current_session.value)
    finally:
        kernel.CloseHandle(handle)


def _config(folder):
    config = _json(folder / "usage-config.json")
    if (not _integer(config.get("schema"), 1) or config["schema"] != 1
            or not _guid(config.get("scopeId")) or not _guid(config.get("chat"))):
        raise ValueError("invalid usage configuration")
    if folder.name.lower() != config["chat"].lower():
        raise ValueError("usage configuration belongs to another chat folder")
    if (not _integer(config.get("vsProcessId")) or not _integer(config.get("windowsSessionId"))
            or not isinstance(config.get("vsCreatedFileTime"), str)
            or (config["vsProcessId"] and not config["vsCreatedFileTime"].isdigit())):
        raise ValueError("invalid Visual Studio ownership configuration")
    return config


def read_raw(folder, config, *, now=None, verify_process=process_matches):
    scope = config["scopeId"]
    if (folder / "closed.flag").exists() or (folder / "stop.flag").exists():
        return UsageSnapshot("unavailable", None, "Live chat is closed.", scope)
    if not config["vsProcessId"]:
        return UsageSnapshot("unavailable", None, "Start with -VsProcessId for the intended Visual Studio instance.", scope)
    try:
        data = _json(folder / "usage.json")
        if (not _integer(data.get("schema"), 1) or data["schema"] != 1
                or not _integer(data.get("vsProcessId"), 1) or not _integer(data.get("windowsSessionId"))):
            raise ValueError("invalid usage snapshot metadata")
        if any(data.get(key) != config.get(key) for key in ("scopeId", "chat", "vsProcessId", "vsCreatedFileTime", "windowsSessionId")):
            return UsageSnapshot("unavailable", None, "Waiting for the matching Visual Studio/chat publisher.", scope)
        if not verify_process(config["vsProcessId"], config["vsCreatedFileTime"], config["windowsSessionId"]):
            return UsageSnapshot("unavailable", None, "The Visual Studio owner stopped or its PID changed.", scope)
        state = data.get("state")
        if state not in ("available", "unavailable", "paused"):
            raise ValueError("invalid usage snapshot state")
        credits = _credits(data["credits"]) if data.get("credits") is not None else None
        if state in ("available", "paused") and credits is None:
            raise ValueError("an available usage snapshot needs credits")
        stamp = _stamp(data.get("updatedUtc"))
        age = ((now or datetime.now(timezone.utc)) - stamp).total_seconds()
        if age < -2:
            raise ValueError("usage timestamp is in the future")
        detail = data.get("detail")
        if not isinstance(detail, str) or len(detail) > 256:
            raise ValueError("invalid usage status detail")
        if age > 10:
            return UsageSnapshot("stale", credits if state != "unavailable" else None, "VS usage updates are stale.", scope, stamp)
        return UsageSnapshot(state, credits if state != "unavailable" else None, detail, scope, stamp)
    except FileNotFoundError:
        return UsageSnapshot("unavailable", None, "Enable our Live Chat Usage Bridge in the pinned VS instance.", scope)
    except (OSError, UnicodeError, ValueError, InvalidOperation, KeyError, TypeError) as error:
        return UsageSnapshot("error", None, "Usage snapshot error: " + str(error), scope)


def read_usage(folder, *, now=None, verify_process=process_matches):
    folder = Path(folder)
    scope = ""
    try:
        config = _config(folder)
        scope = config["scopeId"]
        raw = read_raw(folder, config, now=now, verify_process=verify_process)
        if raw.state in ("unavailable", "error"):
            return raw
        if config.get("baselineState") != "available":
            detail = config.get("baselineDetail", "No trustworthy starting baseline; stop and start after enabling the bridge.")
            if not isinstance(detail, str) or len(detail) > 256:
                raise ValueError("invalid baseline status detail")
            return UsageSnapshot("unavailable", None, detail, scope)
        baseline = _credits(config.get("baselineCredits"), baseline=True)
        captured = _stamp(config.get("baselineCapturedUtc"))
        if captured > (now or datetime.now(timezone.utc)):
            raise ValueError("starting baseline timestamp is in the future")
        if raw.updated < captured:
            return UsageSnapshot("unavailable", None, "Waiting for a sample after the live-chat starting baseline.", scope)
        reset_file = folder / "usage-reset.txt"
        if reset_file.exists():
            with reset_file.open(encoding="utf-8") as handle:
                reset = handle.read(40).strip()
            if not _guid(reset):
                raise ValueError("invalid usage reset marker")
            if reset == scope:
                return UsageSnapshot("reset", None, "VS counter reset; stop and start for a new baseline.", scope)
        if raw.credits is None:
            return raw
        if raw.credits < baseline:
            _atomic(reset_file, scope)
            return UsageSnapshot("reset", None, "VS counter reset; stop and start for a new baseline.", scope)
        return UsageSnapshot(raw.state, raw.credits - baseline, raw.detail, scope, raw.updated)
    except FileNotFoundError:
        return UsageSnapshot("unavailable", None, "No live usage connection is configured.", scope)
    except (OSError, UnicodeError, ValueError, InvalidOperation, TypeError) as error:
        return UsageSnapshot("error", None, "Usage configuration error: " + str(error), scope)


def capture_baseline(folder, *, timeout=2.0, now=lambda: datetime.now(timezone.utc),
                     clock=time.monotonic, sleep=time.sleep, verify_process=process_matches):
    folder = Path(folder)
    config = _config(folder)
    if config.get("baselineState") != "pending":
        return {"state": config.get("baselineState", "unavailable"), "detail": "Existing baseline preserved."}
    requested = now()
    deadline = clock() + timeout
    raw = UsageSnapshot("unavailable", None, "No fresh VS baseline at live-chat start; stop and start after enabling our bridge.")
    while True:
        sample = read_raw(folder, config, now=now(), verify_process=verify_process)
        if (folder / "closed.flag").exists() or (folder / "stop.flag").exists():
            return {"state": "unavailable", "detail": "Live chat closed while capturing its starting baseline."}
        if sample.state == "available" and sample.updated >= requested:
            raw = sample
            break
        if sample.state == "error" or clock() >= deadline:
            if sample.state == "error":
                raw = sample
            break
        sleep(0.05)
    current = _config(folder)
    if current != config:
        raise ValueError("usage scope changed while capturing the starting baseline")
    config["baselineState"] = "available" if raw.state == "available" else "unavailable"
    config["baselineDetail"] = raw.detail[:256]
    if raw.state == "available":
        config["baselineCredits"] = str(raw.credits)
        config["baselineCapturedUtc"] = raw.updated.isoformat()
    _atomic(folder / "usage-config.json", json.dumps(config, indent=1))
    return {"state": config["baselineState"], "detail": config["baselineDetail"],
            "capturedUtc": config.get("baselineCapturedUtc")}


def animations_enabled():
    enabled = wintypes.BOOL()
    if not ctypes.windll.user32.SystemParametersInfoW(0x1042, 0, ctypes.byref(enabled), 0):
        raise OSError("Windows animation preference could not be read; usage animation is disabled.")
    return bool(enabled.value)


class UsageAnimation:
    def __init__(self):
        self.snapshot = UsageSnapshot("unavailable", None, "Waiting for usage.")
        self.shown = self.target = self.start_value = None
        self.started = None
        self.duration = 0.6

    def accept(self, snapshot, now, animate):
        self.advance(now)
        if snapshot.scope != self.snapshot.scope:
            self.shown = self.target = None
        self.snapshot = snapshot
        if snapshot.state != "available":
            self.started = None
            self.shown = self.target = snapshot.credits if snapshot.state in ("stale", "paused") else None
            return
        value = snapshot.credits
        if value == self.target:
            if not animate:
                self.shown = self.target
                self.started = None
            return
        increase = self.target is not None and value > self.target
        self.start_value, self.target = self.shown, value
        if increase and animate:
            self.started = now
        else:
            self.shown, self.started = value, None

    def advance(self, now):
        if self.started is not None:
            progress = min(1.0, max(0.0, (now - self.started) / self.duration))
            self.shown = self.start_value + (self.target - self.start_value) * Decimal(str(1 - (1 - progress) ** 3))
            if progress >= 1:
                self.shown, self.started = self.target, None
        return self.started is not None

    def jitter(self, now):
        elapsed = now - self.started if self.started is not None else 0.4
        strength = max(0.0, 1 - elapsed / 0.4)
        return math.sin(elapsed * 90) * 1.3 * strength, math.cos(elapsed * 70) * strength, strength

    def label(self):
        prefix = "Current usage: "
        if self.shown is None:
            return prefix + "unavailable - " + self.snapshot.detail
        text = prefix + format(self.shown, ",.1f") + " credits"
        if self.snapshot.state == "stale" and self.snapshot.updated is not None:
            seconds = max(0, int((datetime.now(timezone.utc) - self.snapshot.updated).total_seconds()))
            age = str(seconds) + " s" if seconds < 60 else str(seconds // 60) + " min"
            text += " (last seen " + age + " ago)"
        elif self.snapshot.state != "available":
            text += " (" + self.snapshot.state + ")"
        return text


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dir", required=True)
    parser.add_argument("--capture-baseline", action="store_true", required=True)
    args = parser.parse_args()
    try:
        print(json.dumps(capture_baseline(args.dir)))
    except (OSError, ValueError, InvalidOperation) as error:
        parser.exit(2, "Usage baseline error: " + str(error) + "\n")
