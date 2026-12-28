"""Offline setup tests. --scripts selects the draft/runtime scripts; only disposable fixtures are modified."""
import argparse
import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from datetime import timedelta
import types
import unittest
from unittest import mock

parser = argparse.ArgumentParser()
parser.add_argument("--scripts", type=Path, default=Path(__file__).resolve().parents[2] / "live-chat" / "scripts")
options, remaining = parser.parse_known_args()
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("live_setup_under_test", options.scripts / "live_transcribe.py")
listener = importlib.util.module_from_spec(spec)
spec.loader.exec_module(listener)
pill_spec = importlib.util.spec_from_file_location("live_pill_under_test", options.scripts / "live_chat_pill.py")
pill = importlib.util.module_from_spec(pill_spec)
pill_spec.loader.exec_module(pill)


class IdleTimeoutTests(unittest.TestCase):
    def test_virtual_clock_counts_only_recognized_user_speech(self):
        now = [0.0]
        timeout = listener.SpeechIdleTimeout(3600, clock=lambda: now[0])
        timeout.start()
        now[0] = 3599.0
        self.assertFalse(timeout.expired())
        now[0] = 3600.0  # status heartbeats do not call note_user_speech
        self.assertTrue(timeout.expired())
        self.assertFalse(timeout.note_user_speech("  "))
        self.assertTrue(timeout.expired())
        self.assertTrue(timeout.note_user_speech("recognized user turn"))
        self.assertFalse(timeout.expired())
        now[0] += 3599.0
        self.assertFalse(timeout.expired())
        now[0] += 1.0
        self.assertTrue(timeout.expired())

    def test_recent_agent_voice_echo_does_not_count_as_user_speech(self):
        now = listener.datetime(2026, 1, 1, tzinfo=listener.timezone.utc)
        speaking = {"utc": "2026-01-01T00:00:00.000Z", "text": "We can start with live chat."}
        self.assertTrue(listener.is_recent_agent_echo("start with live chat", speaking, now))
        self.assertFalse(listener.is_recent_agent_echo("start with live chat", speaking, now + timedelta(seconds=11)))
        self.assertFalse(listener.is_recent_agent_echo("an unrelated question", speaking, now))

    def test_powershell_defaults_to_one_hour_idle_and_no_total_runtime_cap(self):
        with tempfile.TemporaryDirectory(prefix="timeout-defaults-", dir=Path(__file__).resolve().parent) as temporary:
            runner = Path(temporary) / "defaults.ps1"
            runner.write_text(r'''param([string]$Starter)
$tokens = $null
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($Starter, [ref]$tokens, [ref]$errors)
if ($errors) { throw ($errors | Out-String) }
$max = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'MaxSeconds' }
$idle = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'IdleTimeoutSeconds' }
if ([int]$max.DefaultValue.Value -ne 0 -or [int]$idle.DefaultValue.Value -ne 3600) { throw 'Unexpected live-chat timeout defaults.' }
''', encoding="utf-8")
            result = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-File", str(runner), str(options.scripts / "Start-LiveChat.ps1")], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_listener_health_distinguishes_recovering_audio_from_stale_listener(self):
        self.assertIsNone(pill.listener_failure({"state": "no-audio"}, 10.0))
        self.assertIsNone(pill.listener_failure({"state": "listening"}, 10.0))
        failure = pill.listener_failure({"state": "no-audio"}, 10.1)
        self.assertEqual(failure[0], "listener-failed")
        self.assertIn("stopped updating", failure[1])
        self.assertEqual(pill.listener_failure({"state": "idle-timeout", "detail": "idle reason"}, 0), ("idle-timeout", "idle reason"))

    def test_terminal_notice_is_deduplicated_per_listener_failure(self):
        with tempfile.TemporaryDirectory(prefix="terminal-notice-") as folder:
            instance = object.__new__(pill.Pill)
            instance.folder = folder
            instance.terminal_notice_key = None
            instance.flag_path = lambda name: os.path.join(folder, name)
            instance.log_error = mock.Mock()
            first = {"pid": 101, "startedUtc": "first-start", "updatedUtc": "first-end"}
            second = {"pid": 202, "startedUtc": "second-start", "updatedUtc": "second-end"}
            with mock.patch.object(pill, "terminal_notice_text", return_value="Listener stopped."), mock.patch.object(pill.subprocess, "Popen") as launch:
                instance.speak_terminal_notice("idle-timeout", first)
                instance.speak_terminal_notice("idle-timeout", first)
                instance.speak_terminal_notice("worker-failed", second)
            self.assertEqual(launch.call_count, 2)


class SetupTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="setup-test-", dir=Path(__file__).resolve().parent)
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.profile = self.root / "profile"
        self.local = self.root / "local"
        self.profile.mkdir()
        self.local.mkdir()
        self.environment = mock.patch.dict(os.environ, {"USERPROFILE": str(self.profile), "LOCALAPPDATA": str(self.local)})
        self.environment.start()
        self.addCleanup(self.environment.stop)

    def file(self, path, text=""):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        return path

    def test_configured_model_then_existing_visual_studio_cache(self):
        configured = self.root / "configured"
        configured.mkdir()
        cached = self.local / "Microsoft" / "Copilot" / "Models" / "Microsoft" / "nemotron-speech-streaming-en-test" / "v3"
        cached.mkdir(parents=True)
        settings = self.file(self.local / "VsCopilotChatVoice" / "Settings" / "global.xml", '<settings nemotronModel="' + str(configured) + '" />')
        self.assertEqual(listener.default_model(), str(configured))
        settings.write_text('<settings nemotronModel="missing" />', encoding="utf-8")
        self.assertEqual(listener.default_model(), str(cached))

    def test_worker_prefers_toolkit_then_normal_extension(self):
        name = "VsCopilotChatVoice.Nemotron.exe"
        toolkit = self.file(self.profile / ".copilot" / "toolkits" / "VsCopilotChatVoice" / "bin" / "1.0" / "Nemotron" / name)
        normal = self.file(self.local / "Microsoft" / "VisualStudio" / "18.0_test" / "Extensions" / "normal" / "Controller" / "Nemotron" / name)
        experimental = self.file(self.local / "Microsoft" / "VisualStudio" / "18.0_testExp" / "Extensions" / "experiment" / "Controller" / "Nemotron" / name)
        os.utime(experimental, (2000000000, 2000000000))
        self.assertEqual(listener.default_worker(), str(toolkit))
        toolkit.unlink()
        self.assertEqual(listener.default_worker(), str(normal))

    def run_preflight(self, modules, model, worker):
        output = io.StringIO()
        target = self.root / "must-not-be-created"
        arguments = ["live_transcribe.py", "--check-only", "--model", str(model), "--worker", str(worker), "--out", str(target)]
        with mock.patch.dict(sys.modules, modules), mock.patch.object(sys, "argv", arguments), contextlib.redirect_stdout(output), mock.patch.object(listener.ctypes.windll.kernel32, "CreateMutexW") as mutex:
            code = listener.main()
        self.assertFalse(target.exists(), "Read-only preflight created conversation files")
        mutex.assert_not_called()
        return code, json.loads(output.getvalue())

    def test_preflight_reports_all_missing_requirements_without_writes_or_mutex(self):
        code, result = self.run_preflight({"sounddevice": None, "tkinter": None}, self.root / "absent-model", self.root / "absent-worker")
        self.assertEqual(code, 5)
        self.assertEqual(result["state"], "setup-problem")
        for expected in ("sounddevice", "model", "worker", "tkinter"):
            self.assertIn(expected, result["detail"])

    def test_preflight_resolves_ready_paths_and_rejects_bad_microphone(self):
        model = self.root / "model"
        model.mkdir()
        worker = self.file(self.root / "worker.exe")
        sound = types.SimpleNamespace(default=types.SimpleNamespace(device=[1, 2]), query_devices=mock.Mock(return_value={"name": "fixture microphone", "max_input_channels": 1}), check_input_settings=mock.Mock(), PortAudioError=RuntimeError)
        modules = {"sounddevice": sound, "tkinter": types.ModuleType("tkinter")}
        code, result = self.run_preflight(modules, model, worker)
        self.assertEqual((code, result["state"], result["model"], result["worker"]), (0, "ready", str(model), str(worker)))
        sound.check_input_settings.assert_called_once_with(device=None, channels=1, dtype="int16", samplerate=16000)
        sound.check_input_settings.side_effect = RuntimeError("unsupported recording format")
        code, result = self.run_preflight(modules, model, worker)
        self.assertEqual(code, 5)
        self.assertIn("unsupported recording format", result["detail"])

    def test_listener_clean_start_clears_pickup_ledger_but_keep_preserves_it(self):
        output = self.root / "conversation"
        output.mkdir()
        ledger = output / "picked-up.jsonl"
        ledger.write_text("previous pickup", encoding="utf-8")
        model = self.root / "model"
        model.mkdir()
        worker = self.file(self.root / "worker.exe")
        sound = types.ModuleType("sounddevice")
        sound.default = types.SimpleNamespace(device=(0, 0))
        sound.query_devices = mock.Mock(return_value={"name": "fixture microphone", "max_input_channels": 1})
        sound.check_input_settings = mock.Mock()
        sound.PortAudioError = RuntimeError

        class UnavailableStream:
            def __init__(self, **kwargs):
                raise RuntimeError("intentional fixture stop")

        sound.RawInputStream = UnavailableStream
        kernel = types.SimpleNamespace(CreateMutexW=mock.Mock(return_value=1), GetLastError=mock.Mock(return_value=0))
        windll = types.SimpleNamespace(kernel32=kernel)
        with mock.patch.dict(sys.modules, {"sounddevice": sound}), mock.patch.object(listener.ctypes, "windll", windll):
            with mock.patch.object(sys, "argv", ["live_transcribe.py", "--out", str(output), "--model", str(model), "--worker", str(worker)]):
                self.assertEqual(listener.main(), 5)
            self.assertEqual(ledger.read_text(encoding="utf-8"), "")
            ledger.write_text("keep this pickup", encoding="utf-8")
            with mock.patch.object(sys, "argv", ["live_transcribe.py", "--out", str(output), "--model", str(model), "--worker", str(worker), "--keep"]):
                self.assertEqual(listener.main(), 5)
        self.assertEqual(ledger.read_text(encoding="utf-8"), "keep this pickup")

    def test_starter_setup_and_readiness_gates_with_mocked_processes(self):
        runner = self.file(self.root / "runner.ps1", RUNNER)
        for scenario in ("missing", "speech-missing", "ready", "clear", "worker-failed", "timeout", "closed", "existing-stale", "check-only", "unknown-owner"):
            with self.subTest(scenario=scenario):
                fixture = self.root / scenario
                fixture.mkdir()
                result = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-File", str(runner), "-Starter", str(options.scripts / "Start-LiveChat.ps1"), "-Fixture", str(fixture), "-Scenario", scenario], capture_output=True, text=True)
                expected_code = 0 if scenario in ("ready", "clear", "check-only") else (3 if scenario == "unknown-owner" else 5)
                self.assertEqual(result.returncode, expected_code, result.stdout + result.stderr)
                events = (fixture / "events.txt").read_text(encoding="utf-8-sig").splitlines() if (fixture / "events.txt").exists() else []
                data = fixture / "owner" / ".live-chat" / "test-chat"
                if scenario in ("check-only", "unknown-owner"):
                    self.assertFalse(events)
                    self.assertFalse(data.exists())
                    if scenario == "unknown-owner":
                        self.assertIn("ownership pointer is missing", result.stdout)
                elif scenario in ("missing", "speech-missing"):
                    self.assertEqual(events, ["pill"])
                    self.assertEqual(json.loads((data / "status.json").read_text(encoding="utf-8-sig"))["state"], "setup-problem")
                    self.assertFalse((data / "sessions.jsonl").exists())
                elif scenario in ("ready", "clear"):
                    self.assertEqual(events[:3], ["pill", "listener", "acknowledger"])
                    self.assertIn("LIVE CHAT STARTED", result.stdout)
                    self.assertEqual(len((data / "sessions.jsonl").read_text().splitlines()), 1)
                    listener_args = (fixture / "listener-args.txt").read_text(encoding="utf-8")
                    self.assertIn("--idle-timeout-seconds 3600", listener_args)
                    self.assertIn("--max-seconds 60", listener_args)
                    if scenario == "clear":
                        archives = list((data / "archive").iterdir())
                        self.assertEqual(len(archives), 1)
                        self.assertEqual((archives[0] / "picked-up.jsonl").read_text(encoding="utf-8"), "pickup fixture")
                        self.assertNotIn("--keep", (fixture / "listener-args.txt").read_text(encoding="utf-8"))
                elif scenario == "existing-stale":
                    self.assertEqual(events, ["pill"])
                    self.assertIn("existing listener state", result.stdout)
                    self.assertFalse((data / "sessions.jsonl").exists())
                else:
                    self.assertNotIn("acknowledger", events)
                    self.assertIn("stop-24680", events)
                    self.assertNotIn("LIVE CHAT STARTED", result.stdout)
                    self.assertFalse((data / "sessions.jsonl").exists())


