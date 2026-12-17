# Project State

This file is overwritten (not appended) at the end of each working session. Earlier snapshots are in git history.

## Current focus

2026-12-04: an agent theme for the orchestrated Visual Studio window, a presence watcher, and a GraphTools MSBuild fix found on a
second machine. `agent-orchestrator` is at v49 (v48 pushed; v49 uncommitted: changelog moved to references/changelog.md), `ui-interaction` at v30, `read-aloud` is unversioned (not in the index). All
committed, pushed (`origin/main` 3b98a1a) and installed.
- v47 (agent theme): while a Visual Studio window is orchestrated it shows an agent theme (preferred "Green Light", fallback
  "Sunny Day", the person may name another with `Get-AgentThemeStatus.ps1 -SetPreference`), then its own theme is restored. The
  theme changes ONLY during orchestration, for whichever instance is the target (no hive or experimental special case). Scripts:
  `Get-AgentThemeStatus.ps1` (read-only plan at start), `Set-AgentWindowTheme.ps1` (`-Hwnd` begin, `-Restore`, `-DryRun`,
  `-Explore`), library `AgentTheme.ps1`. One state entry per window is written BEFORE the switch; a window already showing an agent
  theme gets a "shared" entry so the last window out restores the true original (this differs from the feedback's rule 6).
- How the switch is driven: Tools > Theme through UI Automation, no keys. Invoking Tools > Options through UIA opened nothing (three
  tries, 26 s each), and the DTE properties `SelectedTheme`/`Themes` are empty (`CanSelectTheme` False) until the Options page has
  loaded. The Theme submenu lists the themes, marks the current one with `SelectionItemPattern.IsSelected`, and applies a theme when
  invoked. Live evidence, one window, one machine (Visual Studio 18 Insiders): Light to Sunny Day, read back, restored to Light,
  read back; Begin about 14 s (mostly the idle check), switch about 1 s, restore about 3 s.
- Bugs only the real run showed (the simulated menu could not): the idle check passed `-QuietSeconds 2` to a watcher that needs at
  least 5 (read as "not idle"); dot-sourcing `AgentCursor.ps1` reset this script's `$Restore` (it has its own `param`), so a restore
  ran as a begin; a script block lost its scope; a helper was dropped in a rewrite. Source checks in `Test-AgentWindowTheme.ps1`
  now cover them.
- v30 (`ui-interaction`): `Watch-UserInput.ps1` counts key presses, clicks and scrolls and ignores mouse movement (never records
  which key). Live run, one machine, 15 s: 28 input samples and 141 move samples, counted separately; the person confirmed the
  counts matched. Nothing calls it yet; the senders keep their own quiet-keyboard wait.
- GraphTools (separate repo `citsuresh/GraphTools`, now version 3, pushed and verified on a second machine): `RegisterDefaults()`
  threw "No instances of MSBuild could be detected" there because its only SDK (11) is newer than the net8.0 runtime, and the .NET
  Core build of Microsoft.Build.Locator skips such SDKs and never lists Visual Studio. Fix: `RollForward=LatestMajor` in Builder and
  Query, plus `MSBuildRegistration.Register()` (RegisterDefaults, then the highest listed instance, then vswhere) that prints the
  route on stderr. Version 3 stops that stderr note from failing the installer's smoke check (Windows PowerShell 5.1 turns a
  redirected native stderr line into a terminating error under `Stop`; the wrapper and the build script now run the program under
  `Continue`). Verified there: BUILD OK, Builder on runtime 11, route RegisterDefaults, graph 34,398 nodes and 65,184 edges.
- Earlier this cycle (see git history): v46 Claude desktop chat route (`Send-ClaudePrompt.ps1`, `Read-ClaudeReply.ps1`), v45
  `-WaitReply` fix, read-aloud meeting check, and the model-switch rules (a session can switch its own model through the window's
  model menu; applies from the NEXT reply; rules live in the user's GLOBAL `~/.claude/CLAUDE.md`, this repo's `CLAUDE.md` holds only
  project-specific instructions).
- Offline suites at last run: theme status 38, window theme 51, send-agent-message 88, input watcher 13, Claude sender 28, Claude
  reader 23, router 88, choice prompt 31, user activity 81, watcher 19 (via `-Command` only), read-aloud 8 groups, check-repo 23, unbumped warning 6, agent-mailbox 101.
