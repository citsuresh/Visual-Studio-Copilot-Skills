# Visual Studio Copilot Skills

Personal GitHub Copilot Agent Skills for Visual Studio:

- **Project memory** (`project-memory-management-graph`, and the deprecated `project-memory-management`):
  persistent, low-token project memory across sessions, with an optional Roslyn-based code knowledge
  graph for larger solutions.
- **UI automation, mapping and supervision** (`ui-interaction`, `ui-map`, `vs-debug`,
  `ui-navigation-orchestrator`, `agent-orchestrator`, `vs-chat-history`): drive and read other Windows
  applications, reuse optional local UI route maps, supervise a Copilot chat running in another Visual
  Studio window, and search the local Copilot chat history.
- **Agent-to-agent messaging** (`agent-mailbox`): a two-way file mailbox for any two agents on one machine, with
  progress reports, heartbeats and an overdue check, independent of the UI skills.

- **Optional alerts** (`read-aloud`, `push-notifications`): current-chat speech and generic-only
  phone notifications, enabled independently and delivered only when the handoff is ready.

## Start here on a new machine

No installed skill is needed to start: give Copilot the repository URL **and ask it to read this
README's setup instructions**. A URL alone does not guarantee that an assistant will load or follow
this workflow. Use this first prompt:

> Read the README at https://github.com/citsuresh/Visual-Studio-Copilot-Skills and follow its
> new-machine setup instructions. I have no skills or toolkits installed. Use the default
> per-user locations, explain what needs cloning/building/installing, and ask my permission
> before changing anything. After approval, verify setup and tell me when to open a new chat.

For Copilot handling that request (even without `install-skills` loaded):

