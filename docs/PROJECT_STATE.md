# Project State

This file is overwritten (not appended) at the end of each working session. Earlier snapshots are in git history.

## Current focus

2026-12-28: Applied the approved live-chat v10 skill update for recognized-speech inactivity timeout and explicit terminal reporting; regenerated `skills-index.json` and verified it UpToDate. The one-hour idle timeout is the default; total runtime is uncapped unless `-MaxSeconds` is set. Focused setup (11), waiter/cancellation (19) and shutdown (10) tests pass. Then installed (hashes matched), committed and pushed as bd2bbb5. Live test passed: idle stops at 90 and 30 seconds, spoken notice heard, red "Idle timeout" dot and reason card seen. Real microphone echo, stall recovery and live worker/listener failures remain untested. Next: stale-session recovery and the small live-test fixes in ROADMAP.

2026-12-26: vs-chat-history v17 with VsChatHistoryToolkit `VERSION` 4 adds usage, statistics and files for chats that exist only in `session-state` folders and keeps longer `events` lists. Toolkit tests pass and figures matched an independent count of the logs. Not committed; push the toolkit before the skill. Rename for folder-only chats is not built.

2026-12-26 (earlier): Applied the Track 2C instruction patch: ui-interaction v33 and ui-navigation-orchestrator v9 clarify the guarded input/finally lifecycle, separate focus/pointer verification and kind-only indicator ownership. No runtime helpers or live-chat scripts changed. One live run of the lifecycle with the repo helpers against an owned test window passed: quiet wait, typed-text read-back, focus and pointer restored, owned green session stopped. Fresh-chat adherence to the new instructions is not tested. Not committed, pushed or installed. Idle timeout remains separate and open.

2026-12-26 (earlier): live-chat v9 fixes replies staying silent after the pill's speaker button was used (Windows remembers the PowerShell app mute). Verified live with the draft; the user approved apply, install, commit and push. Live pickup ordering and cancellation also passed with v8. v9 also includes a rule to stay responsive during long work, a fix for the window jumping to the bottom while scrolled up, and minimize keeping the top-left corner. The user confirmed minimize, scrolling, mute then unmute, and closing with X during speech on the installed v9 (no leftover pill, listener or acknowledger). A merged line during the minimize edit had stopped the window refreshing; it was fixed and now has a startup test.

2026-12-26 (earlier): Applied the approved corrected live-chat v8 pickup/diagnostic patch; applied source matched the reviewed patch. Draft/probe artifacts were removed and pre-existing generated instructions preserved. Installed copies remain unchanged; the user approved commit and push, not installation.
- Diagnostic captures exceeding the limit are omitted, not truncated before reply redaction. The speaker owns capture streams; termination waits are bounded and the speech mutex is released even on cleanup errors.
- The original patched shutdown test timed out intermittently. Later runs exposed a twenty-second-startup/teardown distinction: the old fixture could fail its ten-second readiness check before tracking the owned speaker, then wait indefinitely during cleanup. The revised fixture tracks identity-checked children before refusing readiness, signals closure and bounds cleanup. This is not proof of every original timeout's cause.
- Verification: draft passed 8 diagnostic/cleanup assertions, two complete 10-test shutdown runs, 4 pickup tests, 15 cancellation assertions and 6 setup tests. Applied source passed the 8 diagnostic assertions and all 10 shutdown tests again; full offline pre-commit runner passes all 23 suites with 0 FAIL and 2 existing WARN. Manual speech/window behavior remains untested; no real audio or installation was performed.
- The previous portability/roadmap commits were pushed through 9a07737; older status notes below are historical. Pre-existing generated instructions remain excluded and untouched.

2026-12-24: Portability changes are committed locally as 6effba0: install-skills v1, a bundled source resolver, graph-skill v31, new-machine README instructions and matching docs/index/tests. Installation and push are not approved; installed skills remain unchanged.
- Added the requested near-term skill audit/controlled-compaction plan to ROADMAP: read-only inventory, approved one-skill batches, preserved safety invariants, temporary-copy diff review, focused/full validation and separately approved release actions. No audit, compaction or installation has been performed.
- New source defaults to `%USERPROFILE%\.copilot\toolkits\Visual-Studio-Copilot-Skills`; valid recorded developer clones/forks are reused, never silently moved. Missing/stale discovery is read-only, conflicts are explicit, and `-Clone` requires prior setup permission.
- Missing components include expected locations, unavailable functionality, explained setup actions and a permission question. Declines get manual commands/fallbacks. The existing installer still owns all toolkit clone/update/build and skill-copy work; readiness is verified before resuming a dependent task.
- Graph Bootstrap verifies the current user's wrapper but writes portable profile expressions. Existing project snapshots need Bootstrap again. The separate portable-only current-repo instruction correction is not applied/committed: the standing exclusion for generated instructions remains in force, and pre-existing edits/v30 marker are preserved. No Bootstrap was run.
- Verification: 29 focused portability assertions pass with the documented default invocation; full offline pre-commit runner passes all 22 suites, 0 FAIL and 2 existing WARN. Index, parser, links, script rows and personal-data checks pass. No GitHub cloning, live UI actions, real toolkit build or fresh-chat setup validation occurred; installation and push need separate permission.
- Remote fetch failed because github.com:443 could not be reached, so the latest remote state is unverified. Local commits 8990b20 (validation/docs) and f7fc360 (roadmap) are not pushed; this approved portability commit is local only. The prototype stays in its two local stashes; generated instructions remain excluded unless the user explicitly approves a narrow portability exception.