RUNNER = r"""
param([string]$Starter, [string]$Fixture, [string]$Scenario)
$ErrorActionPreference = 'Stop'
$env:USERPROFILE = Join-Path $Fixture 'profile'
$env:LOCALAPPDATA = Join-Path $Fixture 'local'
$env:SETUP_SCENARIO = $Scenario
$env:SETUP_FIXTURE = $Fixture
New-Item -ItemType Directory $env:USERPROFILE, $env:LOCALAPPDATA -Force | Out-Null
$fakePython = Join-Path $Fixture 'python.ps1'
@'
$global:LASTEXITCODE = 0
if ($args[0] -eq '-c') {
 if ($args[1] -like '*sys.executable*') { Write-Output $PSCommandPath }
 return
}
if ($env:SETUP_SCENARIO -eq 'missing') {
 Write-Output '{"state":"setup-problem","detail":"fixture missing model and worker"}'
 $global:LASTEXITCODE = 5
} else { Write-Output '{"state":"ready","model":"C:\\fixture\\model","worker":"C:\\fixture\\worker.exe","device":"fixture microphone"}' }
'@ | Set-Content -LiteralPath $fakePython -Encoding UTF8
New-Item -ItemType File (Join-Path $Fixture 'pythonw.exe') | Out-Null
function Get-Command { param($Name, $ErrorAction) [pscustomobject]@{ Source = $fakePython } }
function Test-SpeechOutput { [pscustomobject]@{ Ready = $Scenario -ne 'speech-missing'; Detail = 'fixture missing voice' } }
$script:pillOpen = $false
function Test-Running { param($Name) if ($Name -eq 'Global\LiveChatPill') { return $script:pillOpen }; return $Name -eq 'Global\LiveChatListener' -and $Scenario -in @('existing-stale','unknown-owner') }
function Start-Sleep { param($Milliseconds) }
function Get-CimInstance { param($ClassName, $Filter) }
function Stop-Process { param($Id) Add-Content (Join-Path $Fixture 'events.txt') "stop-$Id" }
function Start-Process {
 param($FilePath, $ArgumentList, $WindowStyle, [switch]$PassThru, $RedirectStandardError)
 $stage = if ("$ArgumentList" -match 'live_chat_pill') { 'pill' } elseif ("$ArgumentList" -match 'live_transcribe') { 'listener' } else { 'acknowledger' }
 Add-Content (Join-Path $Fixture 'events.txt') $stage
 if ($stage -eq 'pill') { $script:pillOpen = $true }
 if ($stage -eq 'listener') {
  [IO.File]::WriteAllText((Join-Path $Fixture 'listener-args.txt'), [string]$ArgumentList)
  $state = if ($Scenario -in @('ready','clear','closed')) { 'listening' } elseif ($Scenario -eq 'worker-failed') { 'worker-failed' } else { 'loading-model' }
  $path = Join-Path $Fixture 'owner\.live-chat\test-chat\status.json'
  [IO.File]::WriteAllText($path, (@{ state = $state; pid = 24680; updatedUtc = [DateTime]::UtcNow.ToString('o'); detail = 'fixture worker detail' } | ConvertTo-Json))
  if ($Scenario -eq 'closed') { $script:pillOpen = $false }
 }
 if ($PassThru) {
  $process = [pscustomobject]@{ Id = 24680; HasExited = $false; StartTime = [DateTime]::Now; SessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId }
  $process | Add-Member ScriptMethod Refresh {}
  $process | Add-Member ScriptMethod Kill { Add-Content (Join-Path $Fixture 'events.txt') "stop-$($this.Id)" }
  return $process
 }
}
$Clear = $Scenario -eq 'clear'
$Chat = 'test-chat'
$MaxSeconds = 60
$PauseSeconds = 2
$IdleTimeoutSeconds = 3600
$Owner = Join-Path $Fixture 'owner'
if ($Scenario -eq 'clear') {
 $prior = Join-Path $Owner '.live-chat\test-chat'
 New-Item -ItemType Directory $prior -Force | Out-Null
 foreach ($name in 'user_turns.jsonl', 'assistant_turns.jsonl', 'transcript.txt') { [IO.File]::WriteAllText((Join-Path $prior $name), 'prior transcript') }
 [IO.File]::WriteAllText((Join-Path $prior 'picked-up.jsonl'), 'pickup fixture')
}
$CheckOnly = $Scenario -eq 'check-only'
$Worker = ''
$Model = ''
$StartupTimeoutSeconds = 1
if ($Scenario -eq 'existing-stale') {
 $data = Join-Path $Owner '.live-chat\test-chat'
 $pointer = Join-Path $env:USERPROFILE '.copilot\live-chat\active.json'
 New-Item -ItemType Directory $data, (Split-Path $pointer -Parent) -Force | Out-Null
 [IO.File]::WriteAllText($pointer, (@{owner=$Owner;dataFolder=$data} | ConvertTo-Json))
 [IO.File]::WriteAllText((Join-Path $data 'status.json'), (@{ state = 'loading-model'; pid = 12345; updatedUtc = [DateTime]::UtcNow.AddMinutes(-1).ToString('o') } | ConvertTo-Json))
}
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($Starter, [ref]$null, [ref]$errors)
if ($errors) { throw ($errors | Out-String) }
$parts = $ast.EndBlock.Statements | Where-Object { -not ($_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -in 'Test-Running', 'Test-SpeechOutput') } | ForEach-Object { $_.Extent.Text }
$body = ($parts -join "`n").Replace('$d = $PSScriptRoot', ('$d = ''' + (Split-Path $Starter -Parent).Replace("'", "''") + "'"))
& ([scriptblock]::Create($body))
"""

if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0]] + remaining)
