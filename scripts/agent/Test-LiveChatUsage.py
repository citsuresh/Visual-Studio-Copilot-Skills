"""Offline numeric usage/baseline/animation tests; no VS, microphone, speech or desktop input."""
import argparse
import ast
from datetime import datetime, timedelta, timezone
from decimal import Decimal
import importlib.util
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock

parser = argparse.ArgumentParser()
parser.add_argument('--scripts', type=Path, default=Path(__file__).resolve().parents[2] / 'live-chat' / 'scripts')
options, remaining = parser.parse_known_args()
sys.dont_write_bytecode = True
sys.path.insert(0, str(options.scripts.resolve()))
import live_chat_usage as usage
spec = importlib.util.spec_from_file_location('usage_pill', options.scripts / 'live_chat_pill.py')
pill = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pill)

CHAT = '3fed2dd6-5aa3-4c50-acf7-a5324493458b'
SCOPE = '916b68f8-55de-455f-abec-7d130820b935'
OTHER = '04403ea6-7bd8-47c0-8d97-2e7dba4d6bca'
NOW = datetime(2026, 12, 23, 10, 0, tzinfo=timezone.utc)


class UsageTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='live-usage-')
        self.addCleanup(temporary.cleanup)
        self.folder = Path(temporary.name) / CHAT
        self.folder.mkdir()
        self.config = dict(schema=1, scopeId=SCOPE, chat=CHAT, vsProcessId=123,
                           vsCreatedFileTime='456', windowsSessionId=7, baselineState='available',
                           baselineCredits='100', baselineCapturedUtc=(NOW - timedelta(seconds=30)).isoformat())
        self.data = {key: self.config[key] for key in ('schema', 'scopeId', 'chat', 'vsProcessId', 'vsCreatedFileTime', 'windowsSessionId')}
        self.data.update(state='available', credits=123.75, detail='Numeric VS counter.', updatedUtc=NOW.isoformat())
        self.save()

    def save(self):
        (self.folder / 'usage-config.json').write_text(json.dumps(self.config), encoding='utf-8')
        (self.folder / 'usage.json').write_text(json.dumps(self.data), encoding='utf-8')

    def read(self, **kwargs):
        return usage.read_usage(self.folder, now=NOW, verify_process=kwargs.get('verify_process', lambda *args: True))

    def capture(self):
        return usage.capture_baseline(self.folder, timeout=0, now=lambda: NOW, verify_process=lambda *args: True)

    def test_legacy_baseline_reader_preserves_its_original_delta(self):
        snapshot = self.read()
        self.assertEqual(snapshot.credits, Decimal('23.75'))

    def test_missing_or_unavailable_baseline_never_assumes_zero(self):
        for state in (None, 'pending', 'unavailable'):
            with self.subTest(state=state):
                self.config['baselineState'] = state
                self.save()
                snapshot = self.read()
                self.assertEqual(snapshot.state, 'unavailable')
                self.assertIsNone(snapshot.credits)

    def test_capture_freezes_fresh_baseline_and_repeated_start_preserves_it(self):
        self.config['baselineState'] = 'pending'
        self.save()
        self.assertEqual(self.capture()['state'], 'available')
        path = self.folder / 'usage-config.json'
        original = path.read_bytes()
        self.data['credits'] = 150
        (self.folder / 'usage.json').write_text(json.dumps(self.data), encoding='utf-8')
        self.assertEqual(self.capture()['state'], 'available')
        self.assertEqual(path.read_bytes(), original)
        self.assertEqual(self.read().credits, Decimal('26.25'))
        self.assertFalse(list(self.folder.glob('*.tmp')))

    def test_pre_start_sample_cannot_be_a_starting_baseline_or_late_zero(self):
        self.config['baselineState'] = 'pending'
        self.data['updatedUtc'] = (NOW - timedelta(milliseconds=1)).isoformat()
        self.save()
        self.assertEqual(self.capture()['state'], 'unavailable')
        self.data['updatedUtc'] = NOW.isoformat()
        self.data['credits'] = 150
        (self.folder / 'usage.json').write_text(json.dumps(self.data), encoding='utf-8')
        self.assertIsNone(self.read().credits)
        self.assertEqual(self.capture()['state'], 'unavailable')

    def test_scope_change_during_capture_is_refused(self):
        self.config['baselineState'] = 'pending'
        self.save()
        def change(*args):
            self.config['scopeId'] = OTHER
            (self.folder / 'usage-config.json').write_text(json.dumps(self.config), encoding='utf-8')
            return True
        with self.assertRaisesRegex(ValueError, 'scope changed'):
            usage.capture_baseline(self.folder, timeout=0, now=lambda: NOW, verify_process=change)
        self.assertEqual(json.loads((self.folder / 'usage-config.json').read_text())['scopeId'], OTHER)

    def test_reset_remains_unavailable_across_reader_restarts_until_new_scope(self):
        self.data['credits'] = 99
        self.save()
        self.assertEqual(self.read().state, 'reset')
        self.data['credits'] = 150
        self.save()
        self.assertEqual(self.read().state, 'reset')
        self.config['scopeId'] = self.data['scopeId'] = OTHER
        self.config['baselineCredits'] = '149'
        self.save()
        self.assertEqual(self.read().credits, Decimal('1'))

    def test_owner_chat_scope_and_pid_creation_mismatches_are_unavailable(self):
        for key, value in (('scopeId', OTHER), ('chat', OTHER), ('vsProcessId', 124),
                           ('vsCreatedFileTime', '457'), ('windowsSessionId', 8)):
            with self.subTest(key=key):
                original = self.data[key]
                self.data[key] = value
                self.save()
                self.assertIsNone(self.read().credits)
                self.data[key] = original
        self.save()
        self.assertIsNone(self.read(verify_process=lambda *args: False).credits)

    def test_boolean_metadata_is_not_accepted_as_integer_identity(self):
        for key in ('schema', 'vsProcessId', 'windowsSessionId'):
            with self.subTest(key=key):
                original = self.data[key]
                self.data[key] = True
                self.save()
                self.assertEqual(self.read().state, 'error')
                self.data[key] = original
        self.config['windowsSessionId'] = True
        self.save()
        self.assertEqual(self.read().state, 'error')

    def test_invalid_and_missing_numbers_are_errors_not_zero(self):
        for value in (None, True, '123', -1, math.nan, math.inf, 1e15):
            with self.subTest(value=value):
                self.data['credits'] = value
                self.save()
                snapshot = self.read()
                self.assertEqual(snapshot.state, 'error')
                self.assertIsNone(snapshot.credits)

    def test_exact_freshness_bound_and_future_timestamp(self):
        for seconds, state in ((10, 'available'), (10.001, 'stale'), (-2, 'available'), (-2.001, 'error')):
            with self.subTest(seconds=seconds):
                self.data['updatedUtc'] = (NOW - timedelta(seconds=seconds)).isoformat()
                self.save()
                snapshot = self.read()
                self.assertEqual(snapshot.state, state)
                if state in ('available', 'stale'):
                    self.assertEqual(snapshot.credits, Decimal('23.75'))

    def test_missing_bridge_bad_json_and_oversized_files_are_explicit(self):
        path = self.folder / 'usage.json'
        path.unlink()
        self.assertIn('Live Chat Usage Bridge', self.read().detail)
        path.write_text('{invalid', encoding='utf-8')
        self.assertEqual(self.read().state, 'error')
        path.write_text(' ' * 4097, encoding='utf-8')
        self.assertEqual(self.read().state, 'error')
        (self.folder / 'usage-config.json').unlink()
        self.assertEqual(self.read().state, 'unavailable')

    def test_closure_paused_and_unavailable_statuses_never_expose_raw_total(self):
        for state in ('paused', 'unavailable'):
            self.data['state'] = state
            self.save()
            snapshot = self.read()
            self.assertEqual(snapshot.credits, Decimal('23.75') if state == 'paused' else None)
        for flag in ('closed.flag', 'stop.flag'):
            path = self.folder / flag
            path.touch()
            self.assertIsNone(self.read().credits)
            path.unlink()

    def test_native_process_validation_pins_handle_and_rejects_reuse(self):
        def get_times(handle, created, *args):
            created._obj.value = 456
            return 1
        def get_session(pid, target):
            target._obj.value = 7
            return 1
        kernel = types.SimpleNamespace(OpenProcess=mock.Mock(return_value=55), GetProcessTimes=mock.Mock(side_effect=get_times),
                                       ProcessIdToSessionId=mock.Mock(side_effect=get_session),
                                       WaitForSingleObject=mock.Mock(return_value=258), CloseHandle=mock.Mock())
        with mock.patch.object(usage.ctypes, 'WinDLL', return_value=kernel):
            self.assertTrue(usage.process_matches(123, '456', 7))
            self.assertFalse(usage.process_matches(123, '457', 7))
            self.assertFalse(usage.process_matches(123, '456', 8))
            kernel.WaitForSingleObject.return_value = 0
            self.assertFalse(usage.process_matches(123, '456', 7))
        self.assertEqual(kernel.CloseHandle.call_count, 4)

    def test_closure_during_capture_returns_without_writing_baseline(self):
        self.config['baselineState'] = 'pending'
        self.save()
        original = (self.folder / 'usage-config.json').read_bytes()
        (self.folder / 'closed.flag').touch()
        self.assertEqual(self.capture()['state'], 'unavailable')
        self.assertEqual((self.folder / 'usage-config.json').read_bytes(), original)