Live-chat v6 is committed and pushed as f52655e, together with shutdown commit 56709b5.
- Extended existing Watch-UiaSessionCost with optional Events mode; native C# callbacks log only numeric Name values and Text/structure event kinds, with owned-handler removal in finally. Default polling behavior is preserved. Its focused offline test passes.
- Live read-only probe of the pinned VS: subscription succeeded, numeric element has no Text pattern, value stayed 25.8 for 30 seconds, zero changes/events. This is inconclusive for Name-event reliability; polling remains unchanged. No live chat was started.
- Applied the approved eight-file unified patch; all applied files matched reviewed draft SHA256 hashes exactly. Source now retains the last verified value/timestamp on temporary timeout/helper/UIA failures, dims it with last-seen age and clears it on missing/ambiguous/hidden controls or changed owner/scope. Manual stale-display verification remains pending.
- Applied-source verification: 26 reader tests, 28 usage tests, 31 selection assertions and the event filtering test pass. Full pre-commit runner: 21 suites pass, 0 FAIL and 2 existing WARN. Reader tests still emit existing unclosed-stream ResourceWarnings. Regenerated index is UpToDate; related changes remain together in v6. Temporary draft/review files cleaned up after application.
- The unused VSIX prototype is preserved only in two local stashes: source 5f53110 and build artifacts 4c6f6f7. No prototype files remain in the working tree. Roadmap plans and generated instructions are excluded from the new commit; no further push, installation or live-chat restart is approved.
- The user confirmed the blue centered Current usage row and smooth updates in the December 23 source preview. UIA follows the displayed chat, not a verified chat GUID. Manual last-seen disappearance/recovery remains pending.
- Remaining enhancements: UI cursor instructions, always-on-top, user-speech idle timeout, copying and dynamic mute menus. Runtime scripts cannot guarantee agent-turn continuity.