1. Read this README; check Git and .NET SDK 8 or later. If a prerequisite is missing, identify it,
   give its official setup page ([Git](https://git-scm.com/download/win),
   [.NET SDK](https://dotnet.microsoft.com/download)) and explain what to rerun afterwards.
   Do not install prerequisites without permission.
2. Resolve the current user's profile. Default source is
   `%USERPROFILE%\.copilot\toolkits\Visual-Studio-Copilot-Skills`, from the URL above. Reuse a
   verified existing source record/checkout; never copy another machine's record, move a repo
   or overwrite a conflicting destination. See [Installing](#installing) for the complete layout.
3. Explain the source clone, skill copy into `%USERPROFILE%\.copilot\skills\`, and the existing
   installer's clone/update/build of GraphTools, AgentDebugToolkit and VsChatHistoryToolkit under
   `%USERPROFILE%\.copilot\toolkits\`. Ask **"Install these components now?"** before changing
   anything. A decline gets applicable manual commands and an explanation of unavailable features.
4. After approval, clone only if needed. From the verified checkout, run `Install-Skills.ps1 -Check -Remote`
   and show its results, then `Install-Skills.ps1 -Remote -Force` within the approved setup scope.
   The installer already knows the toolkit URLs/build scripts; do not duplicate that logic or prune
   files without separate permission. Stop and give actionable guidance on clone/setup failures.
5. Run `Install-Skills.ps1 -Check` again. Report its `RESULT:` and every toolkit that is not
   `UpToDate`; do not claim dependent features are ready after a partial failure. Start a new chat
   to load the installed skills (restart Visual Studio only if they still do not appear).
   Installation does not enable speech, notifications or optional extensions.

## What's in this repo

| Folder | Purpose |
|---|---|
| `project-memory-management/` | Core skill: maintains `docs/CODE_SUMMARY.md`, `DESIGN_DECISIONS.md`, `PROJECT_STATE.md`, `ROADMAP.md`, and wires them into `.github/copilot-instructions.md`. |
| `project-memory-management-graph/` | Everything the core skill does, plus builds/updates a code knowledge graph via [GraphTools](https://github.com/citsuresh/GraphTools) and copies a visual graph viewer into the project. |
| `ui-interaction/` | Generic Windows UI automation primitives (click, inspect/read, wait/poll, selector fallback) via [AgentDebugToolkit](https://github.com/citsuresh/AgentDebugToolkit)'s `agentdebug-ui.exe`. A pure mechanism skill — never decides whether an action succeeded; that judgment belongs to whichever skill calls it. |
| `ui-map/` | Optional local SQLite knowledge layer for app-specific UI states and verified transitions. Plans against exact context and observed outcomes, records successful learning only after live verification, and exports/imports per-app maps with imported routes requiring local verification. Does not execute UI actions; can be used with or without `ui-interaction`. |
| `vs-debug/` | Drives the Visual Studio debugger (attach, breakpoints, step, read call stack) via AgentDebugToolkit's debugger bridge. Independently useful; can call `ui-interaction` to trigger UI actions while attached. |
| `ui-navigation-orchestrator/` | Experimental, still-maturing orchestration layer that composes `ui-interaction` + `vs-debug` to navigate a target app's UI, maintaining a lightweight per-target-app navigation-tree cache. Replaces the retired `ui-debug-map` skill. |
| `agent-orchestrator/` | Drives and supervises a Copilot chat agent running in a *different* Visual Studio window via AgentDebugToolkit's UIA CLI — attach, assign tasks, poll state, detect/answer prompts, run the Decomposition → implement → Audit → review → approve → commit loop. Ships helper scripts in `scripts/`: `Send-CopilotPrompt`, two chat watchers (`Watch-CopilotChatV2`, the light default, and `Watch-CopilotChatV1`, the full-tree one), `Select-ChoicePromptOption`, `Read-CopilotReply`, `Invoke-CopilotReview` and others, with manual test cases in `scripts/tests/`. |
| `agent-mailbox/` | A two-way file mailbox for any two agents on the same machine and account: a folder per direction, message kinds (instruction, question, answer, status, blocker, result, heartbeat, stop), receipt acks, fixed listening deadlines, an open-task and overdue check, and no message text in the log. Hardware approvals stay the person's. Independent of the UI skills. |
| `vs-chat-history/` | Searches and reads local Visual Studio Copilot Chat history through the `chathistory` CLI of [VsChatHistoryToolkit](https://github.com/citsuresh/VsChatHistoryToolkit): word search, session lists and filters, capped excerpts and counts. Ships `scripts/Invoke-IdleChatRename.ps1` for independently deferred current-chat renaming after verified idle; other verified idle chats use direct native UI through `ui-interaction`. Optimized self-rename/restore passed; the latest other-chat test restored its title/context but did not fully verify return to the caller. CLI rename/undo retain separate activity, force, restart and undo-log safeguards. CLI search and reading cover `session-store.db` and chats found only in `session-state` folders (toolkit `VERSION` 3); usage, statistics, files and CLI rename cover the database only; chat text is sensitive. |
| `read-aloud/` | Optional current-chat speech: "enable tts" / "start tts" speaks short summaries with the Windows default voice; "disable tts" / "stop tts" stops it. Independent auto tts (`enable auto tts` / `start auto tts`; off: `disable auto tts` / `stop auto tts`) speaks only when the host Visual Studio is inactive; plain tts wins if both are on. Finish preparation, send any qualifying enabled push, then speak and immediately show the ready question/reply. Works without Bootstrap. Ships `scripts/Speak-Text.ps1`, `scripts/Speak-IfAway.ps1`, `scripts/Test-HostVsActive.ps1`, `scripts/Test-MeetingActive.ps1` (stays silent, or quieter with `"meeting":"duck"`, while a non-excluded app holds the microphone) and `scripts/AudioDucker.cs`; optional audio ducking uses `%USERPROFILE%\.copilot\tts-settings.json` (`{"duck":true,"duckPercent":25}`), compiled in memory with no build step. Unversioned and not in `skills-index.json`. |
| `install-skills/` | v1 discovers recorded source checkouts or the official per-user default, explains missing components and asks permission before cloning/updating/building/installing. Reuses `Install-Skills.ps1 -Check -Remote`, then approved `-Remote -Force`; `-Prune` requires separate approval. Installed by the same installer as other skills. |
| `push-notifications/` | Optional Pushbullet alerts: "start push notifications" / "enable push notifications" turn on current-chat Completed/Question/Blocker alerts; "stop push notifications" / "disable push notifications" turn them off. Stable titles support MacroDroid; bodies contain only an approved repository name and fixed generic text. Missing credentials leave pushes off with setup guidance and require a fresh enable/start command afterward. |
| `vs-copilot-chat-voice/` | Companion policy for [VS Copilot Chat Voice](https://github.com/citsuresh/VsCopilotChatVoice): explicit one-shot prototype reading with prepared Concise/Detailed content and verified VS ownership. Automatic reply/progress delivery requires an unavailable production bridge and authoritative Speaker state. Skill installation does not activate speech or install the application. |
| `live-chat/` | Optional local spoken conversation with transcript cards, speech, word highlight, barge-in and owned shutdown. Conversation files stay under the working repo's `.live-chat\<chat id>\`; only the active pointer is machine-wide. Optional public UIA monitoring mirrors the current response number beside an existing Usage Meter thunderbolt, hides unavailable readings, and needs no new VSIX or installation. Audio needs Python, tkinter, `sounddevice` and the existing local Nemotron worker/model. A spoken instruction is never approval for risky actions. |
| `Install-Skills.ps1` | Copies all skills into your personal Copilot skills folder. Auto-discovers any skill folder in this repo (containing a `SKILL.md`), so new skills added later need no script changes. Also records this clone's path in `%USERPROFILE%\.copilot\skills-source.json` and clones, updates and builds the companion toolkits under `%USERPROFILE%\.copilot\toolkits\` (see "Toolkits" below). |
| `skills-index.json` | Generated, about 2 KB: each versioned skill's current `version` and a one-line `whatsNew` (taken from its changelog). The skills' first-use update check reads this instead of the whole `SKILL.md` (up to 113 KB). Never edit it by hand. Includes `install-skills` v1; unversioned skills such as `read-aloud` are omitted. |
| `scripts/Update-SkillsIndex.ps1` | Regenerates `skills-index.json` from the `SKILL.md` files (no AI, no commit message). `-Check` only compares and exits 1 if the index is out of date; `-Stage` also runs `git add`. `Install-Skills.ps1 -Check` prints the result as an `INDEX:` line. |
| `.githooks/` | `pre-commit` regenerates and stages `skills-index.json` whenever a `SKILL.md` is committed. `pre-push` warns (never blocks) if a `SKILL.md` in the pushed commits changed but its `CURRENT_SKILL_VERSION` did not, judged over the whole push so several commits before the final bump are fine. Enable once per clone: `git config core.hooksPath .githooks`. |
| `tests/` | Manual test cases for `Install-Skills.ps1`. Test cases for the other scripts sit next to them, in each skill's `scripts/tests/` folder. |

Live-chat v6 optionally mirrors **Current usage** beneath the title bar: the number
beside an existing Usage Meter thunderbolt, not its overall Session cost. This is public UIA
monitoring with no new VSIX, tray, history or account-service integration. Missing, hidden,
ambiguous controls or lost ownership hide the row; temporary probe failures retain a dimmed
last value with its age. Fresh unchanged readings stay visible indefinitely. Audio and
conversation remain usable without Meter. A cached owned helper reads off Tk's thread;
new response identities reset animation, and confirmed increases respect Windows preferences.
Closing stops only the owned probe.
The number follows the displayed chat in the pinned VS; UIA does not independently verify its
chat GUID. It is not a live-period or per-spoken-card charge. The prior bridge prototype is not
used. Manual numeric matching, updates, disappearance/recovery and window behavior remain tests
to perform after source application; no installation or automatic VS restart is needed.

The v4 same-turn conversation loop and owned shutdown safeguards remain: speak results, then
wait again; closing blocks new speech and reconciles ownership. Instructions cannot force the
host to retain an agent turn, and microphone capture is not agent availability. Offline setup,
shutdown, cancellation and usage tests use disposable fixtures, never live microphone or audio.
No installed skills or VS extensions are updated by these source changes.

Each of the two project-memory skills has three workflows: **Bootstrap** (start of session /
first-time setup), **End Session** (cheap end-of-session snapshot), and **Initialize** (one-time
setup that wires the skill into a project's own short trigger prompts). The UI automation and
supervision skills have no such workflows: they are used when a task needs them (see "Which skill
to use" below), and their helper scripts and test cases live in each skill's `scripts/` folder.

Agent-orchestrator v31 adds opt-in `Send-CopilotPrompt.ps1 -Steer` for an already-busy chat,
with exact input read-back and no Stop/Send fallback. Existing drafts remain protected; refusal
diagnostics report character codes rather than draft text. Run supervising watchers as tracked
async shell commands and retain their `shellId` for completion/recovery. Offline verification:
`& .\scripts\agent\Test-SendCopilotPrompt.ps1` (362 assertions) and
`& .\scripts\agent\Test-WatcherProgress.ps1` (19 virtual-clock scenarios). Live supervisor tests
also verified corrected sibling-layout steering, transcript submission and agent continuation.

Agent-orchestrator v32 corrects the note that the `Ask Copilot` input name appears only while the
input is empty (the name stays with a draft), makes the draft check search for the input once,
reads the own-host process chain from one snapshot, checks for the two chat banners with a targeted
lookup (a failed read now refuses), and adds an opt-in `Send-CopilotPrompt.ps1 -Trace` that returns
per-stage milliseconds without chat text. Ui-interaction v24 adds PowerShell 5.1 and
off-screen-window gotchas. The timings come from one noisy machine, and banner detection was
confirmed live for the working-directory banner only (the trust banner is untested).

Agent-orchestrator v33 makes `Send-CopilotPrompt.ps1` refuse at once with `InputOffScreen` when the
chat input is outside the visible screen (the window moved below it or under the taskbar), instead
of failing after three attempts with a generic foreground error. It does not move the window.

Agent-orchestrator v34 and ui-interaction v25 stop the UI scripts from disturbing a person at the machine: `Send-CopilotPrompt.ps1` and `Select-ChoicePromptOption.ps1` queue behind other agents, wait for a quiet keyboard and mouse (typing, clicks and scrolling count, moving the pointer alone does not; amber cursor dot and a short sound while waiting, a spoken request after 30 s with `-SpeakRequest`), refuse during a presentation, full-screen app, Windows quiet time or a manual pause (`Set-AgentUiPause`), stop if the person starts typing or holds a mouse button, take the foreground only for the input steps, and give the person's window, focused control and pointer back. Offline tests: `& .\scripts\agent\Test-AgentUserActivity.ps1` (81) and `& .\scripts\agent\Test-SelectChoicePromptOption.ps1` (31). Live-tested on one machine for the sender and a card answer (pause, typing, held button, lock, hand-back); not yet for a real presentation or several orchestrators at once.

Agent-orchestrator v35 makes `Send-CopilotPrompt.ps1` about 2.7 s faster per send (median 9.9 s to 7.2 s without the quiet wait, measured on one machine): it checks for the chat input in-process, skips the early draft check for a plain send, and does not clear an input that was just verified empty. A target window on another virtual desktop now gets its own message instead of "no longer exists".

Agent-orchestrator v36 and ui-interaction v26 make `Send-CopilotPrompt.ps1` about 1.5 s faster again (median 7.9 s to 6.4 s without the quiet wait, one machine): the shared native helpers are compiled once and cached as a small DLL, the foreground change polls instead of always sleeping 300 ms, and the own-host check reads the process chain in-process instead of through WMI. No guard changed.

Agent-orchestrator v37 makes `Send-CopilotPrompt.ps1` about 2.2 s faster again (median 6.0 s to 3.8 s without the quiet wait, one machine): one window search finds the input and the banners, the found input is reused while it still looks identical, and a plain send invokes the Send button in-process. The read-back, draft refusal and banner check still run.

Agent-orchestrator v38 and ui-interaction v27 make `Send-CopilotPrompt.ps1` about 2 s faster again (median 5.8 s to 3.4 s, 3.7 s to 2.6 s without the quiet wait, one machine) and stop it clicking the chat input to paste: the prompt is pasted at the keyboard focus of the input it already holds, the own-host check no longer lists windows, and the red-dot lead is 250 ms. The old click-and-paste path remains as the fallback.

Agent-orchestrator v39 adds `Send-AgentMessage.ps1`: a message goes by mailbox when the worker chat is listening (a live test: sent in under 1 s, nothing typed or clicked, the worker acting about 5 s later against about 10 s by UI send), else by `Send-CopilotPrompt.ps1`, else by its `-Conservative` path. Mailbox mode is opt-in per worker (`-Bootstrap` starts it, `-StopListening` ends it); a mailbox cannot wake an idle chat.

Agent-orchestrator v40 logs mailbox traffic for troubleshooting (`Get-AgentMailboxLog.ps1`): route, timings and reasons for both sides, with message length and a short hash instead of text by default, 512 KB rotation and 30-day cleanup.

Agent-orchestrator v50 sends and reads through the two-way `agent-mailbox` skill (orchestrator and agent as the two parties) instead of its own one-way mailbox, keeps the UI sender as the fallback, and `-WaitReply` now returns the agent's result, question or blocker from the mailbox. `Get-AgentMailSummary.ps1` replaces the old log viewer.

## Prerequisites

- Visual Studio 2026, **Professional or Enterprise** (Agent Skills is not available in the free
  Community edition), version 18.5 or later.
- **git** and the **.NET SDK 8 or later**: `Install-Skills.ps1` uses them to clone and build the
  companion toolkits below. Without the SDK a toolkit that needs a build is reported as `NoDotnetSdk`
  and left alone; the skills themselves still install.
- For `project-memory-management-graph` specifically: [GraphTools](https://github.com/citsuresh/GraphTools).
  `Install-Skills.ps1` clones and builds it at `%USERPROFILE%\.copilot\toolkits\GraphTools`, and the
  skill calls `tools\Invoke-GraphTools.ps1` there. Nothing needs editing in the `SKILL.md`. If GraphTools
  is missing or not built, the skill's Step 0 toolkit check says so and offers to run the installer.
- For `ui-interaction`, `vs-debug`, `ui-navigation-orchestrator`, and `agent-orchestrator`:
  [AgentDebugToolkit](https://github.com/citsuresh/AgentDebugToolkit) (`agentdebug-ui.exe` and, for
  `vs-debug`, the debugger-bridge CLI), cloned and built by the installer at
  `%USERPROFILE%\.copilot\toolkits\AgentDebugToolkit`. `ui-interaction`, `vs-debug` and
  `agent-orchestrator` check it in Step 0; `ui-navigation-orchestrator` relies on the checks of the
  first two.
- For `vs-chat-history`: [VsChatHistoryToolkit](https://github.com/citsuresh/VsChatHistoryToolkit)
  (`chathistory.exe`), at `%USERPROFILE%\.copilot\toolkits\VsChatHistoryToolkit`, checked in the skill's Step 0.
- For `vs-copilot-chat-voice`: a separately supplied compatible Windows x64/net48 prototype
  reader and freshly verified owning VS HWND for an explicitly requested one-shot read.
  No production toolkit/discovery or persistent Speaker-state bridge is shipped. VoiceType
  is optional, separate microphone software with no verified CLI/API; it is not required for
  reading. No automatic mode is enabled by installing the skill or VSIX.

## Installing

Skills must live in your personal Copilot skills folder
(`%USERPROFILE%\.copilot\skills\<skill-name>\SKILL.md`) to apply automatically across every
project on your machine — use the installer or copy them manually; cloning alone installs nothing.
The default per-user layout is:

```text
%USERPROFILE%\.copilot\
  skills\
  toolkits\
    Visual-Studio-Copilot-Skills\
    GraphTools\
    AgentDebugToolkit\
    VsChatHistoryToolkit\
  skills-source.json
```

A valid existing source checkout is reused wherever it lives; it is never silently moved. The
machine-local source record is not portable configuration: do not copy it to another machine.

**Option 0 — ask Copilot (new machine):** use the prompt and self-contained workflow under
[Start here on a new machine](#start-here-on-a-new-machine). It does not depend on an installed skill.

The first real installer run records the source checkout and builds the three toolkits (about a
minute, once; requires Git and .NET SDK 8 or later). After that, "install/update my skills" uses the
recorded checkout or the official URL/default destination without asking you to rediscover them.
Copilot asks permission before cloning, pulling, building or installing. Check-only requests never
create a missing checkout. Missing components include expected paths, unavailable functionality,
a setup offer and runnable manual commands if declined; conflicts never overwrite existing work.
The existing installer performs approved setup; no second toolkit cloner is introduced.

**Option 1 — script (clean first setup):** use this only when the destination does not exist:
```powershell
$source = Join-Path $env:USERPROFILE '.copilot\toolkits\Visual-Studio-Copilot-Skills'
git clone 'https://github.com/citsuresh/Visual-Studio-Copilot-Skills.git' $source
if ($LASTEXITCODE -ne 0) { throw 'Skills clone failed; installation was not attempted.' }
& (Join-Path $source 'Install-Skills.ps1')
```
For an existing checkout, run its installer instead; do not clone over it.
Shows exactly what's changed per skill and asks for confirmation before copying anything. Use
`-Force` to skip the prompts once you trust it. Files that were removed from the repo but remain in
an installed skill are listed and left in place; add `-Prune` to delete them (same confirmation).
`-Check` changes nothing: it lists what is new or outdated and ends with a `RESULT:` line
(`UpToDate` or `UpdatesAvailable`). Every run also prints one `TOOLKIT:` line per companion toolkit and
an informational `SOURCE:` line for `skills-source.json`; see "Toolkits" below. `-SkipToolkits` leaves
the toolkits out entirely.

`-Remote` checks GitHub first (`git fetch`) and prints a `REMOTE:` line (`UpToDate`, `Behind N commit(s)`,
`Pulled N commit(s)`, `Diverged`, `Unreachable`, ...) with the commit subjects and the skills they touch.
With `-Check` it only reports. Without `-Check`, if the clone is only behind and has no uncommitted
changes to tracked files, it pulls (`--ff-only`) and then installs; if the pull changed
`Install-Skills.ps1` itself, the new copy runs. `-MaxAgeHours N` skips the fetch when the clone was
fetched less than N hours ago. If GitHub cannot be reached, the `RESULT:` line says
"GitHub not checked".

**Option 2 — manual:**
Copy each folder's contents into the matching path under `%USERPROFILE%\.copilot\skills\`.

## Using a skill in a project

One-time setup per project:
```
Use the project-memory-management skill, run Initialize.
```
(or `project-memory-management-graph`, for the graph-enabled variant)

This creates two tiny local trigger files — `.github/prompts/bootstrap.prompt.md` and
`.github/prompts/end-session.prompt.md` — each just a one-line pointer back to the skill, so
day-to-day you only need short local triggers rather than repeating the full skill name.

Start of a working session:
```
Use the project-memory-management skill, run Bootstrap.
```

End of a working session:
```
Use the project-memory-management skill, run End Session.
```

## Which skill to use

**`project-memory-management-graph` is the recommended default for every project**, regardless
of whether it has a `.sln`/`.slnx`. Since v8 it includes a "docs-only mode" that handles
non-.NET/docs-only repos itself (skipping the graph build, no GraphTools dependency needed in
that case), and it also has versioning/staleness-checking and the Regression Auditor Protocol
that the plain `project-memory-management` skill never had.

`project-memory-management` (no graph) is **deprecated in favor of the graph skill's docs-only
mode** — see the deprecation notice at the top of its own README and SKILL.md. It's kept in this
repo for reference only, not actively maintained, and should not be used for new projects.

As of this writing, no project under this machine's usual repo root (`C:\MyFiles\Git`) has
been verified to still use the plain skill — the two repos its own README lists as "tested on"
(GitContextSwitcher, VoiceType) have both since moved to the graph skill's marker convention.
This is not an absolute guarantee: repos outside that path, or any repo using the plain skill
without leaving a graph-skill trace, can't be ruled out from here.

Switching a project from the plain skill to the graph skill: re-run Initialize with
`project-memory-management-graph` — it detects the existing trigger files and asks before
overwriting, so both files always stay pointed at the same skill rather than drifting apart.

**UI automation skills** (`ui-interaction`, `ui-map`, `vs-debug`, `ui-navigation-orchestrator`,
`agent-orchestrator`) remain separate from Roslyn code graphs. `ui-interaction` and
`vs-debug` are stable, independent mechanism skills; `ui-navigation-orchestrator` composes them
for UI navigation/mapping tasks and replaces the retired `ui-debug-map` skill; `agent-orchestrator`
composes them to drive a Copilot chat session in another VS window. Each has its own
`CURRENT_SKILL_VERSION` and changelog (see each `SKILL.md`).

**Optional UI-map lifecycle:** UI-interaction v32 instructs callers to plan once per applicable
navigation run, verify live states, then save verified transitions and observed outcomes at the
run boundary. Ordinary reads and one-off navigation without a known map or explicit learn/reuse
request skip map work. Existing executor guards remain unchanged; this is instruction-driven,
not an automatic per-click hook or a claim of time savings. Graph-skill v30 adds a conditional
reminder on Bootstrap when `ui-map` is installed. Install the updated skills and rerun Bootstrap
to refresh existing projects' generated instructions.

**Update check at first use:** skills with a Step 0 update check run it once per chat session,
the first time they are used, to check whether a newer version exists: the check runs
`git fetch` on the local clone, compares its own `CURRENT_SKILL_VERSION` with its entry in the
clone's and the GitHub upstream's `skills-index.json` (a 2 KB read; it falls back to reading just the
version line of `SKILL.md` if there is no index), and, if one is newer, tells you what's new and asks
whether to run `Install-Skills.ps1 -Remote -Force`. It never updates without asking, and it is not
periodic. `install-skills` checks GitHub on request; `read-aloud`, `push-notifications` and
`vs-copilot-chat-voice` have no Step 0 version check. The memory skills also keep their separate
per-project marker check. Skills that use a
toolkit run a second, read-only check in the same step (`Install-Skills.ps1 -Check -Remote
-MaxAgeHours 6`, filtered to their own `TOOLKIT:` line), also when the skill version matches: a missing,
unbuilt or outdated toolkit is reported and the skill asks before running the installer.

## Phone notifications

After installing the skills, say **enable push notifications** or **start push notifications**.
If the credential XML is missing, notifications remain off and Copilot gives brief setup guidance.
The sender and setup helper are installed with the skill; no source checkout is needed.
In your own PowerShell window, run:

```powershell
& "$env:USERPROFILE\.copilot\skills\push-notifications\scripts\Initialize-Pushbullet.ps1"
```

Paste a Pushbullet access token only at the masked prompt, never into chat. The script creates
Windows-user-encrypted `pushbullet-token.xml` beside the installed scripts. The real XML stays
outside Git; the installer never copies that filename from source or removes it during pruning.
Custom credential filenames should stay outside the installed skill tree. Existing v2 XML under
`%USERPROFILE%\.copilot\` is not moved or reused automatically; migration needs explicit approval.
Each new machine/user must create its own XML. After setup, issue the enable/start command again;
creating the file does not enable notifications automatically.
The original `scripts\agent` entry points remain compatible forwarders for manual repo use and
explicitly default to the installed credential location, not the source checkout.

Titles stay `Copilot - Completed`, `Copilot - Question` and `Copilot - Blocker` for MacroDroid.
Bodies contain an approved non-sensitive repository label and fixed generic status text, not code,
logs, chat excerpts or secrets. Pushbullet may put all three in one Android category. Phone-side
automation is user-configured; incoming phone replies are not connected to Copilot.

Finish preparation first, then send the qualifying push, perform active TTS, and immediately show
the question/final reply. Push and TTS remain independent opt-in modes. Stop pushes with
**disable push notifications** or **stop push notifications**.

Server acceptance is not phone delivery. The optional receipt check asks the user about one
authorized alert without resending or enabling pushes. A speech error likewise means the user
was not notified by audio; intentional `Silent (Active)` is not an error. Check the default voice,
audio output device and remote-session audio routing before requesting a fresh speech retest.

## Long-running tests and recovery

The [agent-orchestrator guidance](agent-orchestrator/SKILL.md#long-running-commands-test-progress-and-hardware-cleanup)
covers tracked async commands over about two minutes, live run-correlated logs when console output
is buffered, step/parameter-iteration reporting, and reusable hardware cleanup with verified final
state. These are instructions, not new runner or cleanup implementations; hardware actions still
need authorization. [Framework improvement candidates](docs/framework-improvements.md) record
reported patterns only, without claiming local confirmation or implementing framework changes.

## Toolkits

Several skills call three companion command-line tools. Each is a public git repo; the installer
clones it under `%USERPROFILE%\.copilot\toolkits\<Name>` and builds it there with the repo's own
`scripts\agent\Build-Toolkit.ps1`. Nothing binary is shipped: every machine builds its own copy.

| Toolkit | Used by | Entry point after the build |
|---|---|---|
| [GraphTools](https://github.com/citsuresh/GraphTools) | `project-memory-management-graph` | `tools\Invoke-GraphTools.ps1` |
| [AgentDebugToolkit](https://github.com/citsuresh/AgentDebugToolkit) | `ui-interaction`, `vs-debug`, `agent-orchestrator`, `ui-navigation-orchestrator` | `src\AgentDebugToolkit.UiAutomation.Cli\bin\Debug\net8.0-windows\agentdebug-ui.exe` and `src\AgentDebugToolkit.Debugger.VisualStudio\bin\Debug\net8.0-windows\agentdebug-vs.exe` |
| [VsChatHistoryToolkit](https://github.com/citsuresh/VsChatHistoryToolkit) | `vs-chat-history` | `src\VsChatHistoryToolkit.Cli\bin\Debug\net8.0\chathistory.exe` |

Each toolkit repo has an integer `VERSION` file and a `scripts\agent\Build-Toolkit.ps1`. A successful
build writes the built commit to `.built-version` (git-ignored). The installer prints one line per
toolkit, `TOOLKIT: <Name> <Status> (...)`:

Updated AgentDebugToolkit build markers additionally expose exact managed executable paths in
`tools.ui.executablePath`, `tools.vs.executablePath`, `tools.console.executablePath` and
`tools.server.executablePath`. Prefer these over guessing project names; legacy markers have
no `tools` map. Confirm the selected file exists and run its own `info` to verify identity and
capabilities. The marker is discovery metadata, not proof of provider support or package trust;
an explicitly selected portable package remains a separate installation.

| Status | Meaning | What the installer does |
|---|---|---|
| `UpToDate` | Cloned, built from the current commit, nothing newer upstream | nothing |
| `NotInstalled` | No folder yet | clones it, then builds |
| `NeedsBuild` | The built commit differs from the checked-out one | builds |
| `Behind` | `-Remote` only: upstream has newer commits | fast-forwards, then builds |
| `Diverged` | Local commits that upstream does not have | nothing; reported |
| `NotAClone` | The folder exists but is not a git clone | nothing; reported |
| `NoDotnetSdk` | A build is needed but no .NET SDK is installed | nothing; reported |
| `CloneFailed`, `PullFailed`, `NoBuildScript`, `BuildFailed` | A step of a real run failed | reported; exit code 1 |

`-Check` never changes anything; any status except `UpToDate` is added to the `RESULT:` line. A
fast-forward never overwrites uncommitted changes to tracked files. Without `-Force` the installer asks
before cloning or building. `-ToolkitBaseUrl` changes where the repos come from (default
`https://github.com/citsuresh`; a folder path or a fork also works).

Project Bootstrap now stores literal per-user GraphTools references instead of the author's
absolute path, and verifies the wrapper on the machine executing it. Rerun Bootstrap after updating
the graph skill to refresh existing project instructions; installing a skill alone does not rewrite
those files. Missing tools lead to permission-gated setup guidance and an explicit fallback.

To work on a toolkit, use a separate developer clone wherever you choose, not the
folder under `.copilot\toolkits`, which belongs to the installer. A toolkit change reaches other
machines when it is pushed; bump the toolkit's `VERSION` so the change is visible in its history. The
locally built, unsigned executables may be flagged by antivirus software on some machines; this has not
been verified.

## Offline validation

During routine work, use `powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Check-Repo.ps1 -RunRoutineTests`.
It keeps product/safety regression suites and reports two skipped infrastructure suites:
`Test-CheckRepo.ps1` and `Test-SkillUnbumpedWarning.ps1`, which rebuild disposable git repositories.
Run those suites when checker/index/hook infrastructure changes. Before a commit, use the existing
`-RunTests` switch instead for the full offline check; it takes precedence if both switches are supplied.
No tests are deleted. Both modes exclude live UI-map navigation, which still requires explicit
hands-off approval; the Python UI-map suite is run separately for UI-map changes.

## Design notes

- **Scope-restricted**: both skills are explicit that they never create a new repository and
  never touch files outside the current project folder or the skill's own folder.
- **Path resolution**: all file operations resolve the true repository root via
  `git rev-parse --show-toplevel` (falling back to the top-level `.sln`/`.slnx`'s folder) rather
  than assuming the currently active project's folder — this matters for solutions with a
  nested layout (e.g. `RepoRoot/RepoRoot/*.csproj`).
- **Merge-safe**: re-running Bootstrap never blindly overwrites existing content — it only adds
  what's missing (e.g. required Project Guidelines bullets) and leaves any other existing
  content in a section untouched.
- **Frontmatter `description` kept under 1024 characters** — Copilot silently disables a skill
  that exceeds this (shown as a red error icon in the Skills panel), so this is a hard ceiling
  to watch when editing either skill's description.

## Updating a skill

Edit the `SKILL.md` (or `graph-viewer.html`) directly in this repo, commit, then re-run
`Install-Skills.ps1` to push the update into your personal skills folder — the script only
copies files that actually changed (compared by hash), so this is safe to re-run at any time.

When a change affects behaviour, bump `CURRENT_SKILL_VERSION` and add a changelog entry whose first
sentence says what's new: that sentence becomes the index's `whatsNew`. With the hooks enabled
(`git config core.hooksPath .githooks`, once per clone) the index is regenerated on commit and a
missing bump is warned about on push. Without the hooks, run `scripts\Update-SkillsIndex.ps1` before
committing; `Install-Skills.ps1 -Check` reports `INDEX: OutOfDate` if you forget. Edits made on
github.com bypass the hooks, so run the script afterwards.
