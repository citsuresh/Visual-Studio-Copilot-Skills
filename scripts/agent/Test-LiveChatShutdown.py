"""Offline shutdown regressions; --scripts selects a draft. No microphone or speech is used."""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

parser = argparse.ArgumentParser()
parser.add_argument('--scripts', type=Path, default=Path(__file__).resolve().parents[2] / 'live-chat' / 'scripts')
options, remaining = parser.parse_known_args()
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location('shutdown_pill', options.scripts / 'live_chat_pill.py')
pill = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pill)


class ShutdownTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='live-shutdown-')
        self.addCleanup(self.temporary.cleanup)
        self.folder = Path(self.temporary.name)

    def run_scenario(self, scenario):
        runner = self.folder / 'runner.ps1'
        runner.write_text(RUNNER, encoding='utf-8')
        result = subprocess.run(['powershell', '-NoProfile', '-NonInteractive', '-File', str(runner),
                                 '-Scripts', str(options.scripts.resolve()), '-Fixture', str(self.folder),
                                 '-Scenario', scenario], capture_output=True, text=True, timeout=40)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        lines = [line for line in result.stdout.splitlines() if line.startswith('RESULT:')]
        self.assertEqual(len(lines), 1, result.stdout + result.stderr)
        return json.loads(lines[0][7:])

    def test_closed_speech_is_refused_before_card_or_audio(self):
        result = self.run_scenario('closed')
        self.assertTrue(result['refused'])
        self.assertFalse(result['card'])
        self.assertFalse(result['launched'])

    def test_speech_rechecks_closure_after_waiting_for_the_lock(self):
        result = self.run_scenario('after-lock')
        self.assertTrue(result['refused'])
        self.assertFalse(result['card'])
        self.assertFalse(result['launched'])

    def test_missing_and_failed_sessions_cannot_speak(self):
        for scenario in ('missing', 'failed'):
            with self.subTest(scenario=scenario):
                result = self.run_scenario(scenario)
                self.assertTrue(result['refused'])
                self.assertFalse(result['card'])
                self.assertFalse(result['launched'])

    def test_stop_uses_explicit_data_closes_all_owned_roles_and_is_idempotent(self):
        result = self.run_scenario('stop')
        self.assertTrue(result['allStopped'])
        self.assertEqual(result['ends'], 2)
        self.assertEqual(result['endsAgain'], 2)
        self.assertFalse(result['pointer'])
        self.assertTrue(result['closed'])
        self.assertTrue(result['transcriptPreserved'])
        self.assertFalse(result['legacyStatus'])

    def test_missing_pointer_recovers_the_single_recorded_folder(self):
        result = self.run_scenario('missing-pointer')
        self.assertTrue(result['allStopped'])
        self.assertEqual(result['ends'], 2)

    def test_missing_pointer_ignores_finished_conversations(self):
        result = self.run_scenario('other-ended')
        self.assertFalse(result['refused'])
        self.assertTrue(result['allStopped'])
        self.assertEqual(result['ends'], 2)
        self.assertFalse(result['refusedAgain'])

    def test_closure_stops_in_flight_speech_and_refuses_later_speech_without_audio(self):
        result = self.run_scenario('in-flight')
        self.assertTrue(result['parentStopped'])
        self.assertTrue(result['childStopped'])
        self.assertTrue(result['laterRefused'])
        self.assertEqual(result['cards'], 1)

    def test_foreign_folder_record_is_not_terminated(self):
        result = self.run_scenario('foreign-folder')
        self.assertTrue(result['refused'])
        self.assertTrue(result['outsiderAlive'])
        self.assertTrue(result['pointer'])

    def test_reused_pid_is_a_stale_record_and_its_new_process_survives(self):
        result = self.run_scenario('pid-reuse')
        self.assertFalse(result['refused'])
        self.assertTrue(result['outsiderAlive'])
        self.assertEqual(result['ends'], 2)
        self.assertFalse(result['pointer'])

    def test_wait_returns_stopped_without_delivering_pending_speech(self):
        result = self.run_scenario('wait')
        self.assertIn('LIVE CHAT STOPPED', result['output'])
        self.assertNotIn('must not be delivered', result['output'])
        self.assertFalse(result['waitingFlag'])

    def fake_pill(self):
        value = pill.Pill.__new__(pill.Pill)
        value.folder = str(self.folder)
        value.closing = False
        value.close_error = None
        value.save_state = mock.Mock()
        value.log_error = mock.Mock()
        value.root = mock.Mock()
        value.state = mock.Mock()
        return value

    def test_close_signals_before_shutdown_and_destroys_only_after_success(self):
        value = self.fake_pill()
        def shutdown(arguments, **kwargs):
            self.assertTrue((self.folder / 'closed.flag').exists())
            self.assertTrue((self.folder / 'stop.flag').exists())
            self.assertIn('-Data', arguments)
            self.assertIn(str(self.folder), arguments)
            self.assertIn('-KeepPill', arguments)
            return subprocess.CompletedProcess(arguments, 0, 'ended\n', '')
        with mock.patch.object(pill.subprocess, 'run', side_effect=shutdown) as run:
            value.close_and_stop()
            value.close_and_stop()
        run.assert_called_once()
        value.root.destroy.assert_called_once()

    def test_close_failure_is_visible_and_keeps_the_pill_open(self):
        value = self.fake_pill()
        with mock.patch.object(pill.subprocess, 'run', return_value=subprocess.CompletedProcess([], 1, '', 'ownership refused')):
            value.close_and_stop()
        value.root.destroy.assert_not_called()
        self.assertIn('Close failed', value.close_error)
        self.assertFalse(value.closing)
        self.assertTrue((self.folder / 'closed.flag').exists())


