# Design Decisions

Append-only, dated log of non-obvious architectural/design choices. Never delete or rewrite
prior entries — if a decision is reversed, add a new entry referencing the old one instead of
removing it.

## 2026-08-07 — Skills distributed via a per-user copy, not a symlink or package

**Decision:** `Install-Skills.ps1` copies each skill folder's files into
`%USERPROFILE%\.copilot\skills\<skill-name>\`, rather than symlinking or installing via a package
manager.

**Rationale:** Keeps installation simple (plain file copy, no elevated permissions or package
registry needed) and makes it obvious when a locally-installed skill is stale relative to the
repo (the script hashes each file and only copies changed ones, prompting per-skill unless
`-Force` is passed).

**Alternatives considered:** Symlinking the skills folder directly into `.copilot\skills\` was
considered but rejected — Windows symlinks require elevated permissions/developer mode in some
environments, which would complicate first-time setup.

## 2026-08-07 — Each skill is versioned independently via `CURRENT_SKILL_VERSION`

**Decision:** Each skill's `SKILL.md` embeds its own `CURRENT_SKILL_VERSION` constant and a
changelog, and stores the last-synced version as an HTML comment marker in a target project's
`.github/copilot-instructions.md`. A cheap "Workflow 0: Version Check" compares the two on every
invocation.

**Rationale:** Lets a project that was set up under an older version of a skill detect that the
skill's workflows have since changed in a way that would benefit from (or require) re-running
Bootstrap — without the user needing to remember or manually track this per project.

**Alternatives considered:** None recorded (this is the mechanism as originally designed).

## 2026-10-16 — Reusable per-project scripts added to project-memory-management-graph (v15–v22)

**Decision:** The `project-memory-management-graph` skill gained a reusable-scripts feature across
v15–v22 (main branch; commits `0fc850e`, `9384fac`, `e0a31a4`, `90485eb`, `48395a6`, `d838aaa`,
`9b178b8`; none pushed at the time of writing). Scripts live in `scripts/agent/` in each project
and are indexed in `docs/SCRIPTS.md`. Copilot saves a missed script at End Session (Step 5a) and
extends an existing script with a backward-compatible parameter instead of copying it. The index
date is the last run or change date. End Session Step 5b lists scripts not run for more than 60
days and asks the user to keep, archive or delete each; Copilot never deletes a script or index
row on its own.

**Version history:** v16 every varying part of a saved script must be a parameter; v17 a one-line
reason when a qualifying script is not saved; v18 End Session asks before saving when the task
forbids file changes; v19 the file-rule check runs before any save or index change; v20 Bootstrap
checks the Reusable scripts bullet after writing it (instruction only; did not work); v21 that
check is a string comparison Bootstrap runs and quotes; v22 the date rule, Step 5b, and the
file-rule check in both. `9b178b8` aligned the changelog wording with what was actually tested.
Note: the shelved `poc/subagent-planner` branch also uses v15/v16 for different changes, so those
version numbers differ between that branch and main.

**Tested (Keka repo, Copilot):** non-qualifying snippet not saved; qualifying one saved (csproj
script); new switch added to an existing script rather than copied; Bootstrap bullet drifted at
v20 and matched exactly at v21 (checked on disk); a forbidding task left the date unchanged and a
permitted task updated it to today; the unused-script review flagged the test script, archived it
on request to `scripts/agent/archive/` and updated its row; a modifying script asked for
confirmation before running.

**Not tested:** v18 ask-before-save branch for a task that forbids file changes; v19 file-rule
check before an index-line change; v22 whether an archived script is skipped on a later End
Session. The v21 requirement of five-column index rows (after an End Session reported the index
consistent despite a stray row) was not retested.

**Known problems:** the editing tool repeatedly cut index rows short, so index files should be
edited only through scripts that assert exact text. Bootstrap wording drift occurred three times
(v16, v19, v20) before v21's comparison. The version check detects only projects behind the skill,
not ahead of it.

**Project state at the time:** Keka is at v22 with test files removed; its six modified files
(copilot-instructions, PROJECT_STATE and four graph JSONs) are uncommitted and were modified before
testing, and its `docs/PROJECT_STATE.md` still holds test-session notes. Its
`.github/copilot-instructions.md` is LF, not CRLF. The obj/bin default for
`report-csharp-metrics.ps1` was decided yes, but that script was deleted in cleanup, so no artefact
carries the decision.

**Out of scope:** the sub-agent planner is shelved on `poc/subagent-planner`.
`agent-orchestrator/`, `ui-interaction/` and `ui-navigation-orchestrator/` have uncommitted changes
that are not part of this work and were left alone.

## 2026-11-13 — Read-aloud (TTS) rule goes in the regenerated memory section; the skill never sets a voice (v25)

**Decision:** Bootstrap Step 7c writes one generic bullet into the regenerated "Persistent Project
Memory" section, pointing at the installed `Speak-Text.ps1` by absolute per-user path (confirmed
with `Test-Path`, like the GraphTools wrapper path; skipped if not installed). The script lives in
`project-memory-management-graph/scripts/`, so `Install-Skills.ps1` ships it unchanged. It takes
only `-Text`, speaks with the Windows default voice through System.Speech, and prints `NoVoice`
(exit 2) when no voice is installed or the default voice cannot speak.

**Rationale:** That section is overwritten every run, so a bullet put there by hand would be lost;
Step 7c rewrites it every run instead. "Project Guidelines" is merge-safe/add-if-missing and would
not be refreshed with the version. The user decided the skill must not set, select or prefer a
voice, which also keeps voice names out of a committed file.

**Alternatives considered:** a first version picked a voice by name (`-Voice`, else Andrew, else
Guy) — rejected by the user. Falling back to another voice when `-Voice` matched nothing — rejected
before that, as it would silently ignore an explicit request. A bullet in "Project Guidelines" —
rejected as above.

**Not tested:** a machine with no installed voice (the path was simulated with a fake synthesizer);
PowerShell 7; whether a later chat obeys "enable tts" in practice.
## 2026-11-13 — A generated skills index makes the update check cheap; warn-only hooks keep it current

**Decision:** The repo root holds skills-index.json (per skill: version and a one-line whatsNew).
scripts/Update-SkillsIndex.ps1 generates it from each SKILL.md: the version from
`CURRENT_SKILL_VERSION` and the first sentence of that version's changelog entry. Each skill's
Step 0 reads its own entry from the clone's copy and from `git show "@{u}:skills-index.json"` (about
2 KB) instead of the whole `SKILL.md` (up to 113 KB), falling back to a filtered read of the version
line. A `pre-commit` hook regenerates and stages the index; a `pre-push` hook warns (never blocks)
when a `SKILL.md` changed in the pushed commits without a version bump, judged over the whole push.
`Install-Skills.ps1 -Check` prints an `INDEX:` line. `install-skills` has no version and is not
indexed. The graph skill's Step 0 text changed without a version bump (wording only, so projects are not
flagged stale); it reaches installed copies via `Install-Skills.ps1`.

**Rationale:** The old check printed the whole file to read one number, and the fetch itself is cheap.
The text comes from the changelog deterministically: no AI (not reproducible), and no commit message
(a pre-commit hook runs before it exists and one commit can touch several skills). No date or SHA in the
index, as they would change on every run and break the "matches" check. The bump warning sits on push,
not commit, so several commits before the final bump stay quiet. It only warns because some edits
(wording) legitimately skip a bump.

**Alternatives considered:** A GitHub Action (check-only or auto-commit): not added yet; it would catch
web-UI edits and skipped hooks, but cannot block a push. Blocking on a missing bump: rejected by the
user (false positives, bypassable). Version-only detection means an upstream change without a bump is
not noticed by the check.

**Not tested:** the new Step 0 in a real chat; hooks on a clone that did not run `git config core.hooksPath .githooks`.

## 2026-11-13 — Toolkits are cloned and built per machine under `.copilot\toolkits`; `skills-source.json` replaces typed paths

**Decision:** The three companion tools (GraphTools, AgentDebugToolkit, VsChatHistoryToolkit) are public
repos. `Install-Skills.ps1` clones each into `%USERPROFILE%\.copilot\toolkits\<Name>`, fast-forwards it with
`-Remote`, and builds it in place with the toolkit's own `scripts\agent\Build-Toolkit.ps1`, which writes the
built commit to `.built-version`. Each toolkit carries an integer `VERSION`. The installer prints a
`TOOLKIT: <Name> <Status>` line per toolkit, and the skills that use one run a read-only
`Install-Skills.ps1 -Check -Remote -MaxAgeHours 6` in Step 0 and ask before running the installer. Every real
installer run also writes `%USERPROFILE%\.copilot\skills-source.json` (`{"schema":1,"skillsRepo":"<path>"}`),
which every skill reads to find the skills clone. The skills' hardcoded `C:\MyFiles\Git\...` paths are gone
(skill versions: vs-debug 9, ui-interaction 20, agent-orchestrator 19, ui-navigation-orchestrator 8,
vs-chat-history 11, project-memory-management 3, graph 26). Toolkit development stays in separate clones
(here `C:\MyFiles\Git`).

**Rationale:** Skills had to work on any machine, not only this one. Building on each machine needs a .NET SDK
and about a minute on first install, but avoids a release/publish step on every toolkit bump and avoids
downloading unsigned executables. A fresh clone beside the skills means the installer can fast-forward and
rebuild without touching anyone's working tree. `skills-source.json` is one per-user file, so no clone path is
typed into any `SKILL.md`. A toolkit counts as outdated when upstream has any newer commit or the built commit
differs from `HEAD`, so a missing `VERSION` bump cannot leave a stale build in place. Failures never overwrite:
uncommitted changes, local commits, and non-clone folders are reported and left alone.

**Alternatives considered:** Publishing built binaries on each toolkit version bump: not chosen (needs a release
pipeline per toolkit, and downloaded unsigned executables). Keeping fixed paths and asking the user to edit each
`SKILL.md`: rejected, not portable and edits are lost on every update. Using the development clone as the
toolkit: rejected, the installer would pull and build inside a working tree. Skills typing the clone path
themselves: replaced by `skills-source.json`. A minimum toolkit version per skill in `skills-index.json`:
skipped for now; any newer upstream commit already counts.

**Consequences:** graph v26 changes the wrapper path that Bootstrap writes into each project's
`copilot-instructions.md`, so bootstrapped projects are flagged stale and should re-run Bootstrap.

**Not tested:** the skills' Step 0 toolkit checks in a real chat; `SOURCE: Differs` and `NotRecorded`; real
Defender or SmartScreen behaviour on the locally built, unsigned executables. A review of the toolkit repos
found no secrets or committed binaries (see `PROJECT_STATE.md`); the three toolkits now carry an MIT LICENSE.

## 2026-11-13 — Read-aloud became its own small skill; ducking is opt-in and compiled in memory

**Decision:** The "enable tts" / "start tts" rules moved out of the graph skill into a new `read-aloud`
skill (about 2.5 KB) that owns `scripts\Speak-Text.ps1` and `scripts\AudioDucker.cs`. Its description names
the trigger phrases, so it works in any project without Bootstrap. Graph v27 turns Step 7c into one pointer
bullet (no path) and leaves `project-memory-management-graph\scripts\Speak-Text.ps1` as a forwarder, so the
absolute path written by v25 and v26 keeps working. Ducking lowers other applications' audio sessions on the
default output device to `duckPercent` (default 25) of their volume while speaking, only when
`%USERPROFILE%\.copilot\tts-settings.json` has `"duck":true`. The helper is C# compiled in memory by
`Add-Type` (no build, no toolkit), only when ducking is on or a leftover state file has to be undone. The
original volumes are written to `tts-duck-state.txt` before lowering, restored in `finally`, and restored by
the next run if a run was killed. A session whose volume no longer equals the value that was set is left
alone. Any ducking failure means speech at normal volume.

**Rationale:** The v25 bullet only existed in bootstrapped projects, so "enable tts" silently failed
elsewhere. Putting the rules in the 113 KB graph skill would have loaded all of it for ten lines of rules and
tied TTS to the graph skill's version and install. Ducking needs the Core Audio session API, which is awkward
from pure PowerShell and simple from C#. Compiled in memory keeps it a script, not a toolkit. The C# is kept to
C# 5 syntax because Windows PowerShell 5.1 compiles with the old compiler.

**Alternatives considered:** TTS rules inside the graph skill (cost and coupling above). A toolkit with a built
executable (a build step and a repo for about 200 lines). Always-on ducking (changes behaviour for everyone).
Lowering the master volume (affects everything, including the speech). A named mutex for two overlapping
speaks: not added; the changed-volume check keeps the worst case harmless.

**Found while testing:** session instance identifiers contain `|`, so the first state-file delimiter broke;
the file now uses tabs.

**Not tested:** `NoVoice` with ducking on (the duck call comes after the voice check, by reading); PowerShell 7;
exclusive-mode audio apps; a real chat triggering the skill from "enable tts".

## 2026-11-18 - Independent generic-only pushes and ready user handoffs

**Decision:** Push notifications are a separate current-chat opt-in skill, independent of both
speech modes. Completed/Question/Blocker titles stay fixed for MacroDroid; bodies contain only
fixed generic text and an explicitly approved non-sensitive repository label. Required work and
question preparation finish before the qualifying push, active TTS and immediate user handoff.
The graph skill's generated pointer delegates timing to read-aloud rather than duplicating it.

**Rationale:** An alert during preparation can summon the user to a nonexistent question.
Pushbullet self-pushes were observed sharing the Android category `Me`, so stable titles support
the user's phone-side rules without claiming separate Android categories. No task details are
sent to the external service.

**Implementation:** Reuse the canonical sender/setup scripts in `scripts/agent/` through the
installer's `skills-source.json`, not duplicate implementations in skill folders. Credential XML
stays outside Git/the installed skill tree, Windows-user encrypted. A setup-helper copy sits
beside it. Missing XML leaves pushes disabled with brief masked-prompt instructions and an
explicit request to issue start/enable again; setup never silently enables notifications.

**Alternatives rejected:** Coupling push enablement to TTS, arbitrary message summaries,
committing even encrypted credentials, and sharing one encrypted XML across machines. Incoming
phone replies require a separate receiver and are not implemented by this one-way sender.

## 2026-11-18 - Bundle notification runtime with the installed skill

**Decision:** Reverse the source-checkout dependency in the preceding entry. The canonical
sender and standalone setup helper now live in `push-notifications/scripts/`, copied by the
existing installer without installer changes. Old `scripts/agent/` entry points forward with
the same named parameters. The credential location and nearby standalone setup copy stay unchanged.

**Rationale:** An installed skill must contain its runtime helpers and work without the source
checkout. Forwarders preserve manual calls without maintaining duplicate implementations.
Offline privacy/setup tests target the bundled setup implementation and exercise the sender
through the compatibility entry point. Installation still requires hash verification and a
separate live dry run; passing mocked transport tests does not establish phone delivery.

## 2026-11-19 - Keep notification credentials beside installed scripts

**Decision:** Reverse v2's preserved credential default: bundled runtime scripts now default to
their own folder, and repo compatibility forwarders explicitly pass that installed location.
The installer excludes the exact case-insensitive filename `pushbullet-token.xml` from both
source copying and orphan/prune handling. It copies only enumerated non-credential files rather
than using a recursive wildcard. Custom credential filenames belong outside the installed tree.

**Rationale:** The user expects credentials near the setup scripts. Without both installer
exclusions, an update could distribute a source credential or prune a locally created one.
Filtering the source list alone would not protect a subsequent wildcard copy. Existing XML is
never silently reused, moved or overwritten; any same-account migration requires separate consent.
The user explicitly requested leaving the new location empty for the enable-command test.

**Verified:** Offline privacy/setup tests and a disposable fake-profile installer test pass.
The latter checks nested script updates, case-insensitive credential exclusion, local credential
hash preservation, ordinary orphan pruning and a final up-to-date check. No real XML is involved.
Separately approved installation has exact source/installed hashes and `RESULT: UpToDate`.
The user's missing-XML start command kept pushes disabled and returned setup guidance, without
legacy fallback. After a separately authorized same-account credential copy and fresh enable
command, the user confirmed receipt of the requested [TEST] notification. That confirms phone
delivery, not normal-title MacroDroid routing for v3.

## 2026-11-19 - Gate skill workflows on the exact executable, not checkout versions

**Decision:** UI v22, debugger v11 and orchestrator v22 check the selected executable's `info`
identity/capability IDs before using new features. Explicit portable packages also report their
manifest verification status; a missing manifest is not a match. Keep CLI identity separate
from the running MCP server's advertised schema. This does not auto-update, restart, or grant
mutation permissions, and unknown/legacy builds use only already-verified legacy behavior.

**Rationale:** An installed source clone can be current while a selected portable binary or
running server is older. A checkout version or installer marker alone cannot establish verb
support. Per-feature checks avoid imposing a single minimum version on unrelated workflows.
Provider support, cooperative budgets and non-atomic observations remain explicit limitations.
Verified UIA selection does not prove a chat app submitted that answer: preserve the existing
click/submit/fresh-echo contract. Bundled watcher/transcript scripts are not retrofitted by docs.

**Verified:** Both installed CLI identities advertise the documented capability IDs at source
commit `68bbd1c`; static VS help confirms aliases, targeting/context options and wait metadata.
The three applied skills hash-match their approved temporary drafts. These doc checks do not
establish real WinForms/x86/hardware coverage; no application or debugger action was performed.
After separate installation approval, all three installed skill hashes match source and the
post-install check reports `RESULT: UpToDate`; toolkit executables were not rebuilt.

## 2026-11-19 - Observability without claiming recovery or overall completion

**Decision:** Reuse AgentDebugToolkit's existing successful-build marker for exact managed tool
paths; do not introduce a competing install manifest or infer identity from checkout status.
Keep RDP session observations distinct from external client state and from a verified fix.
Preserve legacy Git-unavailable builds and their empty marker commit, while requiring the four
reported binary commits to agree. Consistency does not establish a match to unknown checkout
identity; do not turn an unavailable source fact into verified provenance.
V2 progress is opt-in and reuses ordinary probes; it reports operational facts and cleanup
ownership, never device progress or overall task completion. Preserve silent defaults and the
single-watcher/stable-result contract rather than repeated short polls or early-Idle cancellation.

**Speech:** Keep the legacy NoVoice/exit-code contract but report sanitized reason/stage/host
facts, not spoken text or raw exception messages. Non-speaking availability is not an audible
test. Voice choice, default output/settings, and push mode remain unchanged. Preserve both the
failure marker and diagnostics through auto-TTS. User-confirmed audible recovery remains separate.

**Handoffs:** Classify the overall request at every error/final exit: running work is not
Completed; a user-action blocker gets Blocker, an approval gets Question. Fixed generic payloads,
approved labels, deduplication and server-acceptance versus phone-delivery distinctions remain.

**Verification limits:** Mock speech/progress tests, parsing, an invalid-window progress check
and unchanged sender privacy tests pass against external drafts. No restored/minimized/disconnected
RDP reproduction, remote audible recovery, hardware test or agent-compliance improvement is claimed.

## 2026-11-19 - Separate native UI self-renaming from stored-session CLI renaming

**Decision:** In vs-chat-history v12, allow explicitly requested current-chat renaming through
Visual Studio's own session-list UI, composed with ui-interaction. Require an unambiguous VS
instance/session, an approved title, typed-text read-back, saved-title verification and reopening
the same conversation. Preserve drafts and stop on ambiguous identity or interrupted navigation.

**Rationale:** The old absolute self-rename prohibition was more restrictive than the recorded
CLI evidence: the 2026-10-30 active-chat rename/undo/restart test succeeded. That does not verify
the proposed UI route, which avoids direct external metadata writes and lets VS own the change.
Do not silently force a CLI rename if UI verification fails. Keep CLI activity/force safeguards,
restart caveats and undo logs route-specific; UI renames do not produce toolkit undo entries.

**Validation:** The approved draft's metadata, version and whitespace checks passed. Live UI
self-renaming remains unverified until the controlled session-list rename/reopen test completes.

## 2026-11-19 - Defer self-renaming until idle and bundle its runtime

**Decision:** vs-chat-history v13 supersedes v12's direct running-chat procedure. Require an
explicitly approved independent worker and exact final-message/stable-idle gate for this
responding chat; another verified idle chat retains the direct native UI route. Commit once,
verify clipboard/foreground/title/context/cursor state and stop on uncertainty, without a
forced CLI fallback or automatic VS restart. Generation state is not the selected-row label.

**Packaging:** Keep one canonical runtime under `vs-chat-history/scripts/`, copied by the
existing recursive installer. Preserve the root script as a parameter-compatible forwarder;
tests stay repository-only. Do not distribute private live-test controllers, packets or logs.

**Evidence:** Direct self-renaming left the editor open twice; a tracked worker prevented idle.
The independent optimized temporary rename/restore passed all checks. The other-chat recovery
restored its title/context but did not fully verify the caller context; the user accepted that
limitation. This supports a workaround, not a proven VS root cause or universal speed guarantee.

## 2026-11-20 - Separate Chat Voice policy from unavailable production transport

**Decision:** Keep the `vs-copilot-chat-voice` companion source in this skills repository,
separate from the application. Start with explicit prototype one-shot consent and policy;
gate automatic final/progress delivery on a verified bridge and authoritative Speaker state.

**Rationale:** The current reader auto-plays one prepared reply per launch; the initialized
VSIX shell supplies neither a persistent feed nor remembered automatic state. Installation
is not activation, and a prerequisite check is not working voice integration.

**Alternatives:** Do not build an application bridge here, emulate a feed by repeated launches,
reuse generic TTS, invent a toolkit path or persist a second Speaker preference. Reuse existing
installer autodiscovery and index generation; defer helpers until their contracts are verified.

## 2026-11-21 - Sender native argument transport and independent input verification

**Decision:** The sender uses ProcessStartInfo with Windows argument escaping and separately
reads the input through ValuePattern or TextPattern before Send. Unsupported/ambiguous reads fail.

**Rationale:** Windows PowerShell 5.1 native invocation stripped embedded quotes or split quoted
spaces. CLI verification can only compare against the already-corrupted native argument; it does
not establish that the input equals the original PowerShell string.

**Alternatives considered:** Escaping only double quotes in a native splat was rejected because
backslashes adjacent to quotes and trailing backslashes also require Windows argument escaping.
Offline native round trips and mocked read-back were tested; no live chat send was performed.

## 2026-11-21 - Sender refuses its own host Visual Studio by default

**Decision:** The sender compares the target window's process id (from the window list) with the
script's own process id and its parent chain, and refuses a match unless `-AllowOwnHost` is passed.
An unreadable window list or process chain refuses too.

**Rationale:** An agent that targets its own chat would clear or send into the conversation it runs
in. The process chain identifies exactly that host without restricting targets to Exp: other main
or Insiders devenv processes remain valid.

**Alternatives considered:** Allowing only Experimental instances was rejected because main and
Insiders targets are legitimate. A parent chain broken by a detached launch cannot be detected, which
is documented. Mocked checks and a read-only real-window check were run; no live send was performed.

## 2026-11-21 - Reply classification uses structural markers before name patterns

**Decision:** The transcript script tags each message item with a `Kind` derived from AutomationIds
below it (PART_FlowScrollViewer body, toolCallExpander/HeaderSite tool, PART_LikeButton footer).
The reader keeps bodies, drops tool items and headers, and applies the old footer/chrome regexes to
unmarked items. Only when markers are present in the reply region is a short single-line item with at
most two children treated as a file chip. A body viewer inside a tool expander does not make a body.

**Rationale:** Names such as `Worked on 7 tasks` and file chips vary by build and escaped the
name-based pattern. A legitimate one-word reply has one child, so child-count rules alone would drop
it; the body marker must win. Turns can hold several bodies and tool items before the footer.

**Alternatives considered:** Replacing the regex outright was rejected because builds without the
markers would regress. `IsFooter` was left unchanged to keep the transcript's default output stable.
Fake-UI tests and a read-only real-tree check were run; the scrolling reader was not run live.

## 2026-11-21 - V2 treats a plain Allow as a permission only beside a visible Deny

**Decision:** `Watch-CopilotChatV2.ps1` already reported `Allow this time`. It now also reports a
button named exactly `Allow` as a pending permission, but only when that button and a `Deny` button
under the same parent are both enabled and on screen. Any read failure counts as not a prompt. No
Cancel button is ever a permission: `CancelButton` still means busy only, and a pending approval that
keeps the stop button visible is reported Pending because Pending is decided before Busy.

**Rationale:** Some builds label the approval button `Allow`, so the watcher waited out its timeout. A
bare name match would also catch historical approvals and unrelated dialogs, so the Deny sibling and
the on-screen check keep the match tied to a live prompt. This mirrors the sibling rule in V1.

**Alternatives considered:** Matching any Allow name was rejected as too loose. Treating Cancel as a
permission signal was rejected because it is also the normal streaming state. Offline mock tests were
run; no live approval prompt was available, so the exact structure is assumed from V1's rules.

## 2026-11-25 - Do not ship the cached UI sender or the folder mailbox; measure and trim the shipped sender

**Decision:** Do not add the agent-comm feedback bundle's cached UI sender (`Send-ChatMessageFast.ps1`)
or its folder-mailbox scripts to any skill. Keep `Send-CopilotPrompt.ps1` as the sender. It gains an
opt-in `-Trace` switch that returns per-stage milliseconds with no chat or draft text. Speed-ups for it
are candidates to be checked live one at a time, not decisions. The bundle files stay outside the repo
(they hold machine-specific handles and paths).

**Evidence (one machine, one remote session, Windows PowerShell 5.1, five timed runs each, Send-CopilotPrompt
vs cached sender, median sender time):** 12.5 s vs 4.0 s. The cached sender passed its validation with a
draft present and deleted it (`^a{DEL}`), delivered `Path C:\temp\"x" end` as `Path C:\temp\x"` while
reporting submitted, and has no banner check, own-host refusal or read-back (stray characters were seen
in earlier messages sent with it). `Send-CopilotPrompt.ps1` refused the draft and delivered the text
exactly. A six-run trace of the shipped sender (median ms): banner 2820, paste 1435, foreground 1277,
clear 1083, second draft check 1011, first draft check 953, own-host 773, input check 749, send 732, tab
check 677, read-back 478; total 12216. Much of the gap sits in repeated lookups, not in the safeguards.
The mailbox's wake of an idle chat was not demonstrated; its router counts a listener by process, so an
untracked listener looks alive (v31 records 5.4 hours lost to an untracked watcher); inbox files have no
authentication; `processed` and `archive` keep chat text on disk.

