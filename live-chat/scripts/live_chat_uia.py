"""Optional fresh UIA current-response reads; no bridge or baseline dependency.

Only the displayed chat in pinned VS is observed. UIA cannot attest its chat GUID.
The reader thread owns one gated PowerShell process inside a kill-on-close job.
"""
from __future__ import annotations
import base64
import ctypes
from ctypes import wintypes
from contextlib import contextmanager
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation
import json
import os
import queue
import re
from pathlib import Path
import subprocess
import threading
import time

from live_chat_usage import UsageSnapshot, _config, _credits, _integer, _stamp, process_matches

SOURCE = "meter-uia-response"
OWNER_KEYS = ("scopeId", "chat", "vsProcessId", "vsCreatedFileTime", "windowsSessionId")
AVAILABLE_DETAIL = "Current response of the displayed chat in pinned Visual Studio."


VALIDATION_CODES = frozenset(("snapshot-object", "schema-source", "owner-metadata", "timestamp-invalid",
    "timestamp-not-utc", "timestamp-future", "state-invalid", "unavailable-values", "credits-invalid",
    "response-id-invalid", "output-too-large", "config-invalid"))


class ResponseValidationError(ValueError):
    def __init__(self, code):
        self.code = code if code in VALIDATION_CODES else "validation-invalid"
        super().__init__(self.code)


class ResponseCleanupError(OSError):
    def __init__(self, code):
        self.code = code if code in ("lock-timeout", "owned-helper-pending") else "cleanup-failure"
        super().__init__("UIA response cleanup failed (" + self.code + ").")


class HelperExitError(RuntimeError):
    def __init__(self, exit_code):
        self.exit_code = exit_code
        super().__init__("UIA response helper exited")


def safe_error_detail(error):
    """Fixed diagnostic codes only; never interpolate exception text or helper stderr."""
    if isinstance(error, ResponseCleanupError):
        return "UIA response cleanup failed (" + error.code + ")."
    if isinstance(error, HelperExitError):
        return "UIA response helper exited (exit-code=" + str(error.exit_code) + ")."
    if isinstance(error, json.JSONDecodeError):
        return "UIA response parser failed (json-invalid)."
    if isinstance(error, UnicodeError):
        return "UIA response parser failed (encoding-invalid)."
    if isinstance(error, ResponseValidationError):
        return "UIA response validation failed (" + error.code + ")."
    if isinstance(error, OSError):
        native = getattr(error, "winerror", None)
        if isinstance(native, int) and not isinstance(native, bool) and 0 <= native <= 4294967295:
            return "UIA response native failure (win32=" + str(native) + ")."
        if isinstance(error.errno, int):
            return "UIA response I/O failure (errno=" + str(error.errno) + ")."
        return "UIA response I/O failure (io-failure)."
    codes = {ValueError: "validation-invalid", TypeError: "type-invalid", KeyError: "metadata-missing",
             InvalidOperation: "numeric-invalid", RuntimeError: "runtime-failure"}
    return "UIA response reader error (" + codes.get(type(error), "reader-failure") + ")."


