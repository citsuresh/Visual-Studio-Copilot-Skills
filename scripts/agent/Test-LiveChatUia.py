"""Repository-only decoder and actual disposable Windows helper/job lifecycle tests."""
import argparse
import ctypes
from ctypes import wintypes
from datetime import datetime, timedelta, timezone
from decimal import Decimal
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import threading
import time
import unittest
from unittest.mock import patch
from uuid import uuid4

parser = argparse.ArgumentParser(add_help=False)
parser.add_argument("--scripts", type=Path, help="Directory containing the live-chat reader scripts")
options, unittest_arguments = parser.parse_known_args(sys.argv[1:] if __name__ == "__main__" else [])
SCRIPTS = options.scripts
if SCRIPTS is None:
    location = Path(__file__).resolve()
    SCRIPTS = location.parent.parent / "scripts"
    if not (SCRIPTS / "live_chat_uia.py").is_file():
        SCRIPTS = location.parents[2] / "live-chat" / "scripts"
SCRIPTS = SCRIPTS.resolve()
sys.path.insert(0, str(SCRIPTS))
import live_chat_uia as uia
from live_chat_usage import UsageAnimation, UsageSnapshot


def config():
    return dict(schema=1, scopeId=str(uuid4()), chat=str(uuid4()), vsProcessId=123,
                vsCreatedFileTime="134424752608867309", windowsSessionId=1)


def sample(owner, **updates):
    result = dict(owner, source=uia.SOURCE, state="available", credits=Decimal("1.8"),
                  responseId=20, updatedUtc=datetime.now(timezone.utc).isoformat(), detail="private unwanted text")
    result.update(updates)
    return result


def bare_reader(command, timeout=0.25):
    reader = uia.ResponseUsageReader.__new__(uia.ResponseUsageReader)
    reader._stop = threading.Event()
    reader._lock = threading.Lock()
    reader._process = reader._job = None
    reader.TIMEOUT = timeout
    reader._command = lambda: command
    return reader


def wait_for(predicate, timeout=5):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(0.01)
    raise AssertionError("disposable helper did not reach expected state")


def open_wait_handle(pid):
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.OpenProcess.argtypes = (wintypes.DWORD, wintypes.BOOL, wintypes.DWORD)
    kernel.OpenProcess.restype = wintypes.HANDLE
    kernel.WaitForSingleObject.argtypes = (wintypes.HANDLE, wintypes.DWORD)
    kernel.WaitForSingleObject.restype = wintypes.DWORD
    kernel.CloseHandle.argtypes = (wintypes.HANDLE,)
    kernel.CloseHandle.restype = wintypes.BOOL
    handle = kernel.OpenProcess(0x100000, False, pid)
    if not handle:
        raise ctypes.WinError(ctypes.get_last_error())
    return kernel, handle