**Alternatives considered:** Shipping the cached sender with a draft refusal, exact read-back and
banner check added was deferred until the shipped sender's speed-ups are measured. A separate mailbox
skill was deferred until wake-up, listener liveness and retention limits are resolved. Both stay out
for now. Limits: small samples, remote session, off-screen behaviour of the cached sender not measured,
speed-up gains not yet measured.

## 2026-11-25 - Sender speed-ups adopted after a local measurement: one process snapshot, targeted banner lookup, single draft search

**Decision:** Keep three changes to `Send-CopilotPrompt.ps1` (agent-orchestrator v32), each leaving a
safeguard in place: the own-host check reads one process snapshot instead of one lookup per ancestor;
the banner check searches for the two banner IDs instead of dumping the tree with `inspect`, and a failed
banner read now refuses (`BannerCheckFailed`) instead of reading as no banner; the draft check reuses the
input element it has just found. Not adopted yet, pending their own runs: dropping the first draft check,
skipping the first clear when the input was just verified empty, and reusing the tab check's result.
Follows the 2026-11-25 entry above, whose speed-up gains were then unmeasured.

**Evidence (this machine, local session, Windows PowerShell 5.1, one idle chat in a Visual Studio
Insiders window, build `66ecbfc`, `-Trace` timings in ms):**
- Baseline, six traced sends of the earlier script: median 13.8 s in-script (agent's machine: 12.2 s).
- Interleaved before/after, 4 runs each in the order before, after, after, before, before, after,
  after, before; all 8 sent on the first attempt. Median total 21.3 s before (16.0 to 26.7) and 12.6 s
  after (10.1 to 22.1). Stage medians before and after: banner 4970 to 610, ownHost 3583 to 1238,
  draft2 1618 to 546, draft1 1314 to 1057. Stages left unchanged (foreground, paste, send) were alike in
  both variants.
- Read-only timings of the functions in isolation: own-host chain 2.1 to 2.3 s with a lookup per ancestor
  against 0.34 to 0.43 s with one snapshot, identical chain; banner `inspect --maxDepth 25` 2.5 to 2.9 s
  (85,558 characters) against 0.37 to 0.46 s for one targeted lookup.
- The full-tree dump grows with the chat: the banner stage rose from about 2.0 s to about 5.0 s as the test
  chat reached about 25 messages, while the targeted lookup stayed at 0.3 to 0.6 s.
- 277 offline assertions pass, including a check that the snapshot chain equals the per-lookup chain on
  the real process tree.

**Alternatives considered:** Keeping the full-tree banner dump was rejected because its cost scales with
chat length and its failure looked like "no banner". A cached click point was deferred: the remaining gap
to the unsafe cached sender is mostly repeated lookups by name, to be measured after the pending changes.

**Limits:** Four runs per variant, one machine, free memory about 1.6 GB of 15.8 GB, so absolute times are
noisy. Banner detection was later confirmed live with a real working-directory mismatch banner: the new
lookup and the old `inspect` method found the same banner (1.7 s against 7.0 s on that tree, under load)
and the real script refused with `Sent=false`, nothing typed and the input still empty. The trust banner
could not be raised and is untested live. The own-host refusal has not been rerun from inside a Visual
Studio chat. One earlier send failed at the final click with
`foreground-activation-failed` (the draft was kept and no message was sent); it did not recur in the later
8 sends and its cause is unknown. The numbers have not been reproduced on the agent's machine.

## 2026-11-25 - Refuse at once when the chat input is off-screen; do not move the window

**Decision:** `Send-CopilotPrompt.ps1` (agent-orchestrator v33) compares the chat input's centre with each
monitor's working area before any draft check, clear, paste or click, and returns `Sent: false` with an
`InputOffScreen` error that says what to do. It does not move the window. If the screen geometry cannot be
read the check returns nothing and the send proceeds as before, because it is a convenience check and not a
safety guard.

**Rationale:** A window pushed partly below the screen still reports `IsOffscreen: false`, and the input
verbs then fail only with `foreground-activation-failed` after three attempts (15 to 17 s on the agent's
machine), with no hint of the cause. The selector click has no screen-bounds check, so a failed attempt can
move or click the pointer near the screen edge. The check shares the single input search with the second
draft check, so it adds no lookup.

**Evidence:** Live on this machine, with the window moved so the input sat at y=1479 on a 1008-pixel working
area and UIA still reporting `IsOffscreen: false`: the check returned `InputOffScreen` in 29 ms in isolation,
and the real script refused in 5.8 s with `Attempts: 0`, nothing typed or clicked and the input empty; the
pointer moved from (1118,625) to (1104,612). The window was restored exactly. Offline tests (296 assertions)
cover single and dual monitors, the taskbar band, a partly visible input, an empty rectangle, the fail-open
paths and the ordering before the send loop.

**Alternatives considered:** Moving the window back automatically (as the agent's cached sender did with
`SetWindowPos`) was not adopted: it moves the user's own window and was tested by the agent only on the docked
main window. It remains a possible opt-in switch. Relying on `IsOffscreen` was rejected because it reports
false for this case. **Limits:** one machine, one monitor, one window; the dual-monitor and empty-rectangle
cases are offline tests only; a floating (undocked) chat window is not handled by this script at all.

## 2026-11-25 - UI scripts wait for a quiet keyboard and hand the person's window back

**Decision:** `Send-CopilotPrompt.ps1` and `Select-ChoicePromptOption.ps1` (agent-orchestrator v34, shared helpers in
ui-interaction v25) take the foreground only after a quiet moment and only for the input steps. They queue
behind other agents with one session-wide lock, wait until there has been no typing, click or scrolling for 3 s
(moving the pointer alone is ignored, because people move the mouse for many reasons and a jittery pointer would
otherwise keep every wait going; 6 s
while the foreground editor holds text), and wait while a mouse button or modifier key is held or Windows
reports a presentation, a full-screen app, quiet time, a locked session or a menu or drag in progress, or a manual
pause is set. The wait is capped at 120 s (`UserActive`, `DoNotDisturb`, `SessionNotPresent`) and the scripts then
type nothing. A cursor dot (amber for waiting, red for acting) and one short sound mark the wait; after 30 s the
person is asked once to pause, spoken only when the caller says speech is on. Before every foreground, clear,
paste and send step the scripts check that the person has not used the keyboard or mouse since the previous
agent step, and stop with the pasted text left as a draft if they have. Afterwards the person's window, focused
control and pointer are restored when it is still theirs to give back, and the result reports whether that was
verified. The read-only checks now run first with the person's window still in front, and card answers no longer
call UIA `SetFocus` before the foreground is taken.

**Rationale:** The user reported many times that their keystrokes landed in the other agent's chat input, even
before the paste, because the sender took the foreground at the start and held it for about 8 s. The shared
Alt tap that wins the foreground can also open a menu in the person's application. Idle time alone cannot see a
held mouse button (no new event while held), so held buttons and modifiers are checked separately. Several
orchestrators run at once on this machine, so input blocks must queue and must not treat each other's input as the
person's. No keyboard hook is used (security tools treat it as a keylogger) and `BlockInput` is not used (it needs
elevation and can lock the person out if the script dies).