class StartupUsageTests(unittest.TestCase):
    def scenario(self, case):
        fixture_source = next(parent / 'scripts' / 'agent' / 'Test-LiveChatSetup.py'
                              for parent in Path(__file__).resolve().parents
                              if (parent / 'scripts' / 'agent' / 'Test-LiveChatSetup.py').is_file())
        tree = ast.parse(fixture_source.read_text(encoding='utf-8-sig'))
        runner = next(ast.literal_eval(node.value) for node in tree.body if isinstance(node, ast.Assign)
                      and any(isinstance(target, ast.Name) and target.id == 'RUNNER' for target in node.targets))
        runner = runner.replace('test-chat', CHAT)
        runner = runner.replace("function Test-SpeechOutput", """function Get-UsageOwner {
 param([int]$HostProcessId)
 if ($env:USAGE_CASE -eq 'wrong-owner') { throw [ArgumentException]::new('fixture wrong VS owner') }
 return @{vsProcessId=$HostProcessId;vsCreatedFileTime='456';windowsSessionId=[Diagnostics.Process]::GetCurrentProcess().SessionId}
}
function Test-SpeechOutput""")
        runner = runner.replace("'Test-Running', 'Test-SpeechOutput'", "'Test-Running', 'Test-SpeechOutput', 'Get-UsageOwner'")
        runner = runner.replace("$script:pillOpen = $false", "$script:pillOpen = $Scenario -in @('reuse','owner-change')")
        runner = runner.replace("@('existing-stale','unknown-owner')", "@('existing-stale','unknown-owner','reuse','owner-change')")
        baseline = """
if ($args[0] -eq '-B') {
 $folder = Join-Path $env:SETUP_FIXTURE 'owner\\.live-chat\\CHAT'
 $path = Join-Path $folder 'usage-config.json'
 $config = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
 $stamp = [DateTime]::UtcNow.ToString('o')
 $state = if ($env:USAGE_CASE -eq 'no-bridge') { 'unavailable' } else { 'available' }
 $config.baselineState = $state
 $config.baselineDetail = 'fixture bridge status'
 if ($state -eq 'available') {
  $config | Add-Member NoteProperty baselineCredits '123.75'
  $config | Add-Member NoteProperty baselineCapturedUtc $stamp
 }
 [IO.File]::WriteAllText($path, ($config | ConvertTo-Json))
 if ($env:USAGE_CASE -eq 'closed') { [IO.File]::WriteAllText((Join-Path $folder 'closed.flag'), 'closed') }
 Write-Output (@{state=$state;capturedUtc=$stamp;detail='fixture bridge status'} | ConvertTo-Json -Compress)
 return
}
""".replace('CHAT', CHAT)
        runner = runner.replace("if ($env:SETUP_SCENARIO -eq 'missing')", baseline + "if ($env:SETUP_SCENARIO -eq 'missing')")
        prepare = """
$VsProcessId = if ($Scenario -eq 'owner-change') { 988 } else { 987 }
if ($Scenario -in @('reuse','owner-change')) {
 $data = Join-Path $Owner '.live-chat\\CHAT'
 $shared = Join-Path $env:USERPROFILE '.copilot\\live-chat'
 New-Item -ItemType Directory $data, $shared -Force | Out-Null
 $scope = 'SCOPE'
 $config = @{schema=1;scopeId=$scope;chat=$Chat;vsProcessId=987;vsCreatedFileTime='456';windowsSessionId=[Diagnostics.Process]::GetCurrentProcess().SessionId;baselineState='available';baselineCredits='123.75';baselineCapturedUtc=[DateTime]::UtcNow.AddMinutes(-1).ToString('o')}
 $pointer = @{owner=$Owner;chat=$Chat;dataFolder=$data;usageSchema=1;usageScopeId=$scope;vsProcessId=987;vsCreatedFileTime='456';windowsSessionId=$config.windowsSessionId;startedUtc=$config.baselineCapturedUtc}
 $pointerText = $pointer | ConvertTo-Json
 $configText = $config | ConvertTo-Json
 [IO.File]::WriteAllText((Join-Path $shared 'active.json'), $pointerText)
 [IO.File]::WriteAllText((Join-Path $Fixture 'before-pointer.json'), $pointerText)
 [IO.File]::WriteAllText((Join-Path $data 'usage-config.json'), $configText)
 [IO.File]::WriteAllText((Join-Path $Fixture 'before-config.json'), $configText)
 [IO.File]::WriteAllText((Join-Path $data 'status.json'), (@{state='listening';pid=24680;updatedUtc=[DateTime]::UtcNow.ToString('o')} | ConvertTo-Json))
 [IO.File]::WriteAllText((Join-Path $data 'sessions.jsonl'), (@{event='started';id='lc-fixture';utc=$config.baselineCapturedUtc;usageScopeId=$scope} | ConvertTo-Json -Compress) + "`n")
}
""".replace('CHAT', CHAT).replace('SCOPE', SCOPE)
        runner = runner.replace('$errors = $null', prepare + '\n$errors = $null')
        temporary = tempfile.TemporaryDirectory(prefix='usage-start-')
        self.addCleanup(temporary.cleanup)
        folder = Path(temporary.name)
        script = folder / 'runner.ps1'
        script.write_text(runner, encoding='utf-8')
        scenario = case if case in ('reuse', 'owner-change', 'closed') else 'ready'
        result = subprocess.run(['powershell', '-NoProfile', '-NonInteractive', '-File', str(script),
                                 '-Starter', str((options.scripts / 'Start-LiveChat.ps1').resolve()),
                                 '-Fixture', str(folder), '-Scenario', scenario], capture_output=True, text=True,
                                timeout=40, env=dict(os.environ, USAGE_CASE=case))
        return folder, result

    def test_start_pins_scope_without_capturing_a_cost_baseline(self):
        folder, result = self.scenario('ready')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        data = folder / 'owner' / '.live-chat' / CHAT
        config = json.loads((data / 'usage-config.json').read_text(encoding='utf-8-sig'))
        pointer = json.loads((folder / 'profile' / '.copilot' / 'live-chat' / 'active.json').read_text(encoding='utf-8-sig'))
        marker = json.loads((data / 'sessions.jsonl').read_text(encoding='utf-8-sig'))
        self.assertEqual(config['baselineState'], 'disabled')
        self.assertNotIn('baselineCredits', config)
        self.assertEqual(config['vsProcessId'], 987)
        self.assertEqual(config['scopeId'], pointer['usageScopeId'])
        self.assertEqual(config['scopeId'], marker['usageScopeId'])
        self.assertIn('LIVE CHAT STARTED', result.stdout)

    def test_optional_usage_or_invalid_vs_owner_does_not_break_ready_audio(self):
        for case in ('no-bridge', 'wrong-owner'):
            with self.subTest(case=case):
                folder, result = self.scenario(case)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                config = json.loads((folder / 'owner' / '.live-chat' / CHAT / 'usage-config.json').read_text(encoding='utf-8-sig'))
                self.assertEqual(config['baselineState'], 'unavailable' if case == 'wrong-owner' else 'disabled')
                self.assertNotIn('baselineCredits', config)
                if case == 'wrong-owner':
                    self.assertIn('USAGE OPTIONAL', result.stdout)
                self.assertIn('LIVE CHAT STARTED', result.stdout)

    def test_closure_before_ready_does_not_record_success_or_start_acknowledger(self):
        folder, result = self.scenario('closed')
        self.assertEqual(result.returncode, 5, result.stdout + result.stderr)
        self.assertNotIn('LIVE CHAT STARTED', result.stdout)
        self.assertFalse((folder / 'owner' / '.live-chat' / CHAT / 'sessions.jsonl').exists())
        self.assertNotIn('acknowledger', (folder / 'events.txt').read_text(encoding='utf-8-sig'))

    def test_reused_start_preserves_scope_pointer_baseline_and_marker(self):
        folder, result = self.scenario('reuse')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((folder / 'before-pointer.json').read_bytes(), (folder / 'profile' / '.copilot' / 'live-chat' / 'active.json').read_bytes())
        self.assertEqual((folder / 'before-config.json').read_bytes(), (folder / 'owner' / '.live-chat' / CHAT / 'usage-config.json').read_bytes())
        self.assertIn('LIVE CHAT RUNNING id=lc-fixture', result.stdout)

    def test_changing_vs_owner_requires_explicit_stop_start_without_mutation(self):
        folder, result = self.scenario('owner-change')
        self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
        self.assertEqual((folder / 'before-pointer.json').read_bytes(), (folder / 'profile' / '.copilot' / 'live-chat' / 'active.json').read_bytes())
        self.assertEqual((folder / 'before-config.json').read_bytes(), (folder / 'owner' / '.live-chat' / CHAT / 'usage-config.json').read_bytes())
        self.assertIn('USAGE OWNER CHANGE REFUSED', result.stdout)