class DecoderTests(unittest.TestCase):
    def setUp(self):
        self.owner = config()
        self.now = datetime.now(timezone.utc)

    def decode(self, data):
        return uia.decode_response(data, self.owner, now=self.now, verify_process=lambda *_: True)

    def test_current_not_baseline_and_private_detail_not_displayed(self):
        self.owner.update(baselineState="disabled", baselineCredits="761.7")
        result = self.decode(sample(self.owner))
        self.assertEqual((result.state, result.credits), ("available", Decimal("1.8")))
        self.assertEqual(result.scope, self.owner["scopeId"] + ":20")
        self.assertEqual(result.detail, uia.AVAILABLE_DETAIL)

    def test_new_response_resets_animation(self):
        animation = UsageAnimation()
        animation.accept(self.decode(sample(self.owner)), 0, True)
        animation.accept(self.decode(sample(self.owner, credits=Decimal("2.8"))), 1, True)
        self.assertIsNotNone(animation.started)
        animation.accept(self.decode(sample(self.owner, responseId=21, credits=Decimal("0.2"))), 1.1, True)
        self.assertEqual(animation.shown, Decimal("0.2"))
        self.assertIsNone(animation.started)

    def test_invalid_numeric_and_response_metadata(self):
        for field, value in (("credits", None), ("credits", "1.8"), ("credits", True),
                             ("credits", Decimal("NaN")), ("credits", Decimal("Infinity")),
                             ("credits", -1), ("credits", Decimal("1e15")), ("responseId", None),
                             ("responseId", True), ("responseId", 0), ("responseId", "20"),
                             ("schema", True), ("schema", 2), ("source", "bridge"),
                             ("vsProcessId", True), ("windowsSessionId", True), ("state", "paused")):
            with self.subTest(field=field, value=value), self.assertRaises(ValueError):
                self.decode(sample(self.owner, **{field: value}))

    def test_wrong_owner_scope_chat_and_source(self):
        for key, value in (("scopeId", str(uuid4())), ("chat", str(uuid4())), ("vsProcessId", 124),
                           ("vsCreatedFileTime", "1"), ("windowsSessionId", 2)):
            with self.subTest(key=key):
                result = self.decode(sample(self.owner, **{key: value}))
                self.assertEqual((result.state, result.credits), ("unavailable", None))
        self.assertEqual(uia.decode_response(sample(self.owner), self.owner,
                         verify_process=lambda *_: False).state, "unavailable")

    def test_stale_future_and_nonutc(self):
        result = self.decode(sample(self.owner, updatedUtc=(self.now - timedelta(seconds=31)).isoformat()))
        self.assertEqual((result.state, result.credits), ("unavailable", None))
        for stamp in ((self.now + timedelta(seconds=3)).isoformat(), "2026-12-23T12:00:00",
                      "2026-12-23T12:00:00+05:30", "invalid"):
            with self.subTest(stamp=stamp), self.assertRaises(ValueError):
                self.decode(sample(self.owner, updatedUtc=stamp))

    def test_unavailable_error_clear_and_explicit_zero(self):
        for state in ("unavailable", "error"):
            result = self.decode(sample(self.owner, state=state, credits=None, responseId=None))
            self.assertEqual((result.state, result.credits), (state, None))
            with self.assertRaises(ValueError):
                self.decode(sample(self.owner, state=state))
        self.assertEqual(self.decode(sample(self.owner, credits=0)).credits, Decimal(0))

    def test_safe_parser_native_and_validation_codes(self):
        private = "private UI/message/account text"
        try:
            json.loads(private)
        except json.JSONDecodeError as error:
            self.assertEqual(uia.safe_error_detail(error), "UIA response parser failed (json-invalid).")
        self.assertEqual(uia.safe_error_detail(ctypes.WinError(5)), "UIA response native failure (win32=5).")
        with self.assertRaises(uia.ResponseValidationError) as raised:
            self.decode(sample(self.owner, schema=2))
        self.assertEqual(uia.safe_error_detail(raised.exception), "UIA response validation failed (schema-source).")
        for detail in ("UIA response probe failed (hresult=-2146233087).", "UIA response probe failed (win32=5)."):
            result = self.decode(sample(self.owner, state="error", credits=None, responseId=None, detail=detail))
            self.assertEqual(result.detail, detail)
        result = self.decode(sample(self.owner, state="error", credits=None, responseId=None, detail=private))
        self.assertEqual(result.detail, "UIA response probe failed (unknown).")
        self.assertNotIn(private, uia.safe_error_detail(RuntimeError(private)))

    def test_snapshot_is_nonblocking_and_marks_old_reading_stale(self):
        reader = bare_reader([])
        stamp = self.now - timedelta(seconds=3600)
        reader._latest = UsageSnapshot("available", Decimal("1.8"), "", "scope:20", stamp)
        reader._lock.acquire()
        try:
            started = time.monotonic()
            result = reader.snapshot()
            self.assertEqual((result.state, result.credits, result.updated), ("stale", Decimal("1.8"), stamp))
            self.assertLess(time.monotonic() - started, 0.05)
        finally:
            reader._lock.release()
        reader._stop.set()
        self.assertEqual(reader.snapshot().state, "unavailable")

    def test_temporary_failure_retains_timestamp_then_recovers(self):
        reader = bare_reader([])
        first = self.decode(sample(self.owner))
        scope = self.owner["scopeId"]
        reader._publish(first, scope)
        failure = UsageSnapshot("unavailable", None, "UIA response probe timed out.", scope)
        for _ in range(3):
            reader._publish(failure, scope, temporary=True)
            self.assertEqual((reader.snapshot().state, reader.snapshot().credits, reader.snapshot().updated),
                             ("stale", first.credits, first.updated))
            self.assertEqual(reader.snapshot().detail, failure.detail)
        fresh = self.decode(sample(self.owner, updatedUtc=(self.now + timedelta(seconds=1)).isoformat()))
        reader._publish(fresh, scope)
        self.assertEqual(reader.snapshot(), fresh)

    def test_absence_owner_or_scope_change_clears_retained_value(self):
        reader = bare_reader([])
        scope = self.owner["scopeId"]
        first = self.decode(sample(self.owner))
        for detail in ("No unique visible Usage Meter panel.", "Pinned Visual Studio owner is unavailable.",
                       "Live scope changed during the response probe."):
            reader._publish(first, scope)
            reader._publish(UsageSnapshot("unavailable", None, detail, scope), scope)
            reader._publish(UsageSnapshot("error", None, "retry", scope), scope, temporary=True)
            self.assertIsNone(reader.snapshot().credits)
        reader._publish(first, scope)
        reader._publish(UsageSnapshot("error", None, "retry", "another"), "another", temporary=True)
        self.assertIsNone(reader.snapshot().credits)

    def test_failure_before_first_value_never_invents_credits(self):
        reader = bare_reader([])
        reader._publish(UsageSnapshot("error", None, "retry", "scope"), "scope", temporary=True)
        self.assertIsNone(reader.snapshot().credits)
        self.assertEqual(reader.snapshot().state, "error")

    def test_timeout_rechecks_owner_before_retaining_in_worker(self):
        for alive in (True, False):
            with self.subTest(owner_still_alive=alive):
                reader = bare_reader([])
                reader._configuration = lambda: self.owner
                reader._probe = lambda: (_ for _ in ()).throw(TimeoutError())
                first = self.decode(sample(self.owner))
                reader._publish(first, self.owner['scopeId'])
                with patch.object(reader._stop, 'wait', return_value=True), patch.object(uia, 'process_matches', side_effect=[True, alive]):
                    reader._run()
                self.assertEqual(reader.snapshot().state, 'stale' if alive else 'unavailable')
                self.assertEqual(reader.snapshot().credits, first.credits if alive else None)