2026-12-21: Separate routine and full offline test selection; prior UI-map wiring was committed/pushed as 027593c, with installation and Bootstrap verified.
- Added `Check-Repo.ps1 -RunRoutineTests`: 17 product/safety suites passed; Test-CheckRepo and Test-SkillUnbumpedWarning are reported as skipped, not deleted. Existing `-RunTests` retains the full 19-suite pre-commit check. Run special suites when checker/index/hooks change; both modes exclude live navigation.
- All 28 checker fixture assertions passed, including routine skip reporting, full-mode precedence, special failure propagation and live exclusion. Updated README, script index and design notes. No live actions, skill edits, installation or commit/push in this follow-up.
- Added `ui-map/scripts/ui_map.py`: Python 3.10+ standard-library CLI with per-user SQLite storage, context-guarded weighted route planning, measured transition outcomes and per-app JSON export/import. Imported edges carry no outcome history and remain candidates until verified locally.
- Added `ui-map/SKILL.md` v1. UI-interaction v32 now describes the optional caller plan/verify/save lifecycle; graph-skill v30 propagates a conditional Bootstrap reminder. Neither skill depends on the other; no runtime hook or executor change was added.
- Both applied skill files match the approved drafts by hash; regenerated index is UpToDate, all 8 CLI tests passed again, and the live runner passed a parser check without UI actions. Installed skills/helper match source hashes; installer reports UpToDate. Commit/push require separate confirmation.
- Bootstrap refreshed this project's marker to v30: one exact UI-map reminder, read-aloud last, reusable-script bullet verbatim, Project/Response Guidelines unchanged by hash. Docs-only mode; no graph build or map/UI work. Existing viewer matched source.
- The offline checker excludes Test-UiMapNavigation, which requires manual live approval. Three new fixture regressions cover that exclusion, failure propagation and script-root default invocation. The user approved Command-mode routing for four existing suites; their bodies are unchanged. Full runner: all 19 offline suites passed, 0 FAIL and 2 existing WARN. Only this changed state's mixed line endings were normalized to CRLF.
- The uninstalled v54 agent-orchestrator map hookup was withdrawn because it excluded window discovery and bundled chat-input lookup, the bottleneck to solve.
- Reran all 8 UI-map offline CLI tests: passed in 32.6 s, covering rerouting, exact context matching and transfer requiring local verification.
- The temporary locator prototype passed 472 offline assertions, but four alternating fresh-process pairs saved only 147 ms in cold discovery/banner-refusal, excluding common startup and input actions. No full-send benefit was established; the user requested undo. Deleted the temporary review tree; no sender changes were applied or installed.
- UI-map source review found same-screen routes rejected before the zero-step return, and returned route steps omit context preconditions needed for live rechecking. Its current tests do not cover those gaps; time savings remain unmeasured.
- Live pilot: after a UserActive refusal and explicit hands-off confirmation, learned Help -> About -> main, then replayed all three transitions in a fresh PowerShell process using saved edge IDs 1, 3, 4. Default personal store contains 3 nodes and 3 verified edges; replay did not add nodes/edges. A further fresh planner returned IDs 1, 3 for main -> About and rejected an unsupported version.
- Scope: one machine, English VS Insiders 18.14.12515.351. Corrected the test's assumed About title to the observed Visual Studio 2026, verified Copy version/OK anchors, and added an AboutWindowName parameter. All destinations and focus handback passed; final dialog closed and cursor-session flag absent. Installed helper matches source; production helper unchanged.
- Bootstrap changed only the generated instruction section; Project/Response Guidelines were preserved. Keep `.github/copilot-instructions.md` out of commits. Pre-existing `docs/ROADMAP.md` changes were left untouched.
- Standing rules: never disturb a person typing; test offline first and keep live runs bounded; do not install or commit/push without explicit permission.

## Recently changed

- 2026-12-24: applied reviewed install-skills/graph-skill portability changes, a bundled source resolver and offline fixture suite, version/index updates and the prominent README first-setup workflow. Generated project instructions, installed copies and toolkit checkouts are unchanged.
- 2026-12-24: reviewed validation tooling and matching docs for a separate commit. Restored the skill-table placement in CODE_SUMMARY, removed claims that the stashed bridge is shipped, and refreshed this state. Routine skips and full-mode precedence/failure propagation have focused regression fixtures.
- 2026-12-21: applied and installed the approved UI-interaction v32 and graph-skill v30 drafts, verified installed hashes/UpToDate, and completed docs-only Bootstrap v30 with exact reminder and guideline checks. Updated related docs/index. Fixed live-test exclusion and approved Command-mode routing in the full offline runner; three new fixture regressions and all 19 suites passed. Kept regression tests; removed only temporary proposal artifacts.
- 2026-12-21: added and live-tested Test-UiMapNavigation (Learn and separate-process Reuse), corrected the observed About dialog title, and documented the saved route in the scripts index/state/summary. Reran all 8 offline tests. Production UI-map helper and installed skills unchanged.
- 2026-12-21: removed only the temporary locator review tree; production sender and installed skills unchanged. Updated this state and the design-decision log; UI-map implementation left untouched.
- Pre-existing uncommitted: `.github/copilot-instructions.md` remains excluded from commits (Bootstrap refreshed its generated section); roadmap is committed locally as f7fc360, not pushed.

## Open tasks/bugs

- UI-map: same-screen planning and missing per-step context preconditions need focused fixes/tests before broader use; not changed during this assessment.
- For the next Help/About run, reuse app ID microsoft.visualstudio.insiders.help-about and nodes main/help/about from the default personal store. Rediscover distinct target/host VS PIDs and run Test-UiMapNavigation with Mode Reuse after hands-off approval; do not relearn an already applicable route. This narrow profile rechecks its fixed version/language context, not arbitrary route guards; stop on the first activity refusal.
- UI-map: no timing comparison against ordinary navigation or second-machine validation has occurred. Keep it optional; no catalog command exists, so do not guess other app/node IDs.
- Agent-orchestrator's chat-input discovery remains unchanged. Locator optimization is abandoned, not an active task. Revisit only with a separately authorized full-sender measurement including startup and fallback overhead; do not weaken guards.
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
- Latest `scripts/Check-Repo.ps1 -RunTests`: 21 offline suites pass, 0 FAIL and 2 WARN (unchanged legacy LF files and Install-Skills encoding). Legacy files were not normalized; automatic checker execution is not wired into `.githooks`.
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