def decode_response(data, config, *, now=None, verify_process=process_matches):
    """Pure metadata/value decoder with injectable ownership verification for tests."""
    scope = config["scopeId"]
    if not isinstance(data, dict):
        raise ResponseValidationError("snapshot-object")
    if (not _integer(data.get("schema"), 1) or data["schema"] != 1
            or data.get("source") != SOURCE):
        raise ResponseValidationError("schema-source")
    if (not _integer(data.get("vsProcessId"), 1)
            or not _integer(data.get("windowsSessionId"))):
        raise ResponseValidationError("owner-metadata")
    if any(data.get(key) != config.get(key) for key in OWNER_KEYS):
        return UsageSnapshot("unavailable", None, "Response scope or owner does not match.", scope)
    try:
        stamp = _stamp(data.get("updatedUtc"))
    except (ValueError, TypeError) as error:
        raise ResponseValidationError("timestamp-invalid") from error
    if stamp.utcoffset().total_seconds() != 0:
        raise ResponseValidationError("timestamp-not-utc")
    age = ((now or datetime.now(timezone.utc)) - stamp).total_seconds()
    if age < -2:
        raise ResponseValidationError("timestamp-future")
    if age > 30:
        return UsageSnapshot("unavailable", None, "UIA response sample is stale.", scope, stamp)
    if not verify_process(config["vsProcessId"], config["vsCreatedFileTime"], config["windowsSessionId"]):
        return UsageSnapshot("unavailable", None, "Pinned Visual Studio owner is unavailable.", scope, stamp)
    state = data.get("state")
    if state not in ("available", "unavailable", "error"):
        raise ResponseValidationError("state-invalid")
    if state != "available":
        if data.get("credits") is not None or data.get("responseId") is not None:
            raise ResponseValidationError("unavailable-values")
        detail = "No unambiguous visible current response value."
        if state == "error":
            detail = data.get("detail")
            if not isinstance(detail, str) or not re.fullmatch(
                    r"UIA response probe failed \((?:config-invalid|access-denied|uia-failure|win32=[0-9]{1,10}|hresult=-?[0-9]{1,11})\)\.", detail):
                detail = "UIA response probe failed (unknown)."
        return UsageSnapshot(state, None, detail, scope, stamp)
    try:
        value = _credits(data.get("credits"))
    except (ValueError, TypeError, InvalidOperation) as error:
        raise ResponseValidationError("credits-invalid") from error
    response = data.get("responseId")
    if not _integer(response, 1):
        raise ResponseValidationError("response-id-invalid")
    return UsageSnapshot("available", value, AVAILABLE_DETAIL, scope + ":" + str(response), stamp)


class _BasicLimits(ctypes.Structure):
    _fields_ = [("PerProcessUserTimeLimit", ctypes.c_longlong),
                ("PerJobUserTimeLimit", ctypes.c_longlong), ("LimitFlags", wintypes.DWORD),
                ("MinimumWorkingSetSize", ctypes.c_size_t), ("MaximumWorkingSetSize", ctypes.c_size_t),
                ("ActiveProcessLimit", wintypes.DWORD), ("Affinity", ctypes.c_size_t),
                ("PriorityClass", wintypes.DWORD), ("SchedulingClass", wintypes.DWORD)]


class _IoCounters(ctypes.Structure):
    _fields_ = [(name, ctypes.c_ulonglong) for name in (
        "ReadOperationCount", "WriteOperationCount", "OtherOperationCount",
        "ReadTransferCount", "WriteTransferCount", "OtherTransferCount")]


class _ExtendedLimits(ctypes.Structure):
    _fields_ = [("BasicLimitInformation", _BasicLimits), ("IoInfo", _IoCounters),
                ("ProcessMemoryLimit", ctypes.c_size_t), ("JobMemoryLimit", ctypes.c_size_t),
                ("PeakProcessMemoryUsed", ctypes.c_size_t), ("PeakJobMemoryUsed", ctypes.c_size_t)]


class KillOnCloseJob:
    """Anonymous, non-inherited Windows job; assignment pins Popen's native handle."""
    def __init__(self):
        if os.name != "nt":
            raise OSError("UIA response jobs require Windows")
        self.kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        self.kernel.CreateJobObjectW.argtypes = (ctypes.c_void_p, wintypes.LPCWSTR)
        self.kernel.CreateJobObjectW.restype = wintypes.HANDLE
        self.kernel.SetInformationJobObject.argtypes = (wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD)
        self.kernel.SetInformationJobObject.restype = wintypes.BOOL
        self.kernel.AssignProcessToJobObject.argtypes = (wintypes.HANDLE, wintypes.HANDLE)
        self.kernel.AssignProcessToJobObject.restype = wintypes.BOOL
        self.kernel.CloseHandle.argtypes = (wintypes.HANDLE,)
        self.kernel.CloseHandle.restype = wintypes.BOOL
        self.handle = self.kernel.CreateJobObjectW(None, None)
        if not self.handle:
            raise ctypes.WinError(ctypes.get_last_error())
        limits = _ExtendedLimits()
        limits.BasicLimitInformation.LimitFlags = 0x2000  # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        if not self.kernel.SetInformationJobObject(self.handle, 9, ctypes.byref(limits), ctypes.sizeof(limits)):
            error = ctypes.WinError(ctypes.get_last_error())
            self.close()
            raise error
        self.assigned = False

    def assign(self, process):
        if self.assigned:
            raise ValueError("the response job already owns a helper")
        if not self.kernel.AssignProcessToJobObject(self.handle, wintypes.HANDLE(int(process._handle))):
            raise ctypes.WinError(ctypes.get_last_error())
        self.assigned = True

    def close(self):
        if self.handle:
            if not self.kernel.CloseHandle(self.handle):
                raise ctypes.WinError(ctypes.get_last_error())
            self.handle = None