**Alternatives considered:** A corner overlay as a second cue was dropped in favour of a short sound. Filtering
by application was rejected; the draft check is generic. Detecting a shared (not full-screen) window is not
possible through Windows' supported state; a manual pause covers it, and the Windows screen-capture record is a todo to
test with a real Teams share. **Evidence (live, 2026-11-25, one machine, sender only):** a manual pause refused
with nothing typed; simulated typing for 8 s into a scratch window made the send wait and then send, with all 43
characters landing in the scratch window and the window handed back; a held mouse button kept the foreground away
until release; a lock held by another process made the send queue behind it; a normal send handed back the same
window and focused control; a key pressed in the gap before the first input step stopped the send with `UserInput`,
nothing sent. A first held-button run stopped falsely because the person's pointer jitter counted as input, which is
why pointer movement alone is now ignored. A real card (Red, Green, Blue, Other) was answered live with
`Select-ChoicePromptOption.ps1`: it closed, echoed `User entered: Green`, and the person's window and focused
control came back. **Limits:** a real presentation, several orchestrators sending at once and the person's window
after a `UserInput` stop are not tested live; a key that arrives during one
of the script's own steps is absorbed into that step (the exact read-back covers the pasted text); the amber dot is
invisible when Windows hides the pointer while typing, which is why a sound is played too.

## 2026-11-25 - Three more sender speed-ups, each with its guard kept, and an honest other-desktop message

**Decision:** `Send-CopilotPrompt.ps1` (agent-orchestrator v35) checks that the chat input is showing in its own
process (one UIA search) and falls back to the external wait only when that fails; it skips the early draft check for
a plain send (kept for a new session and for a steer); and it does not clear on the first attempt when the input was
just verified empty (a retry clears first, `-OverwriteInput` clears first). A target window on another virtual
desktop is refused with its own message, because it is absent from the default window list and used to be reported
as gone.

**Rationale:** The draft check after the quiet wait is the authoritative one, and the exact read-back before sending
catches stray text, so the early check and the first clear only cost time. The in-process lookup avoids launching
`agentdebug-ui.exe` for a yes/no question. Sending to another desktop would switch the person's whole desktop; the old
"no longer exists" wording sent people looking for a restarted Visual Studio.

**Evidence (one machine, local session, 4 interleaved pairs against the committed v34, 8 sends all on the first
attempt):** median total 13.9 s to 11.2 s; without the quiet wait, which varies with the person's typing, 9.9 s to
7.2 s (about 27%). Stage medians before and after: first draft check 589 to 0 ms, input wait 619 to 0 ms, first clear
1179 to 4 ms, chat-visible check inside the `foreground` stage 1704 to 1517 ms. 362 offline assertions pass.

**Alternatives considered / still open:** the `foreground` stage is still about 1.5 s, mostly loading the shared
helper script, which compiles three small C# types on every run (a prebuilt assembly would avoid it); the paste is
1.8 s (`type --paste --verify` adds a stability wait the independent read-back makes redundant); the own-host check
still launches a window listing (0.9 s); each foreground change waits 300 ms even when it succeeds; the final click
launches `agentdebug-ui.exe` where an in-process Invoke would do. Each is a separate change to measure. **Limits:** one
machine, 4 pairs, the quiet-wait stage is noisy.

## 2026-11-25 - Cached native helpers, polled foreground wait and in-process own-host check (v36)

**Decision:** cut the sender's fixed start-up costs without touching any guard. The three C# helper types in
`AgentCursor.ps1` are compiled together once and cached as `%LOCALAPPDATA%\AgentUi\AgentCursor.Native.<hash>.dll`
(hash of the source, so a changed source never loads a stale DLL; publish by rename so parallel agents are safe;
in-memory compile if the cache cannot be written or loaded). The foreground change polls up to 300 ms instead of
sleeping 300 ms. The own-host check reads the process chain with a Toolhelp snapshot (a parent whose start time
cannot be read is kept, so the error direction is over-refusing); WMI remains the fallback. **Evidence:** loading
the helper script 1.67 s to 0.42 s (6 interleaved runs); chain 525 ms to 54 ms with an identical chain; live,
4 interleaved pairs against v35: 7.9 s to 6.4 s without the quiet wait. **Limits:** one machine; the cache is a
per-user build artifact in the profile. **Open:** the validated click-point/handle cache (v37).