class AnimationTests(unittest.TestCase):
    def snapshot(self, credits, state='available', scope=SCOPE):
        return usage.UsageSnapshot(state, Decimal(str(credits)) if credits is not None else None, 'Test numeric status.', scope)

    def model(self):
        model = usage.UsageAnimation()
        model.accept(self.snapshot(1), -1, True)
        return model

    def test_increase_animates_even_when_clock_starts_at_zero(self):
        model = self.model()
        model.accept(self.snapshot(3), 0, True)
        self.assertEqual(model.started, 0)
        self.assertTrue(model.advance(0.3))
        self.assertEqual(model.shown, Decimal('2.750'))
        self.assertGreater(model.jitter(0.3)[2], 0)
        self.assertEqual(model.jitter(0.4)[2], 0)
        self.assertFalse(model.advance(0.6))
        self.assertEqual(model.shown, Decimal('3'))

    def test_equal_value_does_not_restart_and_mid_animation_increase_is_continuous(self):
        model = self.model()
        model.accept(self.snapshot(3), 0, True)
        model.accept(self.snapshot(3), 0.15, True)
        self.assertEqual(model.started, 0)
        current = model.shown
        model.accept(self.snapshot(4), 0.15, True)
        self.assertEqual(model.start_value, current)
        self.assertEqual(model.shown, current)

    def test_decreases_scope_changes_and_disabled_animations_snap(self):
        for snapshot, animate in ((self.snapshot(0.5), True), (self.snapshot(3, scope=OTHER), True), (self.snapshot(3), False)):
            with self.subTest(snapshot=snapshot, animate=animate):
                model = self.model()
                model.accept(snapshot, 0, animate)
                self.assertIsNone(model.started)
                self.assertEqual(model.shown, snapshot.credits)
                self.assertEqual(model.jitter(0)[2], 0)

    def test_non_available_states_cancel_animation(self):
        for state in ('stale', 'paused', 'unavailable', 'error', 'reset'):
            with self.subTest(state=state):
                model = self.model()
                model.accept(self.snapshot(3), 0, True)
                model.accept(self.snapshot(2 if state in ('stale', 'paused') else None, state), 0.1, True)
                self.assertIsNone(model.started)
                self.assertEqual(model.shown, Decimal('2') if state in ('stale', 'paused') else None)

    def test_missing_windows_animation_preference_is_an_explicit_error(self):
        with mock.patch.object(usage.ctypes.windll.user32, 'SystemParametersInfoW', return_value=0):
            with self.assertRaisesRegex(OSError, 'disabled'):
                usage.animations_enabled()

    def window(self):
        window = object.__new__(pill.Pill)
        window.closing = window.collapsed = False
        window.folder = 'synthetic-unused-folder'
        window.usage = usage.UsageAnimation()
        window.usage_reader = types.SimpleNamespace(snapshot=mock.Mock(return_value=self.snapshot(1)))
        window.usage_job, window.usage_next_poll, window.usage_text, window.usage_note = None, 0, None, ''
        window.usage_animations = True
        window.root, window.usage_label, window.usage_bolt, window.canvas = mock.Mock(), mock.Mock(), mock.Mock(), mock.Mock()
        window.usage_row, window.body = mock.Mock(), mock.Mock()
        window.usage_row.winfo_manager.return_value = ''
        window.usage_bolt_item = 1
        window.signature, window.page_end, window.rendered = ('existing',), 25, [('unchanged',)]
        return window

    def test_usage_updates_do_not_touch_cards_paging_scroll_or_signature(self):
        window = self.window()
        with mock.patch.object(pill.time, 'monotonic', return_value=0):
            window.update_usage()
        window.root.after.assert_not_called()
        window.usage_reader.snapshot.return_value = self.snapshot(2)
        with mock.patch.object(pill.time, 'monotonic', return_value=1):
            window.update_usage()
        self.assertEqual(window.root.after.call_args.args[0], 40)
        self.assertEqual(window.signature, ('existing',))
        self.assertEqual(window.page_end, 25)
        self.assertEqual(window.rendered, [('unchanged',)])
        self.assertFalse(window.canvas.mock_calls)
        token = window.usage_job
        window.stop_usage_animation()
        window.root.after_cancel.assert_called_once_with(token)
        self.assertIsNone(window.usage_job)

    def test_unavailable_and_error_readings_hide_the_row_without_stale_text(self):
        for state in ('unavailable', 'error'):
            with self.subTest(state=state):
                window = self.window()
                window.usage.accept(self.snapshot(1), 0, False)
                window.draw_usage(0)
                window.usage_row.pack.assert_called_once()
                self.assertIn('Current usage: 1.0 credits', window.usage_label.config.call_args.kwargs['text'])
                window.usage_label.reset_mock()
                window.usage.accept(self.snapshot(None, state), 1, True)
                window.draw_usage(1)
                window.usage_row.pack_forget.assert_called_once()
                window.usage_label.config.assert_not_called()

    def test_stale_value_is_dimmed_with_age_and_does_not_animate(self):
        window = self.window()
        stamp = datetime.now(timezone.utc) - timedelta(seconds=125)
        window.usage.accept(usage.UsageSnapshot('stale', Decimal('1.8'), 'probe timed out', 'scope', stamp), 0, True)
        window.draw_usage(0)
        window.usage_row.pack_forget.assert_not_called()
        self.assertEqual(window.usage_label.config.call_args.kwargs['text'],
                         'Current usage: 1.8 credits (last seen 2 min ago)')
        self.assertEqual(window.usage_label.config.call_args.kwargs['fg'], pill.MUTED)
        self.assertEqual(window.usage_bolt.itemconfig.call_args.kwargs['fill'], pill.MUTED)
        self.assertIsNone(window.usage.started)
        window.collapsed = True
        window.draw_usage(1)
        window.usage_row.pack_forget.assert_called_once()

    def test_close_stops_the_reader_after_flags_and_before_owned_shutdown(self):
        with tempfile.TemporaryDirectory(prefix='uia-pill-close-') as folder:
            window = self.window()
            window.folder = folder
            window.save_state = mock.Mock()
            window.usage_reader.close = mock.Mock()
            def shutdown(*args, **kwargs):
                self.assertTrue((Path(folder) / 'closed.flag').exists())
                self.assertTrue((Path(folder) / 'stop.flag').exists())
                window.usage_reader.close.assert_called_once()
                return types.SimpleNamespace(returncode=0, stdout='', stderr='')
            with mock.patch.object(pill.subprocess, 'run', side_effect=shutdown):
                window.close_and_stop()
            window.root.destroy.assert_called_once()


if __name__ == '__main__':
    unittest.main(argv=[sys.argv[0]] + remaining)