@unittest.skipUnless(os.name == "nt", "Windows job lifecycle")
class LifecycleTests(unittest.TestCase):
    def test_actual_disposable_probe_success(self):
        command = [sys.executable, "-B", "-c", "import sys; sys.stdin.readline(); print('{\"schema\":1}')"]
        reader = bare_reader(command, 2)
        self.assertEqual(reader._probe(), {"schema": 1})
        self.assertIsNone(reader._process)
        self.assertIsNone(reader._job)

    def test_actual_powershell_gate_returns_compact_snapshot(self):
        root = Path(__file__).parent / (".fixtures-" + uuid4().hex)
        owner = config()
        owner["vsProcessId"] = os.getpid()
        folder = root / owner["chat"]
        folder.mkdir(parents=True)
        (folder / "usage-config.json").write_text(json.dumps(owner), encoding="utf-8")
        reader = bare_reader([], 4)
        reader.folder = folder
        reader._command = lambda: uia.ResponseUsageReader._command(reader)
        try:
            result = reader._probe()
            self.assertEqual((result["source"], result["state"], result["credits"]),
                             (uia.SOURCE, "unavailable", None))
            self.assertEqual(result["scopeId"], owner["scopeId"])
        finally:
            shutil.rmtree(root)
    def test_actual_timeout_terminates_only_owned_helper(self):
        unrelated = subprocess.Popen([sys.executable, "-B", "-c", "import time; time.sleep(60)"])
        reader = bare_reader([sys.executable, "-B", "-c", "import sys,time; sys.stdin.readline(); time.sleep(60)"])
        try:
            with self.assertRaises(TimeoutError):
                reader._probe()
            self.assertIsNone(reader._process)
            self.assertIsNone(unrelated.poll())
        finally:
            unrelated.kill(); unrelated.wait()

    def test_close_reaps_nonoverlapping_owned_probe(self):
        owner = config()
        class SleepingReader(uia.ResponseUsageReader):
            def _configuration(self):
                return None if self._stop.is_set() else owner
            def _command(self):
                return [sys.executable, "-B", "-c", "import sys,time; sys.stdin.readline(); time.sleep(60)"]
        with patch.object(uia, "process_matches", return_value=True):
            reader = SleepingReader(Path(__file__).parent)
            try:
                wait_for(lambda: reader._process is not None)
                helper = reader._process
                start = time.monotonic()
                reader.close()
                self.assertLess(time.monotonic() - start, 4)
                self.assertIsNotNone(helper.poll())
                self.assertFalse(reader._thread.is_alive())
                self.assertIsNone(reader.snapshot().credits)
                reader.close()
            finally:
                reader.close()

    def test_blocked_worker_close_is_bounded_and_kills_owned_helper(self):
        reader = bare_reader([], 2)
        reader.CLOSE_TIMEOUT = 0.15
        reader._latest = UsageSnapshot("available", Decimal("1.8"), "")
        release, entered = threading.Event(), threading.Event()
        def blocked_worker():
            entered.set()
            release.wait(5)
        reader._thread = threading.Thread(target=blocked_worker)
        helper = subprocess.Popen([sys.executable, "-B", "-c", "import time; time.sleep(60)"])
        job = uia.KillOnCloseJob()
        job.assign(helper)
        reader._process, reader._job = helper, job
        reader._thread.start()
        try:
            self.assertTrue(entered.wait(1))
            started = time.monotonic()
            with self.assertRaises(subprocess.TimeoutExpired) as raised:
                reader.close()
            self.assertEqual(raised.exception.cmd, "UIA response worker cleanup")
            self.assertLess(time.monotonic() - started, 0.6)
            self.assertIsNotNone(helper.poll())
            self.assertTrue(reader._stop.is_set())
            self.assertIsNone(reader.snapshot().credits)
        finally:
            release.set()
            reader._thread.join(timeout=2)
            reader.close()
            job.close()
            helper.wait(timeout=2)

    def test_close_lock_wait_is_bounded_and_prevents_new_probe(self):
        reader = bare_reader([])
        reader.LOCK_TIMEOUT = 0.05
        reader._latest = UsageSnapshot("unavailable", None, "")
        reader._thread = threading.Thread(target=lambda: None)
        reader._thread.start()
        reader._thread.join(timeout=1)
        reader._lock.acquire()
        try:
            started = time.monotonic()
            with self.assertRaisesRegex(OSError, "lock-timeout"):
                reader.close()
            self.assertLess(time.monotonic() - started, 0.4)
            self.assertTrue(reader._stop.is_set())
        finally:
            reader._lock.release()
        with patch.object(uia.subprocess, "Popen", side_effect=AssertionError("must not spawn")):
            self.assertIsNone(reader._probe())
        reader.close()

    def test_cleanup_pending_never_starts_overlapping_helper(self):
        reader = bare_reader([])
        reader._process = object()
        reader._job = object()
        with patch.object(uia.subprocess, "Popen", side_effect=AssertionError("must not spawn")):
            with self.assertRaises(uia.ResponseCleanupError) as raised:
                reader._probe()
        self.assertEqual(uia.safe_error_detail(raised.exception), "UIA response cleanup failed (owned-helper-pending).")
        self.assertIsNotNone(reader._process)
        self.assertIsNotNone(reader._job)

    def test_nonzero_helper_exit_code_survives_without_stderr(self):
        command = [sys.executable, "-B", "-c", "import sys; sys.stdin.readline(); sys.stderr.write('private text'); sys.exit(7)"]
        reader = bare_reader(command, 2)
        with self.assertRaises(uia.HelperExitError) as raised:
            reader._probe()
        self.assertEqual(uia.safe_error_detail(raised.exception), "UIA response helper exited (exit-code=7).")
        self.assertIsNone(reader._process)
        owner = config()
        class FailedReader(uia.ResponseUsageReader):
            def _configuration(self):
                return None if self._stop.is_set() else owner
            def _probe(self):
                raise uia.HelperExitError(7)
        with patch.object(uia, "process_matches", return_value=True):
            reader = FailedReader(Path(__file__).parent)
            try:
                wait_for(lambda: reader.snapshot().state == "error")
                self.assertEqual(reader.snapshot().detail, "UIA response helper exited (exit-code=7).")
            finally:
                reader.close()

    def test_relocated_defaults_and_explicit_scripts_preserve_selectors(self):
        root = Path(__file__).parent / (".fixtures-layout-" + uuid4().hex)
        agent = root / "scripts" / "agent"
        scripts = root / "live-chat" / "scripts"
        agent.mkdir(parents=True)
        scripts.mkdir(parents=True)
        try:
            for name in ("live_chat_uia.py", "live_chat_usage.py", "Read-UiaResponseUsage.ps1"):
                shutil.copyfile(SCRIPTS / name, scripts / name)
            for name in ("Test-LiveChatUia.py", "Test-UiaResponseSelection.ps1"):
                shutil.copyfile(Path(__file__).parent / name, agent / name)
            selector = "DecoderTests.test_current_not_baseline_and_private_detail_not_displayed"
            for args in ([], ["--scripts", str(SCRIPTS)]):
                result = subprocess.run([sys.executable, "-B", str(agent / "Test-LiveChatUia.py"), *args, selector],
                                        capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("Ran 1 test", result.stderr)
            powershell = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / "WindowsPowerShell" / "v1.0" / "powershell.exe"
            path = str((agent / "Test-UiaResponseSelection.ps1").resolve()).replace("'", "''")
            result = subprocess.run([str(powershell), "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", "& '" + path + "'"],
                                    capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("PASS:", result.stdout)
        finally:
            shutil.rmtree(root)

    def persistent_reader(self, code, timeout=2):
        reader = bare_reader([], timeout)
        reader._persistent, reader._lines = True, None
        reader._loop_command = lambda: [sys.executable, "-B", "-c", code]
        return reader

    def test_persistent_helper_is_reused_across_probes_and_closed(self):
        code = "import sys\nsys.stdin.readline()\nn=0\nfor line in sys.stdin:\n n+=1\n print('{\"n\":%d}'%n,flush=True)"
        reader = self.persistent_reader(code)
        reader._thread = threading.Thread(target=lambda: None)
        reader._thread.start()
        try:
            self.assertEqual(reader._probe(), {"n": 1})
            helper = reader._process
            self.assertEqual(reader._probe(), {"n": 2})
            self.assertIs(reader._process, helper)
        finally:
            reader.close()
        self.assertIsNotNone(helper.poll())

    def test_persistent_timeout_and_exit_discard_only_the_owned_helper(self):
        unrelated = subprocess.Popen([sys.executable, "-B", "-c", "import time; time.sleep(60)"])
        try:
            hung = self.persistent_reader("import sys,time\nsys.stdin.readline()\ntime.sleep(60)", 0.3)
            with self.assertRaises(TimeoutError):
                hung._probe()
            self.assertIsNone(hung._process)
            exited = self.persistent_reader("import sys\nsys.exit(7)")
            with self.assertRaises(uia.HelperExitError):
                exited._probe()
            self.assertIsNone(exited._process)
            self.assertIsNone(unrelated.poll())
        finally:
            unrelated.kill(); unrelated.wait()

    def test_job_assignment_failure_never_runs_work(self):
        command = [sys.executable, "-B", "-c", "import sys; sys.stdin.readline(); print('unsafe')"]
        reader = bare_reader(command, 2)
        with patch.object(uia.KillOnCloseJob, "assign", side_effect=OSError("synthetic assignment refusal")):
            with self.assertRaises(OSError):
                reader._probe()
        self.assertIsNone(reader._process)

    def test_hard_parent_termination_closes_job_not_unrelated(self):
        code = ("import sys,subprocess,time; sys.path.insert(0,sys.argv[1]); "
                "from live_chat_uia import KillOnCloseJob; j=KillOnCloseJob(); "
                "p=subprocess.Popen([sys.executable,'-B','-c','import sys,time; sys.stdin.readline().strip()==\"go\" and time.sleep(60)'],stdin=subprocess.PIPE); "
                "j.assign(p); p.stdin.write(b'go\\n'); p.stdin.flush(); print(p.pid,flush=True); time.sleep(60)")
        unrelated = subprocess.Popen([sys.executable, "-B", "-c", "import time; time.sleep(60)"])
        parent = subprocess.Popen([sys.executable, "-B", "-c", code, str(SCRIPTS)],
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        kernel = handle = None
        try:
            helper_pid = int(parent.stdout.readline().strip())
            kernel, handle = open_wait_handle(helper_pid)
            self.assertEqual(kernel.WaitForSingleObject(handle, 0), 258)
            parent.kill(); parent.wait(timeout=4)
            self.assertEqual(kernel.WaitForSingleObject(handle, 4000), 0)
            self.assertIsNone(unrelated.poll())
        finally:
            if parent.poll() is None:
                parent.kill(); parent.wait()
            if handle:
                kernel.CloseHandle(handle)
            parent.stdout.close(); parent.stderr.close()
            unrelated.kill(); unrelated.wait()

    def test_closed_flag_stops_probe_and_config_scope_rechecked(self):
        root = Path(__file__).parent / (".fixtures-" + uuid4().hex)
        owner = config()
        folder = root / owner["chat"]
        folder.mkdir(parents=True)
        (folder / "usage-config.json").write_text(json.dumps(owner), encoding="utf-8")
        (folder / "closed.flag").touch()
        try:
            with patch.object(uia.ResponseUsageReader, "_probe", side_effect=AssertionError("must not probe")):
                reader = uia.ResponseUsageReader(folder)
                wait_for(lambda: reader.snapshot().detail != "Waiting for a fresh UIA response sample.")
                self.assertEqual(reader.snapshot().state, "unavailable")
                reader.close()
            (folder / "closed.flag").unlink()
            def change_scope(reader):
                changed = dict(owner, scopeId=str(uuid4()))
                (folder / "usage-config.json").write_text(json.dumps(changed), encoding="utf-8")
                return sample(owner)
            with patch.object(uia, "process_matches", return_value=True), patch.object(uia.ResponseUsageReader, "_probe", change_scope):
                reader = uia.ResponseUsageReader(folder)
                wait_for(lambda: reader.snapshot().detail != "Waiting for a fresh UIA response sample.")
                self.assertEqual(reader.snapshot().state, "unavailable")
                reader.close()
        finally:
            shutil.rmtree(root)


if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0]] + unittest_arguments, verbosity=2)