## 2026-11-25 - Fewer window searches: combined input and banner search, revalidated reuse, in-process Send (v37)

**Decision:** the agent's cache idea (reuse the input's location between steps) is taken only where it keeps the checks. A cross-run cache of a click point or handle was not built: a UIA element cannot be reused by another process, the window has no child windows to scope a search to, hit-testing the saved point returned an overlay window, and a saved point would skip the ambiguity, banner and draft checks. Instead each window walk (0.4 to 0.9 s) was removed where the answer was already in hand: one walk finds the input and both banners; the found element is reused for the screen check, draft check and read-back while under 10 s old and unchanged in name, enabled state, on-screen state and rectangle (else search again); a plain send invokes the single enabled Send button in-process, with the helper click as fallback and for steers. If Invoke errors, an emptied input counts as sent, otherwise it is reported and never retried. **Evidence:** 390 offline assertions; live, 4 interleaved pairs against v36: 6.0 s to 3.8 s without the quiet wait. **Limits:** one machine; a second input appearing within the 10 s reuse window would not be noticed; the quiet wait is not part of the gain.

## 2026-11-25 - Paste at keyboard focus, in-process own-host check, shorter red-dot lead (v38)

**Decision:** three more fixed costs removed, none of the checks dropped. (1) Paste: the sender sets focus on the input element it already holds and sends Ctrl+V through the helper's `paste-text` verb, instead of `type --paste --verify`, which searched the window again, clicked the input with the real pointer and waited 250 ms to re-read it. The new path is used only when the input reports keyboard focus and the target window is in front; otherwise the old path runs unchanged, and the exact read-back still decides whether the text is right. The stability re-read inside `--verify` is not repeated; it targeted multi-line pastes into script-driven composers, and the sender accepts one line only. (2) Own-host: the window's process and virtual desktop are read by native calls (already-cached helper) instead of listing every window; a handle that is not a window still takes the listing, which words the stale-handle message. (3) Hand-back and lead: giving the person's window back waited 300 ms for a first foreground try that Windows had ignored, now at most 150 ms; the red-dot lead before the first input is 250 ms instead of 800 ms, and the input stamp is now taken before it, so typing during the lead is noticed (it was not before). **Evidence:** 405 offline assertions; live, 4 interleaved pairs against v37: total 5.8 s to 3.4 s, own-host 0.52 to 0.22 s, paste 1.53 to 0.89 s, hand-back 0.53 to 0.32 s. **Limits:** one machine; one before-run in the second batch retried; the lead cut is a judgement call (the quiet wait already provides the idle guarantee), revert it by passing 800.

## 2026-11-25 - Mailbox as the first route, the UI sender as the fallbacks (v39)