- Standing user rules: UI automation must never disturb a person typing; keep testing cheap (offline first, batch live runs);
  commit, push and install only when asked; model suggestions follow the global file; commit email for every clone here and under
  `~/.copilot/toolkits` is the person's own address set in each repo's local git config.

## Recently changed

- 2026-12-17 (uncommitted): new skill `live-chat` v1 (spoken two-way conversation: live transcriber, chat-card window, spoken replies with barge-in) with its README row, `docs/SCRIPTS.md` rows, a design decision and an index entry.
- 2026-12-04 (pushed): v47 `2c3814d`, ui-interaction v30 `3b98a1a`. GraphTools `acad6f1` (v2) and `3b6b7ef` (v3) in its own repo.
- This commit: this file only (the global `~/.claude/CLAUDE.md` also gained five pitfalls, but it is not in this repo).
- Not committed: `.github/copilot-instructions.md` (Bootstrap-generated, stays out).

## Open tasks/bugs

- Theme, not verified: Green Light itself (not installed on the test machine); two orchestrated windows at once; whether other open
  windows of the same installation change live; a theme menu that does not mark the current entry (then nothing is changed,
  `OriginalUnknown`); Visual Studio builds other than 18 Insiders. Begin waits for an idle chat and a quiet keyboard.
- Not verified from earlier sessions: a reply read from a live Claude worker that runs the mailbox listener; a send into a busy
  Claude chat that queues; multi-line text; reaching a chat that is not the active one; the meeting check with a real meeting
  and with a crashed app's stale microphone entry (`"meeting":"off"` is the workaround).
- GraphTools: the BuildHost warnings in the OpenWayCOSEM graph build (BuildHost shutdown, "not responding", legacy framework and
  x86/MSIL mismatches) appeared on both the helper binary and the final one with identical counts; probably the old-style
  .NET Framework projects, not confirmed. The vswhere fallback route has never run on a real machine.
- Mailbox: the worker's self-stop after two timeouts and a worker that never listens again are tested offline only; waits longer
  than 400 s are untried.
- Ten other scripts still use `$PSScriptRoot` in a `param()` default, empty under `powershell.exe -File` (user chose to leave
  them). `Test-ReadAloud.ps1` and `Test-WatcherProgress.ps1` run only via `-Command`.
- Idea, not started: split `AgentCursor.ps1` into a library (no `param`) and a command-line script, so dot-sourcing it cannot reset
  the caller's variables; skip the idle check at theme Begin when the orchestrator already knows the worker is idle (about 10 s).
- `scripts/Check-Repo.ps1` (self-check, run before a commit) reports 0 FAIL and 2 WARN: 18 legacy files with LF line endings (harmless, git sees no difference) and `Install-Skills.ps1` has non-ASCII text without a BOM. It is not wired into `.githooks`; the person decides.
- Teams screen-share detection for the quiet wait is untested until the person can share a screen.
  The same detection would serve read-aloud: its meeting check (`Test-MeetingActive.ps1`) only sees an app holding the microphone, so a Teams screen share without the microphone is not detected and speech would still play. The UI senders (`Send-CopilotPrompt.ps1`, the conservative send, `Select-ChoicePromptOption.ps1`, `Send-ClaudePrompt.ps1`) would refuse to type on the same signal. The mailbox tier needs none. Plan: test a real share, then one shared "presenting or in a call" check for both.
- The Windows agent-activity limit: input sent by this machine's agents cannot be told from the person's input.
- Carried forward from earlier sessions, not re-checked in this one: notification v2 enable/stop branches partly untested and no
  phone-reply bridge; TTS cases not run (NoVoice with ducking, PowerShell 7, a real chat triggering "enable tts"); hooks need
  `git config core.hooksPath .githooks` once per clone; the separate AgentDebugToolkit repo (old `Watch-CopilotChat.ps1` name,
  list-windows flag message, an interactive-desktop test trait, two uncommitted graph doc files); the 2026-11-13 secrets/personal-data review found nothing in the four
  repos (a username path remains only in the Bootstrap-generated `.github/copilot-instructions.md`).
- This repo is docs-only: no code graph or Key Flows file is generated, and documentation changes need no application build;
  installer consistency and generated-index checks apply. The graph was not updated in this session's End Session (no solution
  registered; run Bootstrap only if one is added).