RUNNER = r'''
param([string]$Scripts, [string]$Fixture, [string]$Scenario)
$ErrorActionPreference = 'Stop'
$env:USERPROFILE = Join-Path $Fixture 'profile'
$env:AGENTUI_LOG_DIR = Join-Path $Fixture 'logs'
$env:AGENTUI_MAILBOX_ROOT = Join-Path $Fixture 'mailbox'
$owner = Join-Path $Fixture 'owner'
$folder = Join-Path $owner '.live-chat\fixture-chat'
$pointer = Join-Path $env:USERPROFILE '.copilot\live-chat\active.json'
New-Item -ItemType Directory $folder, (Split-Path $pointer -Parent) -Force | Out-Null
. (Join-Path $Scripts 'LiveChatSession.ps1')
$children = New-Object System.Collections.Generic.List[object]
function New-Dummy([string]$Role) {
    $process = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList '-NoProfile','-NonInteractive','-Command','Start-Sleep -Seconds 30' -PassThru -WindowStyle Hidden
    $null = $process.Handle
    $children.Add($process)
    Write-LiveChatProcessRecord -Folder $folder -Role $Role -Process $process
    return $process
}
try {
    $listener = New-Dummy 'listener'
    $pill = New-Dummy 'pill'
    [IO.File]::WriteAllText((Join-Path $folder 'status.json'), (@{state='listening';pid=$listener.Id;updatedUtc=[DateTime]::UtcNow.ToString('o')} | ConvertTo-Json))
    [IO.File]::WriteAllText($pointer, (@{owner=$owner;dataFolder=$folder} | ConvertTo-Json))
    if ($Scenario -in @('closed','after-lock','missing','failed')) {
        if ($Scenario -eq 'closed') { [IO.File]::WriteAllText((Join-Path $folder 'closed.flag'), 'closed') }
        if ($Scenario -eq 'missing') { Remove-Item -LiteralPath $pointer; Remove-Item -LiteralPath (Join-Path $folder 'pill-process.json') }
        if ($Scenario -eq 'failed') { [IO.File]::WriteAllText((Join-Path $folder 'status.json'), '{"state":"setup-problem"}') }
        $script:launched = $false
        function Start-Process { $script:launched = $true; throw 'Unexpected speech launch; test never plays audio.' }
        function New-Object {
            param([string]$TypeName, $ArgumentList)
            if ($Scenario -eq 'after-lock' -and $TypeName -eq 'Threading.Mutex') {
                $mutex = [pscustomobject]@{}
                $mutex | Add-Member ScriptMethod WaitOne { param($Timeout) [IO.File]::WriteAllText((Join-Path $folder 'closed.flag'), 'closed'); return $true }
                $mutex | Add-Member ScriptMethod ReleaseMutex {}
                $mutex | Add-Member ScriptMethod Dispose {}
                return $mutex
            }
            Microsoft.PowerShell.Utility\New-Object @PSBoundParameters
        }
        $refused = $false
        try { & (Join-Path $Scripts 'Speak-InPill.ps1') -Folder $folder -Text 'fixture text' | Out-Null } catch { $refused = $true }
        $result = @{refused=$refused;card=(Test-Path -LiteralPath (Join-Path $folder 'assistant_turns.jsonl'));launched=$script:launched}
    } elseif ($Scenario -eq 'in-flight') {
        $fake = Join-Path $Fixture 'non-speaking-scripts'
        New-Item -ItemType Directory $fake | Out-Null
        foreach ($name in @('Speak-InPill.ps1','LiveChatSession.ps1')) { Copy-Item -LiteralPath (Join-Path $Scripts $name) -Destination (Join-Path $fake $name) }
        [IO.File]::WriteAllText((Join-Path $fake 'Talk.cs'), 'public static class Talk { public static void Say(string text,string path) { System.IO.File.WriteAllText(path + ".started", "started"); System.Threading.Thread.Sleep(30000); } }')
        [IO.File]::WriteAllText((Join-Path $fake 'ProcessMute.cs'), 'public static class ProcessMute { public static int SetVolume(int id,float volume) { return 0; } public static int SetMute(int id,bool muted) { return 0; } }')
        $parent = Start-Process powershell -ArgumentList '-NoProfile','-NonInteractive','-File',("`"" + (Join-Path $fake 'Speak-InPill.ps1') + "`""),'-Folder',("`"" + $folder + "`""),'-Text','fixture' -PassThru -WindowStyle Hidden -RedirectStandardError (Join-Path $Fixture 'simulated-speech-error.log')
        $null = $parent.Handle
        $children.Add($parent)
        $startedPath = Join-Path $folder 'speaking.json.started'
        $deadline = [DateTime]::UtcNow.AddSeconds(20)
        while (-not (Test-Path -LiteralPath $startedPath) -and [DateTime]::UtcNow -lt $deadline -and -not $parent.HasExited) { Start-Sleep -Milliseconds 100 }
        $speechChild = Get-LiveChatOwnedProcess -Folder $folder -Role 'speaker'
        if ($speechChild) { $children.Add($speechChild) }
        if (-not (Test-Path -LiteralPath $startedPath)) {
            $details = Get-Content -LiteralPath (Join-Path $Fixture 'simulated-speech-error.log') -Raw -ErrorAction SilentlyContinue
            throw "The non-speaking speech fixture did not start within twenty seconds. $details"
        }
        if (-not $speechChild) { throw 'The started non-speaking fixture has no owned speaker process.' }
        [IO.File]::WriteAllText((Join-Path $folder 'closed.flag'), 'closed')
        & (Join-Path $Scripts 'Stop-LiveChat.ps1') -Owner $owner -Data $folder | Out-Null
        $parentStopped = $parent.WaitForExit(5000)
        $laterRefused = $false
        try { & (Join-Path $fake 'Speak-InPill.ps1') -Folder $folder -Text 'later' | Out-Null } catch { $laterRefused = $true }
        $result = @{parentStopped=$parentStopped;childStopped=$speechChild.HasExited;laterRefused=$laterRefused;cards=@(Get-Content (Join-Path $folder 'assistant_turns.jsonl')).Count}
    } elseif ($Scenario -eq 'wait') {
        [IO.File]::WriteAllText((Join-Path $folder 'handled.txt'), '')
        [IO.File]::WriteAllText((Join-Path $folder 'user_turns.jsonl'), '{"utc":"2026-01-01T00:00:01.000Z","text":"must not be delivered"}')
        [IO.File]::WriteAllText((Join-Path $folder 'closed.flag'), 'closed')
        $output = & (Join-Path $Scripts 'Wait-UserTurn.ps1') -NoWait -Folder $folder | Out-String
        $result = @{output=$output;waitingFlag=(Test-Path -LiteralPath (Join-Path $folder 'listening.flag'))}
    } else {
        $speaker = New-Dummy 'speaker'
        $worker = New-Dummy 'worker'
        $acknowledger = New-Dummy 'acknowledger'
        $started = @(@{event='started';id='first';utc='2026-01-01T00:00:00.000Z';owner=$owner;chat='fixture-chat'},@{event='started';id='second';utc='2026-01-02T00:00:00.000Z';owner=$owner;chat='fixture-chat'})
        $sessions = Join-Path $folder 'sessions.jsonl'
        [IO.File]::WriteAllText($sessions, (($started | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n") + "`n")
        [IO.File]::WriteAllText((Join-Path $folder 'transcript.txt'), 'preserved transcript')
        if ($Scenario -eq 'missing-pointer') { Remove-Item -LiteralPath $pointer }
        if ($Scenario -eq 'other-ended') {
            Remove-Item -LiteralPath $pointer
            $other = Join-Path $owner '.live-chat\finished-chat'
            New-Item -ItemType Directory $other | Out-Null
            [IO.File]::WriteAllText((Join-Path $other 'sessions.jsonl'), '{"event":"started","id":"old"}' + "`n" + '{"event":"ended","id":"old"}' + "`n")
        }
        if ($Scenario -in @('pid-reuse','foreign-folder')) {
            $path = Join-Path $folder 'speaker-process.json'
            $record = Get-Content $path -Raw | ConvertFrom-Json
            if ($Scenario -eq 'pid-reuse') { $record.createdFileTime = ([long]$record.createdFileTime + 1).ToString() }
            else { $record.folder = Join-Path $Fixture 'other-chat' }
            [IO.File]::WriteAllText($path, ($record | ConvertTo-Json))
        }
        $refused = $false
        try {
            if ($Scenario -in @('missing-pointer','other-ended')) { & (Join-Path $Scripts 'Stop-LiveChat.ps1') -Owner $owner | Out-Null }
            else { & (Join-Path $Scripts 'Stop-LiveChat.ps1') -Owner $owner -Data $folder | Out-Null }
        } catch { $refused = $true }
        $ends = @(Get-Content $sessions | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object event -eq 'ended').Count
        $endsAgain = $ends
        if ($Scenario -eq 'stop') {
            & (Join-Path $Scripts 'Stop-LiveChat.ps1') -Owner $owner -Data $folder | Out-Null
            $endsAgain = @(Get-Content $sessions | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object event -eq 'ended').Count
        }
        $refusedAgain = $false
        if ($Scenario -eq 'other-ended') {
            try { & (Join-Path $Scripts 'Stop-LiveChat.ps1') -Owner $owner | Out-Null } catch { $refusedAgain = $true }
        }
        $result = @{refusedAgain=$refusedAgain;refused=$refused;outsiderAlive=(-not $speaker.HasExited);allStopped=(@($children | Where-Object { -not $_.HasExited }).Count -eq 0);ends=$ends;endsAgain=$endsAgain;pointer=(Test-Path -LiteralPath $pointer);closed=(Test-Path -LiteralPath (Join-Path $folder 'closed.flag'));transcriptPreserved=([IO.File]::ReadAllText((Join-Path $folder 'transcript.txt')) -eq 'preserved transcript');legacyStatus=(Test-Path -LiteralPath (Join-Path $owner '.live-chat\status.json'))}
    }
    Write-Output ('RESULT:' + ($result | ConvertTo-Json -Compress))
} finally {
    [IO.File]::WriteAllText((Join-Path $folder 'closed.flag'), 'closed')
    foreach ($process in $children) {
        try {
            if (-not $process.HasExited) { $process.Kill() }
            if (-not $process.WaitForExit(5000)) { throw 'An owned non-speaking test process failed to stop within five seconds.' }
        } finally { $process.Dispose() }
    }
    if ($Scenario -eq 'in-flight') { Stop-LiveChatOwnedProcess -Folder $folder -Role 'speaker' }
}
'''

if __name__ == '__main__':
    unittest.main(argv=[sys.argv[0]] + remaining)