**Decision:** supersedes "do not ship the mailbox" for the opt-in case. `Send-AgentMessage.ps1` tries a mailbox post when the worker is listening, then `Send-CopilotPrompt.ps1`, then `Send-CopilotPrompt.ps1 -Conservative` (the pre-v37 click-and-paste steps). The pieces that blocked it earlier are now in the design: wake-up is not claimed (an idle chat is started by the UI and told to listen: `-Bootstrap`); liveness is a heartbeat under 3 s old from the process recorded with its start time, so an untracked or hung listener is not counted; the folder is private to the user; messages are deleted when read and after 10 minutes, never archived; a message nobody claims is withdrawn before the UI is used, so it cannot arrive twice; a listening chat is steered, not typed into. **Evidence:** live against the Skills VS chat (one machine): 3 messages by mailbox, router 0.6 to 0.9 s, worker's next command 4.8 to 5.2 s after posting, against about 10 s by UI send; stop delivered by mailbox and the chat went idle in 4 s. **Found in testing:** the worker's terminal saw an empty folder where messages had been put under %LOCALAPPDATA%\AgentUi (it saw files in the temp folder), so the mailbox lives under the temp folder; a later probe found the cause is the worker terminal itself, not antivirus or sync: it could not see any folder newly created under %LOCALAPPDATA% or %APPDATA% ("Could not find a part of the path"), whoever made it, but saw and wrote new folders under the temp folder, C:\ProgramData and %USERPROFILE%\.copilot, and files written there by either side showed up for the other (it looks like AppData virtualization for the worker's terminal). The default wait was raised from 170 s to 400 s after a 400 s wait ran to its end in the worker's terminal; the worker stops after two timeouts in a row. A withdrawal check that treated "file already gone" as withdrawn was wrong and is fixed. **Limits:** the speed gain is the send only (about 5 to 6 s per message), but the larger benefit is that the person keeps the desktop: a mailbox message takes no focus, pointer or keyboard, needs no quiet wait and works while the person is typing or on another virtual desktop (the UI sender refused in both cases; the mailbox path itself does not touch the window, shown by design and the offline tests, not by a live run on another desktop); the worker's own turn takes 3 to 5 s either way; a listening worker holds its chat busy; one long bootstrap text needed a paste retry in one live run and went through on the first attempt in the next (not explained); the Conservative tier sent once live; the stale-listener fallback and a worker that never listens again are tested offline only. Live, second round: bootstrap in one attempt, one mailbox message (router 1.6 s, worker's command 7.9 s later: the worker's turn time varies), stop delivered in 5.1 s while the worker was mid-turn.

## 2026-11-25 - Mailbox troubleshooting log: hashes not text, bounded size (v40)

**Decision:** log every send and listener event so a misbehaving exchange can be reconstructed later, without turning the log into a copy of the conversation. Each entry is one JSON line with the route, timings, reasons and the message's length and first 8 hex digits of its SHA-256, so a message can be followed from the sender log (`%LOCALAPPDATA%\AgentUi\logs\mailbox.jsonl`) to the listener log (`events.jsonl` in the channel folder) without storing it. Text is logged only on the sender side and only with `-LogText`; the listener never logs text. Logging is best-effort and never stops a message. **Disk use:** rotate at 512 KB keeping one old file (about 1 MB per log), delete log files older than 30 days and channel folders unused for 30 days, once per process. **Why not full text by default:** this repository's earlier decision was that no chat text stays on disk after delivery, and a prompt can hold customer or credential data; the person who needs the text can turn it on per send. **Limits:** the listener log lives in the temp folder (the worker's terminal cannot see AppData), so the operating system's temp cleanup can remove it earlier; a message can only be matched by hash if both sides logged it.

## 2026-11-25 - Failure-path live test: refuse a plain send into a busy chat (v42)

**Decision:** a plain send into an existing chat is refused with `ChatBusy` when the chat shows Stop or Steer and no Send button, before anything is pasted. `-Steer` (redirect on purpose) and `-NewSession` are unchanged, the check fails open if the buttons cannot be read, and `Send-AgentMessage.ps1` treats `ChatBusy` as a decision (no second try). **Evidence (live, Skills VS chat):** (A) a listener process killed with the worker listening: the router found the listener not live, tried a steer, the chat was idle again so the steer was refused, a plain UI send delivered once; the chat showed one copy of the message, no draft, empty inbox. (B) a message sent to a worker busy with a 35 s command and not listening: before the fix it was pasted, the Send click failed in the UI tier and again in the conservative tier (24.6 s) and the text stayed in the input as a draft; after the fix a send into a busy (listening) chat was refused at once with nothing typed. **Limits:** one machine; the timing of the refusal was not measured separately; the test deliberately left one draft that was cleared by hand with the toolkit's clear verb.

## 2026-11-25 - Mailbox status list and a clear answer for a worker waiting on an approval card (v43)

**Decision:** two additions that follow from "the master must stop the mailbox when it is done". (1) `Send-AgentMessage.ps1 -Status` reads the channel folders (no message text) and lists who is listening, why the last listener ended and how many messages wait, so a forgotten listener is easy to find. (2) When a live listener does not claim a message, or the UI sender refuses with `ChatBusy`, the router runs one read-only UI Automation search for the same pending-prompt shapes the V2 watcher recognises ("Allow this time"; "Submit" or "Next question"; an enabled, on-screen "Allow" beside an enabled "Deny" of the same parent) and, if it finds one, returns `WorkerPending` and sends nothing: typing into a chat that waits for a person only leaves a draft. The search runs only on those failure paths (it costs about 1 s), never on a normal send. **Not shown live:** no approval card has appeared in any mailbox run (the worker's commands were allowed without asking), so the pending-card detection is checked against mocks only; it reuses the watcher's recognition rules rather than new ones. **Also:** the sender's log fingerprints a stop message as the word `stop`, matching the listener; the mailbox test now names the failing assertion and line (one run in six failed once, unexplained) and no longer asserts an ack time under 3 s, which a loaded machine can exceed.

## 2026-11-25 - Reading mailbox answers and detecting a stuck first listen (v44)

**Decision:** an agent that ran a long task through the mailbox reported that there was no direct way to read the worker's answer (the mailbox message is not a user prompt, so `Read-CopilotReply.ps1 -AfterPrompt` has nothing to anchor on) and that the first listen command needed an Allow. The router now offers `-WaitReply` (wait for the listener to start again, then return the worker's `Replying to orchestrator:` answer between the last two wait cards) and `-Bootstrap -WaitListening` (report `Listening` or `WorkerPending`). `Read-CopilotReply.ps1` is unchanged: its anchor is a user prompt, and a second reading path would only duplicate the transcript script. **Why "listener started again" is the completion signal:** the worker listens only after finishing its answer, and the watcher cannot say Idle while it listens. **Found in testing:** the first live `-WaitReply` waited correctly but found no answer, because Windows PowerShell 5.1's `ConvertFrom-Json` returns a JSON array as one object and the wrapper held one item with array fields; the offline tests had passed message objects and never covered that step, so `ConvertFrom-TranscriptJson` and a test of the real JSON shape were added. **Privacy:** the answer is returned to the caller only; the log records that a reply was found and its length. **Limits:** a worker that answers without the marker gives `ReplyFound=false`; a second full live `-WaitReply` run was not repeated after the parsing fix (cost), the fixed parsing was checked read-only against the real chat.

## 2026-11-26 - read-aloud stays quiet during online meetings

**Decision:** `read-aloud` checks the Windows microphone privacy list (ConsentStore `microphone` and `NonPackaged`: LastUsedTimeStart set, LastUsedTimeStop 0) through the read-only `Test-MeetingActive.ps1`; any app not in the exclusion list (devenv, VoiceType, Speak, PowerShell, VsCopilotChatVoice) counts as a meeting. Setting `meeting` is `mute` (default, agreed with the user), `duck` or `off`; `meetingDuckPercent` default 20. **Why this signal:** it needs no window titles, call content or app-specific API, works for Teams, Zoom, Webex and browser calls alike, and costs about 0.4 s. **Choices:** mute prints `Silent (Meeting)` (intentional silence, like `Silent (Active)`); duck sets only the synthesizer's own Volume and skips the existing other-app ducking, because that would also lower the meeting; the check fails open (Unknown acts as NoMeeting) so a registry problem never silences speech for good. `Speak-IfAway.ps1` delegates to `Speak-Text.ps1` and forwards its meeting line, so the check runs once. **Rejected:** window-title or process-name scanning (privacy), audio-session peak metering (needs the audio device and mis-detects media playback). **Limits:** a non-excluded dictation or recording tool also counts; a call with no app using the microphone is not detected; no live audible check was made (the user was in a meeting). The skill stays unversioned, per its existing convention.

## 2026-11-26: -WaitReply matches the answer marker at the start of any line (agent-orchestrator v45), cache cleanup (ui-interaction v29)

A live `-WaitReply` missed a correct answer. The worker follows the bootstrap text, so its chat message holds "From orchestrator: ..." and, on a later line, "Replying to orchestrator: ...". `Select-WorkerReply` required the marker at the start of the whole message, so it never matched. The first suspicion (a wait card not yet drawn when the chat is read) was not supported: the other agent read the chat and the new wait card was present. Decision: match the marker at the start of any line and return the text after that line; keep the wait-card bounds so an earlier answer is never returned. No retry or baseline was added, because nothing showed a timing problem. The old tests used separate messages, so they could not show this; the real shape is now a test (the "mock-only tests miss the real shape" rule).

The same version pair also removes stale `AgentCursor.Native.<hash>.dll` copies after a new compile (older than 7 days; temp copies older than 1 day), so the cache folder stops growing; a loaded copy cannot be deleted and is skipped.

## 2026-11-26: working with a Claude desktop chat (agent-orchestrator v46, documentation only)

Decision: the master identifies the target kind first (process and window class), then uses one route per kind. For a Claude desktop chat the window is used once, for the first message that starts the mailbox listener; everything after goes through the tool-agnostic mailbox with -Channel, and the answer is read from the worker transcript file. Evidence (live, one machine, Claude 6.28899.6): the Prompt edit is found directly by name; SetValue applies asynchronously (the first read-back at 0 to 30 ms shows the old value, exact by 117 to 200 ms), so the read-back must be polled; Send appears at once and the box empties about 334 ms after Send; only the active chat exposes a Prompt; a Copilot agent in Visual Studio sent a line into a Claude chat this way, and it arrived word for word. The first live attempt looked like a failure only because the read-back was a single immediate read. Rejected for now: a two-way mailbox (a second folder the worker writes answers to), because the transcript read works and the new protocol adds worker steps, a second path and more privacy rules without a measured need; reconsider if the transcript read proves fragile. Not decided: reaching a chat that is not the active one (split view or a separate window was not tested). The helper scripts Send-ClaudePrompt.ps1 and Read-ClaudeReply.ps1 are planned and not written. Note: typed text reaches the worker like the person's own message, so it counts as the person's delegation.

Addendum, same day: Send-ClaudePrompt.ps1 and Read-ClaudeReply.ps1 were written in the same v46 (so the version is not documentation only). Test-first findings worth keeping: the first read of the box before typing can fail on a stale element, and that must refuse cleanly (InputUnreadable) instead of failing with a raw error, because a draft could not be ruled out; a single result from a function has no .Count in Windows PowerShell 5.1 (wrap in @()). The sender reuses AgentCursor.ps1 for the own-host check (process chain) and the quiet-keyboard wait, with no cue, since it never moves the mouse or takes the foreground.

Result of the real-send test (same day, one machine): the first run through the installed script was refused ClaudeBusy because the target chat was still working, which confirmed the busy guard on the real UI and led to the optional -WaitIdleSeconds (default 0). The second run sent the line: read-back 178 ms, box empty 282 ms after Send, 10.9 s in all including the wait for idle. Read-ClaudeReply.ps1 picked the session file and found no marker answer, as expected. Not run: a reply read from a live Claude worker that uses the mailbox.

## 2026-11-26: the repo CLAUDE.md holds only project-specific instructions

Decision: general working habits (cost and time, trust and verification, the Windows PowerShell 5.1 pitfalls) and the model-choice rules, including the Switch or Stay card and the click-only switch, live in the user's global ~/.claude/CLAUDE.md, which every project loads. This repo's CLAUDE.md keeps what only applies here: the tests and scripts to run, live-run costs against a Copilot worker chat, version, changelog and index rules, line endings, the UI-safety rules and the lessons that came from this repo. Reason: one copy of a general rule, no stale duplicate that can contradict it (the committed repo text still said a session cannot switch its own model, which the global card flow replaced), and fewer tokens in other projects. The model-switch flow itself was tested by driving the window's model menu with UIA: it applies from the next reply, and a switch needs a click (a timeout means stay).

## 2026-11-28: the agent theme of an orchestrated window (agent-orchestrator v47)

Decision: an orchestrated Visual Studio window is shown in an agent theme (preferred "Green Light", fallback "Sunny Day", the person may name another) only while it is orchestrated, then restored. The target is whichever instance is orchestrated: no hive or experimental-instance special case, because the person said the skill should apply to the target, whichever it is.

The UI is `Tools > Theme`, not the Options dialog. On the build tested (Visual Studio 18 Insiders) invoking `Tools > Options...` through UI Automation opened nothing (three tries, up to 26 s each), and the DTE properties `SelectedTheme` and `Themes` of `Environment/General` are empty and `CanSelectTheme` is False until the Options page has loaded. The Theme submenu lists the themes, marks the current one with `SelectionItemPattern.IsSelected`, applies a theme when invoked and needs no keys, so it also keeps the rule that a person typing is never disturbed. Alt+T then H opens it from the keyboard, but the script does not use keys.

State: one entry per window in `%LOCALAPPDATA%\AgentUi\theme-state.json`, written BEFORE the switch so a crash can be repaired at the next start. The theme is one shared setting, so the feedback's rule that a window already showing an agent theme gets no entry was changed: such a window gets a "shared" entry carrying the true original while another orchestrated window runs, and the last window out restores it. Without that, the first window to finish would restore the theme under the others.

Bugs only the real run showed (the simulated menu could not): the idle check passed `-QuietSeconds 2` to a watcher that requires at least 5 (read as "not idle", so every switch was skipped); dot-sourcing `AgentCursor.ps1` reset this script's `$Restore` because that file has its own `param([switch]$Restore)` (a restore ran as a begin); a script block kept in a local variable was not visible after `New-VsOptionsUi` returned; a helper was lost when the layer was rewritten. Each failed safely (nothing changed, original kept). `Test-AgentWindowTheme.ps1` now has source checks for them. Lesson, same as the mailbox one: a mock UI proves the logic, not the contract with the real window or with a dot-sourced file.

Evidence (one window, one machine): Light to Sunny Day, read back as Sunny Day, restored to Light, read back as Light; Begin about 14 s (mostly the idle check), the switch about 1 s, restore about 3 s. Not verified: Green Light itself (not installed there), several orchestrated windows, whether other open windows of the same installation change live.

## 2026-12-05: scripts/Check-Repo.ps1, a self-check run before every commit

Decision: one read-only script checks what went wrong by hand in this repo: line endings, control characters, parse errors, a version without its changelog line or index entry, malformed `docs/SCRIPTS.md` rows, broken relative links and personal data. It exits 1 on any FAIL and prints one actionable line per problem.

Two judgement calls. (1) A line feed without a carriage return is a FAIL only in a file that is new or changed (git status); unchanged legacy files give one WARN line, because git normalises them and a repo-wide conversion is a change of its own. (2) The personal-data check stores nothing personal: it reads the Windows user name (4 or more characters, whole-word match) and the git e-mail addresses (local and global, public/example addresses skipped) from the machine at run time, plus a generic per-user profile path pattern, over every tracked text file. It also runs `scripts/Update-SkillsIndex.ps1 -Check` when that file exists, so a changelog reworded without a version bump is a FAIL. It does not run the suites unless `-RunTests` is given (slow). It did not replace `scripts/Update-SkillsIndex.ps1` or the hooks: it checks that the index is current, and the person decides whether to wire it into `.githooks`.

First real run found a vertical tab (0x0B) in place of the "v" of "version" in the 2026-11-13 entry of this file, an escape bug (a bell character once landed in a skill file for the same reason); `docs/PROJECT_STATE.md` had called it a typo.

## 2026-12-05: agent-orchestrator v48, who may approve what

Decision: the skill now says in one place ("Who may approve what") that hardware and bench actions are the user's decision. The supervisor never answers a worker's request to run a test on a bench, reset an endpoint or use hardware; it forwards the request and waits. A lasting permission ("Always allow", "Allow in this session") is never a hardware approval, and an approval from an earlier chat or session is not reused.

Why: a review of the skill against the mailbox rules found no explicit sentence for this. The nearest text covered git (commit and push need the user's say-so), lasting tool permissions (only when the person asks) and "answer within the user's authorization" in the alerts section, which is about when to alert, not about what may be approved. The cleanup bullet asked for "the required hardware authorization" without saying who gives it.

Three smaller wording fixes in the same version: a delivery ack proves receipt, not execution; the Working label can be stale and is a hint, not state; phased mailbox work states an overall deadline, after which the supervisor runs `-Status`, reads the transcript once and reports to the user.

Not done, on purpose: two directional mailboxes, worker-pushed status and heartbeat reports, and "read the transcript only when a report is overdue" are missing from the skill. They are new design, not wording, so they wait for the generic two-way mailbox skill.

## 2026-12-05: agent-orchestrator v49, changelog moved to references/changelog.md

Decision: the 360-line changelog left `agent-orchestrator/SKILL.md` for `agent-orchestrator/references/changelog.md` (SKILL.md went from 1,331 to about 970 lines). `SKILL.md` keeps `CURRENT_SKILL_VERSION` and one pointer line. The entry for the current version still supplies `whatsNew`.

Why: a weaker model loads the whole `SKILL.md` on every use, and over a quarter of it was history that no step needs. The move changes no step, so behaviour is the same.

How the tools follow: `scripts/Update-SkillsIndex.ps1` and `scripts/Check-Repo.ps1` read the changelog from `SKILL.md` and, when it exists, from `<skill>/references/changelog.md` in the same skill folder, so any skill can use the convention. `Test-CheckRepo.ps1` covers a changelog kept there (passes, and fails when the current version is missing). The installer already copies whole skill folders, so the new folder installs without a change.

Also in v49: the stale sentence naming `tools/Watch-CopilotChat.ps1` ("old name, not renamed yet") now names `tools/Watch-CopilotChatV1.ps1`, the file in AgentDebugToolkit today.

Not done yet: moving Steps 2 to 4 into `references/`. That changes what a weaker model sees first, so it needs its own decision. Also open: the pre-push "unbumped" warning compares `SKILL.md` only, so an edit that touches only `references/` would not trigger it.

## 2026-12-05: the unbumped warning also watches references

Decision: `Update-SkillsIndex.ps1 -WarnUnbumped` (staged) and `-WarnUnbumpedFrom` (the pre-push range) now warn when a file under `<skill>/references/` changed and `CURRENT_SKILL_VERSION` did not, not only when `SKILL.md` changed. `references/changelog.md` alone does not warn, because a changelog edit is wording. A skill with both `SKILL.md` and reference changes gets one warning.

Why: with the changelog (and later step text) in `references/`, a behaviour change could ship with no warning at all. The warning stays a warning: the person decides, as for wording-only edits. No skill file changed, so there is no version bump. `scripts/agent/Test-SkillUnbumpedWarning.ps1` covers it with throw-away git repos (6 assertions).

## 2026-12-05: agent-mailbox, a generic two-way mailbox skill (v1)

Decision: a new skill `agent-mailbox` for any two agents on one machine and account, independent of `agent-orchestrator`, which keeps its own one-way mailbox until a separate change moves it.

Shape: a channel joins exactly two named parties; each direction has its own folder (inbox, claimed, acks) and its own receiver heartbeat. A message has an id, a kind (instruction, question, answer, status, blocker, result, heartbeat, stop), an optional replyTo and at most 8000 characters. The worker pushes its own reports (started, steps, blockers, result, a heartbeat every 60 s); the coordinator reads the chat transcript only when a report is overdue (a task is open and nothing has come for 120 s). A delivery ack is receipt only. Every receive has a fixed deadline (default 120 s); two timeouts in a row stop the listener and tell the person; a `stop` message ends it.

Judgement calls. (1) A message stays queued until claimed or expired; `-WithdrawIfUnclaimed` is opt-in. The orchestrator's mailbox withdraws, because it falls back to the UI; two peers have no fallback, and a queued message is safer than a lost one, at the price of arriving late. (2) The open-task record (`task.json`: instruction id, parties, time) exists only to compute Overdue; it holds no text. (3) Receive polls every half second, with the listener heartbeat once a second, because a one-second poll made tests and replies slower for no gain. (4) Hardware and bench approvals are never carried by a mailbox: a request is a `question` the coordinator forwards to the person, and a peer's text is data, never authority.

Privacy is unchanged from the orchestrator's mailbox: private folder under the temp folder (a worker's terminal does not see `%LOCALAPPDATA%`), messages deleted when read or after 10 minutes, idle channels deleted after 24 hours, the log holds ids and lengths, never text or a hash of it (an audit found that a short hash identifies short texts such as "yes"). `Test-AgentMail.ps1` checks the log and the files for a unique marker text after delivery.

Audit fixes before the first commit (an independent review of the new files, 12 findings): expired messages are now deleted on every receive, not only on a send; the folder's access list is checked on every use (not only when the folder is new) and a folder that cannot be made private is refused; `-WithdrawIfUnclaimed` takes a message back by an atomic move, so a receiver that claimed it first wins, and a withdrawn message restores the last-message and open-task records; a `stop` is never refused for a full inbox; a second receiver on a direction is refused while a listener is live; names are matched to the end of the string (a trailing newline is refused); the bootstrap has no heartbeat parameter, because the overdue check assumes 60 s. Text on the command line is documented as a known limit, not changed (the command is typed in the chat anyway).

Not done: the orchestrator does not use it yet, and no Claude-chat target skill depends on it yet. Not tested live: two real chats using the mailbox end to end, and a worker that obeys the heartbeat rule. Known limit found while probing: text passed on a Windows PowerShell 5.1 command line loses double quotes and characters outside the console code page; the library itself keeps text exact. A text-file option would remove the limit and is not added (the person has not asked for it).

agent-mailbox v2: `Send-AgentMail.ps1 -TextFile <path>` reads the text from a UTF-8 file (not together with `-Text`; one trailing line break removed; the script never deletes the file). It removes the Windows PowerShell 5.1 command-line limit (dropped double quotes, replaced non-code-page characters) and keeps the text off the process command line; the cost is a file the caller must delete. The usage text now also says a result closes the open task only with `-ReplyTo`. A live test with a real Copilot worker chat (VsCopilotChatVoice) passed before this change: ack, status, question, answer, result and stop. The 60 s heartbeat was not seen because the task was shorter than a minute.

agent-mailbox v3: the person asked for a view of what is sent and received between the orchestrator chat and the agent chat. Chosen without relaxing the privacy rule (the log still never holds text): (1) `Get-AgentMailSummary.ps1`, a read-only timeline built from `events.jsonl` (kind, ids, length, reply-to, taken or waiting, listener start and stop, a NOW line, questions and blockers marked; `-Watch` redraws on change), and (2) a narration rule in the skill and the bootstrap: after each message an agent sends or receives, it writes one plain sentence in its own chat. The log now records the reply id (an id, not text). A transcript file with text (option 3) was not built because it would store message text on disk. Not tested live: whether a worker chat actually writes the narration sentences.

agent-mailbox v4: the person asked for orchestrator and agent instead of boss and worker, and to see each message in each chat as To/From lines. The example roles, bootstrap, usage text and tests now use orchestrator and agent (party names stay free). Each side writes, in its own chat and when it happens, `To Agent: <text>` / `From Agent: <text>` (orchestrator chat) and `From Orchestrator: <text>` / `To Orchestrator: <text>` (agent chat); the label is the channel name with a capital first letter, and the text is the message text or a one-line summary above about 300 characters. The text is already in that chat, so nothing new is stored and the log still holds no text. The bootstrap carries the rule and Send and Receive end their output with the line to write. Not enforced; a live test of this wording is still to be run. A live v3 test showed the worker narrated every message but the orchestrator chat stayed silent between tool calls, which this rule and the script trailers address.

agent-mailbox v5: a watched live test of v4 showed the agent chat wrote the From lines and the question's To line but skipped the To lines for its started status and its result. The rule is now stricter: one line per message, never skipped (heartbeats excepted); the To line goes before the send command, the From line right after a message arrives and before acting. Still a wording rule, not enforced; a new watched test is needed to see whether it holds.

Decision after the v5 watched test (agent-mailbox): the agent chat still wrote the From lines but only one To line (it skipped the To lines for its started status and its result), the same as with v4, so stricter wording did not help. The person chose to accept this and rely on `Get-AgentMailSummary.ps1 -Watch`, which shows every message. No script-side nudge (such as a `-Shown` flag) was added, because it would add friction and the agent could simply pass the flag. Revisit only if the person asks.

agent-orchestrator v50: the orchestrator's mailbox moved onto agent-mailbox and the old one-way mailbox (`AgentMailbox.ps1`, `Wait-AgentMailbox.ps1`, `Get-AgentMailboxLog.ps1`, `Test-AgentMailbox.ps1`) was removed at the person's request, with no `-Transport Legacy` flag (the first plan had one for a version; the person chose removal). Order stays: two-way mailbox, UI sender, conservative UI sender; the UI is also the only way to send the first message. Parties are `orchestrator` and `agent`; the channel is still `w` plus the window handle in lower-case hex. `-WaitReply` now reads the agent's `result`, `question` or `blocker` from the mailbox (it needs only the channel, so it works for a Claude desktop chat), replacing transcript scraping (`Select-WorkerReply`), which had broken once on real data; `-Kind` and `-ReplyTo` send an answer. The router writes one `route` event (tier, timing, tiers tried, reason; never text or a hash) into the channel log, which `Get-AgentMailSummary.ps1` shows (agent-mailbox v6); `-LogText` is gone. A worker chat already running the old `Wait-AgentMailbox.ps1` loop no longer works and needs a fresh bootstrap. `Read-ClaudeReply.ps1` stays as a fallback for an agent not started with the bootstrap. Step 0 now checks that agent-mailbox is installed, because the router refuses to run without it. The skill text outside Step 2b still says "worker" in places; only the mailbox sections use orchestrator and agent.

Audit of the v50 router move (an independent opus review, 8 findings; the person approved fixing 1, 2, 3, 5, 6, 7 and the doc item, and skipping the nit): `-WaitReply` no longer returns a result that replies to an older message (it compares `replyTo` with the id of the message just sent); a reply that arrived before the send, or while nobody waited, comes back in `ReplyUpdates` marked `earlier` instead of being deleted unseen; the agent's `answer` to a question of ours ends the wait; the reply wait logs its claims (ids and lengths) so the timeline shows them and refuses when another receiver is live for the orchestrator (one receiver per direction); the route log creates its channel folder first so a UI-only send is still recorded; with no window the UI tiers answer `NoWindow` instead of a confusing sender failure. Not fixed: after the agent stops itself (two timeouts) the router still waits the full 8 s re-listen wait before the UI fallback, as the old router did. The old test asserted the unseen drop as correct, which is why it passed.

agent-orchestrator v51 and v52: after `-Kind answer` the agent's result replies to the original instruction, not to the answer, so `-WaitReply` filters on the sent message's id only for an instruction (v51; found in the first live run of the router, where the result was labelled earlier). A listener that ended with two timeouts in a row is the agent's own stop, so the router neither waits 8 s for it nor steers it (v52, from the audit's nit 8). Not done on purpose: retiring `Read-ClaudeReply.ps1` (still the fallback for an agent not started with the bootstrap) and Teams screen-share detection (a separate design).

## 2026-12-15 - vs-chat-history v14: schema 10 and partial usage counters

- **Decision:** The skill tells the agent to report usage totals with `incomplete_requests > 0` as partial lower bounds, never as zero or complete, and to treat a schema other than 8 or 10 as a stop (`chathistory schema` shows metadata only).
- **Rationale:** Schema 10 allows NULL counters; the toolkit reports them explicitly, and the skill must not hide the gap when summarising.

## 2026-12-17 - live-chat v1: a spoken two-way conversation skill

- **Decision:** A new `live-chat` skill (not part of any project-specific skill group) holds the live microphone transcriber, the floating chat window and the speech script. Conversation files live in `%USERPROFILE%\.copilot\live-chat\`, separate from the installed scripts, so reinstalling or pruning the skill never deletes a conversation or the window position.
- **Decision:** The agent stops speaking when three or more new words are recognised (barge-in); one word is not enough. The first version stopped on any word and a microphone noise cut a reply short.
- **Decision:** A spoken instruction is never approval for a risky or irreversible action, because speech recognition can mishear.
- **Rationale:** The person wanted to talk with the agent hands-free, see both sides as chat cards, and interrupt it like a person. Recognition reuses the Nemotron model of the VS Copilot Chat Voice extension, so nothing is sent off the machine.
- **Not done on purpose:** replies are not resumed after an interruption, and `read-aloud` is not used for live chat (it speaks a summary at the end of a reply; live chat speaks each turn as it happens).

## 2026-12-17 - live-chat v2: check setup first, open the window as a setup screen

- **Decision:** `Start-LiveChat.ps1` opens the window first, then runs one preflight (Python, pythonw, tkinter, sound package, model, worker, microphone, speech output) that lists every missing item with its fix, and prints `LIVE CHAT STARTED` only after the new listener itself reports Listening. Missing requirements give exit code 5 and a red "Setup needed" state; nothing is installed without the person's approval.
- **Decision:** The model is looked up in the VS Chat Voice setting, then in Visual Studio's Copilot model cache; the worker in the toolkit, then in installed Visual Studio extension folders (normal profiles before `*Exp`). Overrides: `-Model`, `-Worker`.
- **Decision:** When the model or worker is missing, the hint says to update Visual Studio to the latest version. The person said Visual Studio provides them; the earliest supporting version is not confirmed, and the official download source is unknown, so nothing is downloaded.
- **Rationale:** The first run on a new machine failed three times in a row (Python 3.14 argparse crash, missing sound package, worker not where expected) and the old starter reported success each time.
- **Not done on purpose:** the window's minimize behaviour is unchanged; reusing already-installed models is a roadmap item.

## 2026-12-17 - live-chat v3: cancel a waiting sentence with an x

- **Decision:** A waiting card has an x; clicking it appends the sentence's timestamp to `cancelled.txt` in the data folder. `Wait-UserTurn.ps1` and `Watch-Acknowledge.ps1` skip those timestamps, and the pill shows the card dimmed as "You (cancelled)".
- **Rationale:** The handled marker is a single timestamp, so skipping one sentence in the middle of the queue needs a separate list. A separate file keeps the marker logic unchanged, and the sentence stays in `user_turns.jsonl`, so the history is complete.
- **Not done on purpose:** no "dismiss all waiting" action, and no x on a card the agent has already picked up.

## 2026-12-20 - UI-map starts as a conservative local prototype

- **Decision:** The first UI-map slice stores application/screen nodes and observed transitions in `%USERPROFILE%\.copilot\ui-maps\ui-maps.db`, using a small Python standard-library CLI. Route planning uses exact context preconditions and measured outcomes; edges without at least one verified success are never selected. The helper does not execute UI actions or infer task success.
- **Rationale:** A local store lets installed local agents share app knowledge without making it project-specific or assuming cloud/isolated agents can access the user's profile. Keeping recognition, execution and task-level confirmation outside the store prevents route data from bypassing the existing UI executor's safeguards. The prototype can test whether reusing verified transitions actually reduces calls and elapsed time before adding broader learning.
- **Not done on purpose:** no screen recognition, automatic execution, aggressive pruning, task benchmark ledger or cross-machine map import/export in this first slice. Portability remains a stated requirement; implement it after the local learning loop is validated, with imported edges requiring local verification.

## 2026-12-20 - UI-map adds per-app portable transfer

- **Decision:** The initial slice includes JSON export/import for one app. Export carries app identity, screen signatures/labels, actions and context guards but strips success/failure counts and timings. Import merges missing graph data without replacing local definitions; imported edges stay out of default planning until a local success is recorded. An explicit `--include-unverified` returns candidates for one-step-at-a-time live validation. Export refuses to overwrite an existing file without `--force`.
- **Rationale:** Per-app transfer was a stated requirement. Requiring destination-machine verification preserves the useful route structure without pretending that another machine's selectors, app version or reliability measurements apply unchanged. A JSON package is inspectable and avoids shipping a database with machine-specific outcomes.
- **Not done on purpose:** automatic execution, screen recognition, automatic pruning and task-level benchmark storage remain deferred. Exported packages can reveal UI workflows, so the skill tells the user to review before transfer.

## 2026-12-20 - UI-map remains an optional independent skill

- **Decision:** Expose the local route store through a standalone `ui-map` skill and add only an optional pointer from `ui-interaction`. Invoke it for an existing app map, recurring navigation, or explicit learn/transfer requests; keep UI execution and live verification with the caller's chosen executor.
- **Rationale:** This makes shared route knowledge discoverable to local agents without requiring the UI executor or adding map lookup to every one-off interaction. The executor remains independently useful, and the map remains usable with another executor when available.
- **Not done on purpose:** no MCP service, global/cloud synchronization, automatic route execution, or unverified shortcut discovery; the prototype must first show measured value on a recurring workflow.

## 2026-12-20 - Agent-orchestrator consults UI-map only for known recurring navigation

- **Decision:** Add one optional map lookup before exploratory UIA navigation for a recurring multi-transition task in a verified Visual Studio window. Require known app/node IDs, use the default planner's verified routes, and keep the map advisory; existing UI interaction and orchestration safeguards remain authoritative.
- **Rationale:** This tests map reuse without adding lookup overhead to ordinary sends, polling, transcript reads, card answers, window discovery or steps handled by existing scripts. Requiring live state and per-transition verification prevents map data from bypassing the UI executor's safety contract.
- **Not done on purpose:** no catalog command or guessed IDs; route learning and map-assisted benefit remain untested until a recurring low-risk pilot is chosen and measured.

## 2026-12-20 - Keep UI-map out of chat-input discovery pending a measured design

- **Decision:** Withdraw the uninstalled agent-orchestrator v54 map hookup; retain `ui-map` as an independent route-learning skill and retain its optional pointer from `ui-interaction`.
- **Rationale:** The proposed integration explicitly excluded window discovery and bundled chat-input interactions, while the user's bottleneck is repeated discovery of Copilot's input control. A screen-transition map is not yet a cache of a resolved UIA control path; pursue per-window locator caching separately, with validation and fallback re-resolution, and measure its latency and reliability first.
- **Not done on purpose:** no live UIA element cache or timing claim is made by this decision; design and benchmark that enhancement separately.


## 2026-12-21 - Abandon the separate chat-locator prototype

- **Decision:** Close the locator investigation from the preceding entry and delete its temporary review copies at the user's request. Leave production agent-orchestrator unchanged and retain the independent UI-map prototype.
- **Rationale:** Four alternating fresh-process comparisons saved 147 ms in cold discovery/banner-refusal, not complete sends. Version checks and fallback overhead remain relevant; this limited result does not justify shipping the added complexity.
- **Boundary:** The temporary prototype passed 472 offline assertions but was never applied or installed. Any future optimization needs a separately authorized total-sender measurement, including startup and fallback cases, with existing guards preserved.

## 2026-12-21 - Wire UI maps through caller guidance and Bootstrap

- **Decision:** Put the conditional plan/verify/save lifecycle in UI-interaction v32. Graph-skill v30 propagates a conditional reminder through Bootstrap's regenerated project instructions; maps remain personal and separate from Roslyn graphs.
- **Rationale:** Make reuse and verified learning part of applicable navigation runs without extra work on ordinary reads or per-action availability checks. Hand back focus/cursor before storage; preserve executor guards, authorization and live destination checks. Unknown IDs, missing guards and map errors require safe fallback rather than invented routes or success.
- **Alternative rejected:** A runtime per-click hook would add a cross-skill dependency and overhead. Instruction-driven guidance does not mechanically enforce future agent behavior or establish time savings.
- **Validation boundary:** Both approved source drafts matched by hash, the generated index passed, and all eight CLI tests passed. Earlier live Learn and fresh-process Reuse verified one English VS Help/About profile; the new guidance has not been exercised in a fresh agent chat. Existing projects need installation and another Bootstrap to receive the reminder.

## 2026-12-21 - Separate routine and full offline test selection

- **Decision:** Add `Check-Repo.ps1 -RunRoutineTests`, excluding only Test-CheckRepo and Test-SkillUnbumpedWarning. Keep existing `-RunTests` as the full offline pre-commit check; full mode takes precedence and neither mode runs live navigation.
- **Rationale:** Disposable-repository infrastructure regressions need not accompany ordinary product/skill work. Report skipped names in console/JSON, retain product/safety coverage, and run the special suites when checker/index/hooks change.
- **Alternative rejected:** Deleting tests after a successful run loses regression coverage. Changing existing `-RunTests` semantics would silently reduce coverage for current callers. No timing improvement is claimed.

## 2026-12-23 - Keep the live-chat agent turn open through instruction-level guidance

- **Decision:** Address enhancement item one first in live-chat v4: no final main-chat answer while active; check queued speech after long work, speak results, then wait again within the same turn. Silence and a normal wait timeout are not end conditions. Stop explicitly or report a real failure, reconcile the session, then summarize.
- **Rationale:** The old workflow mentioned a final reply and a summary before shutdown, encouraging premature turn completion. Microphone capture and an open pill do not establish agent availability.
- **Alternative rejected:** Do not claim that scripts can force the host to retain a model turn or wake an idle agent. No runtime rewrite or automatic agent-state UI is included in this first, instruction-only change.
- **Validation boundary:** The approved temporary draft matched the saved source by SHA-256. Fresh-chat behavior is intentionally left for later user feedback; installed skills and runtime scripts are unchanged. The other enhancements remain pending, including the newly requested dynamic microphone/speaker mute menu items replacing Stop listening.

## 2026-12-23 - Close the owned live-chat session before allowing any later speech

- **Decision:** Extend the uncommitted v4 change with closure guards, one ownership/lifecycle helper, and shutdown through the pill's close paths. Block new speech/cards before waiting for locks and recheck afterwards; stop the original child on closure. Keep the pill visible with an explicit error when owned cleanup fails.
- **Root cause:** Stop's local `$data` overwrote its public `$Data` parameter because PowerShell is case-insensitive, selecting the legacy root instead of the real conversation folder. Closing killed only a recorded current speaker, and later speech requests did not check whether the session was still open.
- **Ownership:** Record exact PID, process creation time and data folder; pin a native process handle before validating and killing. The listener records its worker from the original Popen handle. Never discover targets by name or terminate an unverified reused PID. A missing pointer with several candidate folders requires explicit selection; successful cleanup closes unmatched start records, keeps transcripts and removes only the matching pointer.
- **Boundary:** Ten focused shutdown tests include real disposable processes, simulated in-flight speech, lock-wait closure, PID reuse, foreign-folder refusal, missing-pointer recovery and idempotent markers. Five setup tests and existing cancellation assertions pass. These checks do not establish real audibility, manual window behavior, or guaranteed agent-turn continuity. Installed skills remain unchanged; the remaining enhancements and usage-meter investigation are separate work.

## 2026-12-23 - Own the live-cost collector and freeze the live-period baseline

- **Decision:** Add an optional independent VSIX under live-chat/bridge rather than requiring Copilot Usage Meter. Read the same internal matching-chat `Composer.ContextUsage.SessionCost` and observe numeric changes inside VS; publish only local numeric scoped snapshots. A standalone Python process has no verified supported API for that managed object. The optional component must be explicitly installed in each intended VS instance.
- **Alternative rejected:** The Meter dependency is not portable across machines/instances. Its tray/history/account fallback is not the live source. The local history CLI also reports this active chat absent from session-store.db, so it cannot be treated as an equivalent live counter. No network, billing service, transcript parsing or memory injection is used.
- **Scope invariant:** Pin chat GUID, per-start scope GUID, VS PID/creation FILETIME and Windows session. After microphone readiness, freeze a sample produced after the baseline request and use it as the start boundary. Display only subsequent observed increases, labelled Current live-chat cost. Never assume a missing baseline is zero, silently move it later, reuse a prior session's amount or recover from a below-baseline reset without a new scope. Repeated Start preserves the baseline.
- **Presentation:** Fixed row below the crowded title bar, outside card/paging rebuilds. First values snap; confirmed increases ease/jitter briefly and respect Windows animation preferences. Minimize hides usage rather than crowding existing controls. No per-card charges: response/shared-work counters cannot price individual spoken cards reasonably accurately.
- **Boundary:** Numeric/ownership/scope/closure/serialization and Python baseline/freshness/animation/startup paths are tested offline. Internal API discovery, actual live credit matching, appearance, resize and shutdown still require subsequent user-approved live testing. No automatic VSIX installation, live-chat restart, commit or push.

## 2026-12-23 - Target the approved main-chat VS instance instead of an Experimental-only bridge

- **Decision:** After explicit source-review approval, remove the bridge's Experimental-only runtime, manifest and debug-launch restrictions. A separate Experimental chat cannot measure this existing main chat. Retain explicit pointer/chat/scope/process-creation/session validation, closure guards and numeric-only collection; missing or mismatched ownership stays inactive.
- **Installation boundary:** Use only the approved installation's VSIXInstaller with one verified installation ID. First installation requires closing/reopening affected VS instances; background package loading is not supported hot installation. Do not inject assemblies, edit registration, close other work or force-install. Re-pin the reopened process and verify the restored chat before a new live-scope baseline.
- **Verification:** Applied-source IDE build and all 53 collector tests pass. These establish neither successful installation nor live internal-API/credit matching. Installation remains pending; the quiet-input check refused opening installer help while the person was active, so no UI was launched.

## 2026-12-23 - Replace the installation-dependent cost preview with optional current-response UIA

- **Decision:** The user withdrew the requirement for an independently installed bridge and selected the existing Usage Meter thunderbolt value (1.8), not its Session cost (761.7). Mirror that displayed response metric without installing anything; hide the row when its source is unavailable. The prior VSIX is not used or required.
- **Source boundary:** Verified public UIA exposes the value beneath CopilotUsageMeterPanel, so Meter remains an optional dependency. UIA does not independently identify a main-chat GUID. Pin the intended VS process and display this live conversation's chat; switching displayed chats can change the response metric.
- **Runtime choice:** Fresh bounded probes off Tk's thread rather than a long-held element observer, which ended early during testing. Match the unique visible numeric text against the latest response chart entry; reset on a new response and never subtract a session baseline or assign spoken-card charges. An anonymous kill-on-close job owns only the probe process.
- **Validation boundary:** Offline selection, metadata/freshness, timeout/owned cleanup and GUI isolation checks do not prove continuous live updates or manual appearance. Source review approval precedes applying this prototype and starting its live preview; no VSIX, installation, commit or push is implicit.

## 2026-12-24 - Distinguish last-seen usage from fresh readings and test UIA events first

- **Decision:** Keep cached polling pending verified event delivery. The numeric control has no Text pattern; a successful Name subscription with an unchanged value over 30 seconds proves subscription setup only, not change-event reliability. Extend the existing read-only observer with opt-in Events mode rather than add a second observer. Native C# callbacks avoid PowerShell runspace callbacks on UIA threads, and record numeric values/event kinds only.
- **Approved behavior, drafted for review:** Temporary timeout/helper/UIA failures retain the last good value in memory, dimmed with its original last-seen age. Fresh unchanged reads refresh that age. Missing/hidden/ambiguous controls, malformed configuration and changed scope/owner clear it; recheck identity after a timed-out probe. No fabricated zero, timestamp refresh on failure, baseline subtraction or durable stale cache.
- **Boundary:** The event collector's offline filtering test and a 30-second live subscription probe pass; no changing-value event was observed. The draft passes 26 reader tests, 28 usage tests and 31 selection assertions. Skill-source application awaits unified-diff approval; stale appearance/recovery remains untested live. No microphone, UI input, installation, commit or push occurred.
- **Application follow-up (2026-12-24):** User approved the unified patch; all eight applied source files matched reviewed hashes, and all focused tests passed again. Related changes remain together in unreleased v6; the generated index is UpToDate. Installed copies are unchanged, stale UI recovery remains untested live, and no restart, installation, commit or push is implicit.

## 2026-12-24 - Portable per-user source discovery and actionable approved setup

- **Decision:** Default new source checkouts to `%USERPROFILE%\.copilot\toolkits\Visual-Studio-Copilot-Skills`, alongside the existing toolkit clones. Preserve valid recorded developer checkouts and their origins; keep `skills-source.json` machine-local. A bundled read-only resolver reports missing/stale source and rejects conflicts; explicit `-Clone` is used only after setup approval. Reuse the existing installer for skill copying and toolkit clone/update/build.
- **Decision:** Graph Bootstrap stores literal profile-relative wrapper references while resolving/checking the real path on each machine. Existing projects need Bootstrap again; a portable-only correction to this repo's tracked instructions is proposed separately from pre-existing generated changes, with no hand-edited version marker.
- **Rationale:** Another person's checkout/profile path is neither configuration nor a useful failure message. Missing components must name expected locations and unavailable functionality, explain setup, ask permission, and provide runnable manual commands/fallbacks if declined. Approved setup is verified before resuming the task.
- **Alternatives rejected:** Do not silently migrate dirty repos, duplicate toolkit cloning/build logic, require the person to supply known official URLs/default folders, or install dependencies merely because an unrelated task needs them.
- **Validation boundary:** Focused offline fixtures exercise different profiles/spaces, stale/malformed records, origin conflicts, local clone failure/idempotency, dirty-checkout preservation and portable wrapper generation. They do not establish first-install GitHub access, actual toolkit builds on another machine or fresh-chat adherence to setup prompts. Application, installation, Bootstrap, commit and push require their respective approvals.
- **Application follow-up:** The user approved review and commit. Apply the reviewed source/README changes, preserving the existing generated-instruction modification outside the commit; a portable-only exception there still requires explicit approval. No installation, Bootstrap or push is included.

## 2026-12-24 - Keep pickup order separate from transcript chronology

- **Decision:** Persist only stable `turnUtc#occurrence` IDs, pickup UTC and a monotonic pickup sequence in `picked-up.jsonl`. Filter cancellations, persist or deduplicate all delivered records, and only then advance `handled.txt`; replay after an append/marker crash preserves the prior pickup event. The pill applies a display-only projection that places picked-up user cards at their pickup time in the conversation sequence, with pickup order breaking ties, without rewriting source rows or timestamps.
- **Paging and lifecycle:** Freeze the current display-item order while an older page is open, append new items after that snapshot, and archive/reset the sidecar with the conversation files. Cancelled turns remain chronological, are never entered in the pickup ledger, and retain their cancellation state.
- **Rationale:** Rewriting transcript timestamps or rows would damage source chronology and labels. A small metadata ledger supports restart-safe pickup ordering without copying conversation text.
- **Validation boundary:** Offline tests cover cancellation, append-before-marker retry, failed ledger append, display ordering, paging freeze and clean-start/`-Clear` lifecycle. No live window interaction is required or included.

## 2026-12-26 - Bound speech diagnostics and cleanup without exposing reply prefixes

- **Decision:** Omit oversized diagnostic captures rather than truncate them before full-reply redaction. Keep per-attempt capture streams in the child, not parent asynchronous pipe readers. Bound speaker termination waits and release/dispose the speech mutex in an outer cleanup `finally`; preserve ownership records when termination fails.
- **Evidence:** A synthetic reply longer than 4000 characters leaked its prefix in the downloaded patch's diagnostic log. In-flight shutdown timed out intermittently; subsequent failures also exposed the fixture's ten-second compiler/readiness deadline and failure to track a child before refusing startup. The revised fixture allows twenty seconds for startup, retains diagnostics, collects the owned speaker before refusal, signals closure and bounds teardown. Not every earlier timeout is conclusively attributed to one cause.
- **Validation boundary:** AST-isolated tests cover oversized/quoted redaction, failure metadata, bounded termination, preserved ownership and mutex release on cleanup errors; complete non-speaking shutdown tests pass in two consecutive runs. Live audibility, window behavior and shared-machine stress are not established. All changes remain in the review draft pending approval.
- **Application follow-up:** User approved application; applied source matched the reviewed patch. The 8 diagnostic assertions and all 10 shutdown tests passed again; repository checker reports 0 FAIL and 2 existing WARN. Generated instructions were preserved, owned draft artifacts cleaned up, and installed copies remain unchanged. Commit, push and installation require separate approval.

## 2026-12-26 - The pill owns the speech process's mute state (live-chat v9)

- **Problem:** Windows remembers a per-app (`powershell.exe`) audio mute after the process exits. Live chat only called `SetMute` while the pill was or had just been muted, so a reply that ended muted left later replies and read-aloud silent.
- **Decision:** Apply the pill's mute state to every reply together with the volume. A muted child unmutes itself after speaking; closure and barge-in unmute before the speaker is stopped. This overrides a manual Volume mixer mute of Windows PowerShell; the pill's speaker button is the supported mute.
- **Evidence:** Reproduced live with v8 (mute during a reply, unmute, next reply silent). The draft restored audio, and after a muted draft reply the installed v8 reply was audible.

## 2026-12-26 - Clarify navigation cursor cleanup without a new runtime mechanism

- **Decision:** Reuse ui-interaction's shared quiet-wait, input-lock, indicator and conditional focus/pointer helpers. Navigation explicitly loads the relevant instructions and uses nested `finally` cleanup; a red-dot wrapper alone does not provide those guards or restore pointer position.
- **Limits:** `Restored` verifies foreground/focus, not the separate pointer result. The cursor-session helper distinguishes kinds, not process creation identities; callers must not infer ownership from an existing same-kind indicator or clear another run's session. Missing/blocked protection is reported, never silently replaced with unguarded input.
- **Rationale:** A separate navigation cursor or changes to unrelated live-chat UI actions would duplicate existing mechanisms. Instruction clarification preserves helper behavior and user-input-wins safeguards; runtime ownership redesign is outside this batch.
- **Validation boundary:** Offline repository checks only. These do not establish fresh-chat adherence, visible indicator behavior or live focus restoration. Installation, live testing, commit and push require separate approval.

## 2026-12-26 - Chat history outside the database is read by the toolkit, not by the skill

- **Decision:** vs-chat-history keeps using only the `chathistory` CLI; the toolkit (`VERSION` 3) reads `session-state` folders for chats missing from `session-store.db`. Live chat recall stays the one direct log read.
- **Rationale:** One capped, tested reader keeps the confidentiality limits in one place. Usage and credits stay database-only because the log figures have not been verified against the chat footer.
- **Details:** VsChatHistoryToolkit `docs/DESIGN_DECISIONS.md` and `docs/CLI_CONTRACT.md`.

## 2026-12-26 - Usage of session-state-only chats is reported from their logs (vs-chat-history v17)

- **Decision:** With toolkit `VERSION` 4, usage, statistics and files include chats recorded only in logs. This reverses the database-only rule for usage above. The skill reports compaction and unattributed usage separately.
- **Rationale:** Log figures matched the database and an independent count of the logs. Their relation to the chat footer is still unverified, and the skill does not convert `nano_aiu` to credits.

## 2026-12-26 - Chat history is a diagnostic read for agent-orchestrator, not the default fallback (v54)

- **Decision:** The mailbox stays first and the UI watcher and transcript stay the normal fallback. `Get-AgentHistoryStatus.ps1` is for a silent or unreadable agent.
- **Rationale:** In one measured live run the history gave the same reply, saw completion within 2 s of the watcher and was not smaller than the watcher plus the last two messages. It does show which tool is running. The log format is internal to Visual Studio.

## 2026-12-28 - Docs-only reliability rules from an agent's observed issues (ui-interaction v34, vs-chat-history v18, agent-orchestrator v56, ui-map v2)

- **Decision:** Added a busy/hung/failed classification (ui-interaction), a handover record template (vs-chat-history), Git staged-set and exit-code/remote-state rules (agent-orchestrator) and alternate-route/selector notes (ui-map). No toolkit change; a log-tail helper was not added.
- **Rationale:** The toolkit already had bounded defaults, elapsed times and window-not-responding, and the scripts already open logs with shared read; the gaps were guidance. Selectors and gotchas go in the edge's action JSON because the schema has no notes field.

## 2026-12-28 - Live chat stops on recognized-speech inactivity, with total duration opt-in

- **Decision:** The listener defaults to stopping after one hour without nonempty recognized user speech; `-MaxSeconds` is disabled by default and remains available as an explicit total-session cap. Heartbeats, worker loading/recovery and recent agent-voice echo do not reset inactivity. Terminal listener outcomes are shown in the pill and returned explicitly by the waiter; notices are serialized through the existing speech lock.
- **Rationale:** A fixed elapsed-session cap can stop an actively used conversation, while a speech-inactivity limit preserves the intended unattended-session protection. Explicit terminal states distinguish recoverable audio stalls from worker/listener failure and prevent a waiter from appearing to continue after its listener stopped.
- **Validation boundary:** Focused offline setup, waiter/cancellation and shutdown suites passed. Assistant-echo filtering is heuristic; real microphone echo and audible terminal notices were not tested. No installation, commit or push occurred.

## 2026-12-28: live-chat v12 treats a reused PID as a stale record

- **Decision:** When a recorded PID now has a different process start time, the record is stale: the new process is ignored and never terminated, and shutdown completes. A matching start time in another Windows session, or a record pointing at another conversation folder, remains an error. This reverses the earlier rule that a reused PID is an explicit error.
- **Rationale:** A different start time proves the recorded process has exited, so failing left Stop permanently "incomplete" after a restart without protecting anything.

## 2026-12-28: live-chat v13 reports when the agent was last seen, not its state

- **Decision:** The waiter and the agent's own spoken replies write `agent-seen.txt`; after 30 s without either, the pill title says "agent seen N ago". The acknowledger's automatic reply does not count.
- **Rationale:** The files cannot tell a busy agent from one whose turn has ended, so only the elapsed time is claimed. The waiting count is hidden meanwhile because both do not fit in the title.

## 2026-12-28: live-chat v15 does not look busy when nobody is picking up

- **Decision:** While the agent has not been seen for 30 s, an unanswered sentence shows "Not picked up" with no Thinking or Working card, and the automatic reply says to type in the chat. The automatic reply never counts as agent progress. The 30 s threshold stays.
- **Rationale:** Live testing showed "Noted" followed by "Working" after the agent's turn had ended. Speech cannot wake the agent, and a shorter threshold would flag ordinary long steps.

## 2026-12-28: ui-interaction v35, faster search and a pattern-only click

- **Decision:** Use find-first or find-all when a control's name is known. The toolkit's filtered inspect reads name and type for every node and full details only for returned nodes. `click --background true` presses through a UI Automation pattern only, is opt-in, and needs the `ui.click.background.v1` capability; it keeps the same quiet-keyboard rules as a normal click.
- **Rationale:** Reading every property of every node was most of the search time. Small WPF and WinForms test apps took focus on all 12 successful pattern clicks, so the click cannot be called focus-free; its use is pressing hidden or minimized windows without moving the pointer.
- **Validation boundary:** Old and new filtered inspect gave identical output in 12 paired runs. Visual Studio and web pages were not tried with the new click.

## 2026-12-28: live-chat v16, taskbar button held by a separate window

- **Decision:** The pill stays borderless and never activates. A separate minimized, transparent window holds the taskbar button; a click on it is detected by polling, it is minimized again, and only then is the pill raised. An unpinned pill stays in front until another window is chosen.
- **Rationale:** An earlier attempt gave the pill itself a taskbar entry, which needed a caption and an activatable window and broke the no-focus rule. Raising the pill before minimizing the holder let the previous window cover it.
- **Validation boundary:** Tried first as a throwaway proof of concept, then in the pill; the user reported both work. Only the pin was taken from the stash, not its resize grips.

## 2026-12-29: ui-interaction v36 and ui-map v3, map first for every UI interaction

- **Decision:** Any UI interaction looks in ui-map first, saves verified screens and transitions while exploring, and corrects the map when the app has changed. This replaces the v32 limit to recurring or requested navigation.
- **Rationale:** The person asked for it, so controls are not rediscovered every time.
- **Trade-off:** One-off tasks now pay for a lookup and some writes. The speed effect has not been measured. The helper still has no command that lists apps or nodes.
- **Validation boundary:** Text change only; no agent has been run against the new wording.

## 2026-12-29: ui-map v4 list command, and read-only tasks save screens (ui-interaction v37)

- **Decision:** ui-map gains a list command (known apps, or one app's screens and selectors). A task that only reads still saves the screen before answering, unless the person says not to record.
- **Rationale:** In one Copilot run of v36 on Calculator (read-only), the agent looked in the map but saved nothing, and guessed three app IDs.
- **Validation boundary:** The list command is tested. The new wording has not been run by an agent. Why the agent skipped the save is inferred, not established.

## 2026-12-29: AgentCursor.ps1 parameter names are prefixed (ui-interaction v38)

- **Decision:** The script's parameters are named `$AgentCursorCli...`, with aliases for the former names.
- **Rationale:** Dot-sourcing creates them in the caller's scope. In one Copilot run, `$restore = Restore-AgentUserFocus` failed because `$Restore` was a switch; the restore ran but its result was lost.
- **Alternative rejected:** Removing the variables after loading would delete a caller's own variable of the same name.

## 2026-12-29 - vs-chat-history v19: refs and request breakdowns

- **Decision:** Document `refs` and the new `usage-breakdown` keys, and tell the agent that an empty `refs` result and `unknown` values are not evidence of absence.
- **Rationale:** Visual Studio stopped writing `session-store.db` on one machine (observed 2026-12-14), so these values come from session logs, where commit information is often missing.

## 2026-12-30: known reads run in one command (ui-interaction v39)

One read-only task took about 34 s as six separate steps, mostly the time between them; the same reads as one command took 3.6 s of command time (one run each). The skill now tells agents to combine known read-only calls. A toolkit `batch` command is designed in `docs/UI_BATCH_DESIGN.md` and waits for a measurement. Input is not combined, because the checks for the person's keyboard and mouse run between steps in the caller.

## 2026-12-30: gaps from the first trial of combined reads (ui-interaction v40, ui-map v5)

A fresh agent followed v39. A broad filter printed sidebar names, including project and account names, into its tool output; it guessed an `inspect` property name wrong; and saving to the map failed on JSON quoting. The skill now says to print only matches and lists the output fields. Windows PowerShell 5.1 drops the quotes in a JSON argument, and escaping them by hand still split a value with a space (tested), so the helper reads `@file`.

## 2026-12-30: live-chat v18 settings dialog hands choices over as small files

Decision: every setting that another process needs (pause, threshold, speed, acknowledge, microphone, voice) is a small file in the data folder; removing it means the default. Rationale: the listener, speaker and acknowledger are separate processes that already poll files, so no new channel is needed and each applies the choice at its own next safe point. The dialog is a child of the pill root, so a theme change recolours the root only: recolouring the dialog again mapped colours twice and hid its text. Alternatives rejected: a Whisper engine switch and a microphone self-test (no Whisper worker exists; the header bar shows the level), both kept on the roadmap. control.exe needs the full sapi.cpl path to open Speech Properties.