class ResponseUsageReader:
    CADENCE = 0.4
    TIMEOUT = 12.0
    LOCK_TIMEOUT = 0.25
    CLOSE_TIMEOUT = 1.0

    def __init__(self, folder):
        self.folder = Path(folder)
        self._persistent = True
        self._lines = None
        self._stop = threading.Event()
        self._lock = threading.Lock()
        self._process = None
        self._job = None
        self._last_good = None
        self._latest = UsageSnapshot("unavailable", None, "Waiting for a fresh UIA response sample.")
        self._thread = threading.Thread(target=self._run, name="live-chat-uia-response", daemon=True)
        self._thread.start()

    def snapshot(self):
        """Nonblocking immutable result; never reads files/processes or touches Tk."""
        sample = self._latest
        if self._stop.is_set():
            return UsageSnapshot("unavailable", None, "Response reader is closed.", sample.scope)
        if (sample.state == "available" and sample.updated is not None
                and (datetime.now(timezone.utc) - sample.updated).total_seconds() > 30):
            return UsageSnapshot("stale", sample.credits, "Waiting for a fresh UIA response sample.",
                                 sample.scope, sample.updated)
        return sample

    def _publish(self, sample, scope, *, temporary=False):
        if sample.state == "available":
            self._last_good = sample
        elif temporary:
            previous = getattr(self, "_last_good", None)
            if previous is not None and previous.scope.startswith(scope + ":"):
                sample = UsageSnapshot("stale", previous.credits, sample.detail,
                                       previous.scope, previous.updated)
            else:
                self._last_good = None
        else:
            self._last_good = None
        self._latest = sample

    def _configuration(self):
        if self._stop.is_set() or any((self.folder / flag).exists() for flag in ("closed.flag", "stop.flag")):
            return None
        try:
            config = _config(self.folder)
        except (ValueError, TypeError, InvalidOperation) as error:
            if isinstance(error, (json.JSONDecodeError, UnicodeError)):
                raise
            raise ResponseValidationError("config-invalid") from error
        if not config["vsProcessId"] or not config["vsCreatedFileTime"].isdigit():
            return None
        return config

    def _command(self):
        script = Path(__file__).with_name("Read-UiaResponseUsage.ps1")
        quote = lambda value: "'" + str(value).replace("'", "''") + "'"
        # The script cannot begin UIA work until the job assignment succeeds.
        wrapper = "if ([Console]::ReadLine() -eq 'go') { & " + quote(script) + " -Folder " + quote(self.folder.resolve()) + " }"
        encoded = base64.b64encode(wrapper.encode("utf-16-le")).decode("ascii")
        executable = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / "WindowsPowerShell" / "v1.0" / "powershell.exe"
        return [str(executable), "-NoLogo", "-NoProfile", "-NonInteractive", "-EncodedCommand", encoded]

    @contextmanager
    def _locked(self, timeout=None):
        budget = self.LOCK_TIMEOUT if timeout is None else max(0, min(self.LOCK_TIMEOUT, timeout))
        if not self._lock.acquire(timeout=budget):
            raise ResponseCleanupError("lock-timeout")
        try:
            yield
        finally:
            self._lock.release()

    def _loop_command(self):
        script = Path(__file__).with_name("Read-UiaResponseUsage.ps1")
        quote = lambda value: "'" + str(value).replace("'", "''") + "'"
        # The script cannot begin UIA work until the job assignment succeeds and 'start' arrives.
        wrapper = "if ([Console]::ReadLine() -eq 'start') { & " + quote(script) + " -Folder " + quote(self.folder.resolve()) + " -Loop }"
        encoded = base64.b64encode(wrapper.encode("utf-16-le")).decode("ascii")
        executable = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / "WindowsPowerShell" / "v1.0" / "powershell.exe"
        return [str(executable), "-NoLogo", "-NoProfile", "-NonInteractive", "-EncodedCommand", encoded]

    @staticmethod
    def _pump(stream, lines):
        try:
            for line in stream:
                lines.put(line)
        except (OSError, ValueError):
            pass
        finally:
            lines.put(None)

    def _discard(self, process, job):
        """Kill the owned persistent helper and release it so the next cycle starts a fresh one."""
        with self._locked():
            if job is not None:
                job.close()
            if self._process is process:
                self._process = self._job = self._lines = None
        if process is not None:
            try:
                process.wait(timeout=self.TIMEOUT)
            finally:
                for stream in (process.stdin, process.stdout):
                    if stream is not None:
                        try:
                            stream.close()
                        except OSError:
                            pass

    def _probe_persistent(self):
        with self._locked():
            if self._stop.is_set():
                return None
            if self._process is None:
                job = KillOnCloseJob()
                process = None
                try:
                    process = subprocess.Popen(self._loop_command(), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                               stderr=subprocess.DEVNULL, text=True, encoding="utf-8",
                                               creationflags=subprocess.CREATE_NO_WINDOW, close_fds=True)
                    job.assign(process)
                except Exception:
                    if process is not None:
                        process.kill()  # Popen's actual native handle, never a PID/name lookup.
                        process.wait(timeout=self.TIMEOUT)
                    job.close()
                    raise
                lines = queue.Queue()
                threading.Thread(target=self._pump, args=(process.stdout, lines), name="live-chat-uia-lines", daemon=True).start()
                self._process, self._job, self._lines = process, job, lines
                started = True
            else:
                started = False
            process, job, lines = self._process, self._job, self._lines
        try:
            process.stdin.write(("start\n" if started else "") + "go\n")
            process.stdin.flush()
            line = lines.get(timeout=self.TIMEOUT)
        except queue.Empty:
            self._discard(process, job)
            raise TimeoutError("UIA response probe timed out")
        except (OSError, ValueError):
            self._discard(process, job)
            raise
        if self._stop.is_set():
            return None
        if line is None:
            self._discard(process, job)
            raise HelperExitError(process.returncode if process.returncode is not None else 1)
        if len(line) > 4096:
            self._discard(process, job)
            raise ResponseValidationError("output-too-large")
        return json.loads(line.lstrip("\ufeff"), parse_float=Decimal)

    def _probe(self):
        if getattr(self, "_persistent", False):
            return self._probe_persistent()
        process = job = None
        try:
            with self._locked():
                if self._stop.is_set():
                    return None
                if self._process is not None or self._job is not None:
                    raise ResponseCleanupError("owned-helper-pending")
                job = KillOnCloseJob()
                try:
                    process = subprocess.Popen(self._command(), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                               stderr=subprocess.PIPE, text=True, encoding="utf-8",
                                               creationflags=subprocess.CREATE_NO_WINDOW, close_fds=True)
                    job.assign(process)
                except Exception:
                    if process is not None:
                        process.kill()  # Popen's actual native handle, never a PID/name lookup.
                        process.communicate(timeout=self.TIMEOUT)
                    job.close()
                    raise
                self._process, self._job = process, job
            if self._stop.is_set():
                return None
            try:
                output, _stderr = process.communicate(input="go\n", timeout=self.TIMEOUT)
            except subprocess.TimeoutExpired:
                with self._locked():
                    job.close()
                process.communicate(timeout=self.TIMEOUT)
                raise TimeoutError("UIA response probe timed out")
            if self._stop.is_set():
                return None
            if process.returncode != 0:
                raise HelperExitError(process.returncode)
            if len(output) > 4096:
                raise ResponseValidationError("output-too-large")
            return json.loads(output.lstrip("\ufeff"), parse_float=Decimal)
        finally:
            with self._locked():
                if job is not None:
                    job.close()
                if self._process is process:
                    self._process = self._job = None
            if process is not None:
                if process.poll() is None:
                    process.wait(timeout=self.TIMEOUT)
                for stream in (process.stdin, process.stdout, process.stderr):
                    if stream is not None:
                        stream.close()

    def _run(self):
        while not self._stop.is_set():
            started = time.monotonic()
            scope = ""
            temporary = False
            try:
                config = self._configuration()
                if self._stop.is_set():
                    break
                if config is None:
                    sample = UsageSnapshot("unavailable", None, "Live scope is closed or not configured.")
                else:
                    scope = config["scopeId"]
                    if not process_matches(config["vsProcessId"], config["vsCreatedFileTime"], config["windowsSessionId"]):
                        sample = UsageSnapshot("unavailable", None, "Pinned Visual Studio owner is unavailable.", scope)
                    else:
                        data = self._probe()
                        if data is None:
                            break
                        current = self._configuration()
                        if current is None or any(current.get(key) != config.get(key) for key in OWNER_KEYS):
                            sample = UsageSnapshot("unavailable", None, "Live scope changed during the response probe.", scope)
                        else:
                            sample = decode_response(data, config)
                            temporary = (sample.state == "error" and sample.detail !=
                                         "UIA response probe failed (config-invalid).")
            except FileNotFoundError:
                sample = UsageSnapshot("unavailable", None, "UIA response configuration or helper is missing.", scope)
            except TimeoutError:
                sample = UsageSnapshot("unavailable", None, "UIA response probe timed out.", scope)
                temporary = True
            except (OSError, ValueError, InvalidOperation, TypeError, KeyError, RuntimeError, subprocess.SubprocessError) as error:
                # Surface errors without propagating control text or helper stderr to the pill.
                sample = UsageSnapshot("error", None, safe_error_detail(error), scope)
                temporary = isinstance(error, HelperExitError)
            if temporary:
                try:
                    current = self._configuration()
                    if (current is None or any(current.get(key) != config.get(key) for key in OWNER_KEYS)
                            or not process_matches(config["vsProcessId"], config["vsCreatedFileTime"], config["windowsSessionId"])):
                        sample = UsageSnapshot("unavailable", None, "Live scope or Visual Studio owner changed.", scope)
                        temporary = False
                except (OSError, ValueError, InvalidOperation, TypeError, KeyError) as error:
                    sample = UsageSnapshot("error", None, safe_error_detail(error), scope)
                    temporary = False
            if not self._stop.is_set():
                self._publish(sample, scope, temporary=temporary)
            if self._stop.wait(max(0, self.CADENCE - (time.monotonic() - started))):
                break

    def close(self):
        """Stop/reap within one aggregate second; failures never claim completed cleanup."""
        self._stop.set()
        deadline = time.monotonic() + self.CLOSE_TIMEOUT
        with self._locked(deadline - time.monotonic()):
            process, job = self._process, self._job
            if job is not None:
                job.close()
        if process is not None:
            try:
                process.wait(timeout=max(0, deadline - time.monotonic()))
            except subprocess.TimeoutExpired as error:
                raise subprocess.TimeoutExpired("UIA response helper cleanup", self.CLOSE_TIMEOUT) from error
        self._thread.join(timeout=max(0, deadline - time.monotonic()))
        if self._thread.is_alive():
            raise subprocess.TimeoutExpired("UIA response worker cleanup", self.CLOSE_TIMEOUT)
        self._latest = UsageSnapshot("unavailable", None, "Response reader is closed.")
