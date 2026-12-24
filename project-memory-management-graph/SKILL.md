---
name: project-memory-management-graph
description: 'Manage persistent, low-token project memory (docs/CODE_SUMMARY.md, DESIGN_DECISIONS.md, PROJECT_STATE.md, ROADMAP.md) plus per-solution Roslyn-based code knowledge graphs, wired into copilot-instructions.md. For large/complex solutions. Use for: Begin Session (optional, cheap session-start readiness check), Bootstrap (start of session or first-time setup, builds full graphs), End Session (cheap snapshot, incremental graph update), Initialize (one-time setup creating local prompt files). Every invocation first runs a cheap version check against a per-project marker and offers to re-run Bootstrap if the skill has been updated since that project was last synced. Begin Session is not a substitute for Bootstrap or End Session. Scoped to the current project only; never creates a repo.'
---
# Project Memory Management (Graph-Enabled)

This skill has four workflows: **Begin Session** (optional, cheap session-start readiness
check), **Bootstrap** (start of session / first-time setup), **End Session** (end of session,
cheap snapshot), and **Initialize** (one-time project setup that wires this skill into a
project's own prompt files). Use Begin Session to explicitly force project memory inputs into
context at session start when auto-load may be inconsistent. Use Bootstrap when the core memory
and graph files do not exist yet, or when the user asks to (re)initialize project memory. Use
End Session at the close of a working session to record what happened. Use Initialize when the
user asks to set up this skill / project memory prompts in a new project. Begin Session is not
a substitute for Bootstrap or End Session.

This is the graph-enabled variant, intended for large/complex solutions. It does everything
the plain `project-memory-management` skill does, plus building and maintaining a Roslyn-based
code knowledge graph via the standalone `GraphTools` executables.

## Skill Version

This skill is versioned independently of any project it's used in, so that when the skill
itself gains/changes a workflow step (not just when GraphTools or project code changes), every
previously-set-up project can detect it's running against stale instructions and offer to
re-sync — without the user having to remember or manually redo anything per project.

- `CURRENT_SKILL_VERSION = 31`. Bump this integer whenever an edit to this SKILL.md file changes
  what Initialize, Bootstrap, End Session, or Begin Session actually *do* in a way that a
  project set up under the old version would benefit from or require re-running one of them to
  pick up (e.g.: a new step is added/removed from Bootstrap, Initialize's generated prompt file
  content changes, the `copilot-instructions.md` template content materially changes, a new
  output file is introduced, a workflow's trigger conditions change). Do NOT bump for
  wording-only clarifications, typo fixes, or comment changes that don't alter behavior.
- Each project this skill has been run against stores the version it was last synced at, as an
  HTML comment marker on the first line of the "Persistent Project Memory" section of that
  project's own `.github/copilot-instructions.md`:
  `<!-- project-memory-management-graph: skill-version=<N> -->`
  This is the only per-project storage this mechanism needs — no other file or location is used
  to track this. Never hand-edit this marker; only Bootstrap writes/refreshes it (see Bootstrap
  Step 6, which now also owns writing this marker as the first line of that section).
- Changelog (append one entry per version bump; never delete prior entries):
  - v31 - Bootstrap writes portable per-user toolkit references instead of the author's absolute paths.
    Resolve and verify the wrapper on the current machine before use; preserve literal profile
    expressions in generated instructions. Rerun Bootstrap to repair existing project snapshots.
  - v30 - Bootstrap adds a conditional UI-map lifecycle reminder to generated project instructions.
    It checks installed-skill availability once, keeps UI-map independent of Roslyn graphs,
    and leaves map queries, navigation and learning outside Bootstrap. Rerun Bootstrap to
    propagate the reminder to an existing project.
  - v1 — introduced this versioning/staleness-check mechanism (this entry itself). Projects
    with no marker at all (set up before v1 existed) are treated as version 0 — always stale.
  - v2 — GraphTools invocation now goes through `tools\Invoke-GraphTools.ps1` (a wrapper script
    inside the GraphTools repo) instead of calling `GraphTools.Builder.exe`/
    `GraphTools.Query.exe` directly. Rationale: a shell launched from Visual Studio can inherit
    a `DOTNET_ROOT` override pinned to VS's own bundled runtime, which hides the machine-wide
    net8.0 runtime GraphTools targets and makes the raw exe fail to launch even though nothing
    is actually broken. The wrapper clears that override before delegating to the real exe.
    Every command template in "GraphTools invocation", Bootstrap Step 9, and End Session Step 6
    changed to call the wrapper. Projects bootstrapped under v1 have stale
    `copilot-instructions.md` text pointing at the raw `.exe` paths and should re-run Bootstrap.
  - v3 — Begin Session gains a new Step 2a: a cheap, read-only graph-staleness check. If
    `docs/project-dependencies.json` exists, read its `CommitSha` field and compare it against
    the repo's live `git rev-parse HEAD`, then report plainly whether the graph matches, is
    behind, or predates commit-tracking (field missing/null). This is a report-only comparison —
    no diffing, no commit-distance calculation, no automatic rebuild or Bootstrap suggestion.
    Bootstrap and End Session are unaffected; they already regenerate/update the graph directly
    and don't need this comparison.
  - v4 — Step 2a's `CommitSha` mismatch case now gates instead of only reporting: on a mismatch,
    Begin Session asks (via the `ask_user` tool, same pattern as Workflow 0's version-staleness
    gate) whether to run Bootstrap now or continue as-is. Choosing Bootstrap runs it immediately,
    then Begin Session's remaining steps continue afterward (if Begin Session was the only thing
    requested); choosing to continue proceeds without rebuilding and does not ask again later in
    the same session. The match and unknown/missing `CommitSha` cases are unchanged — still
    report-only, no gate.
  - v5 — The "Key Flows" section is split out of `docs/CODE_SUMMARY.md` into its own dedicated
    file, `docs/KEY_FLOWS.md`. `docs/CODE_SUMMARY.md` now carries only a single pointer line to
    it. Bootstrap Step 2a creates `docs/KEY_FLOWS.md` (minimal header, empty entries are fine)
    when it doesn't yet exist, and migrates any existing "Key Flows" entries out of
    `docs/CODE_SUMMARY.md` on the next Bootstrap run for projects that predate this split. The
    migration is guarded to run only while `docs/CODE_SUMMARY.md` still contains a "Key Flows"
    section, so it is idempotent — once migrated and the section removed, re-running Bootstrap
    will not re-migrate or duplicate entries. Bootstrap's update-trigger bullet (Step 6) and End
    Session Step 3a now update `docs/KEY_FLOWS.md` directly instead of a section inside
    `docs/CODE_SUMMARY.md`. Begin Session's Step 2 existence checklist now also checks for
    `docs/KEY_FLOWS.md`. Projects bootstrapped before v5 should re-run Bootstrap to get their
    existing Key Flows entries migrated into the new file.
  - v6 — Added a new passive, user-controlled reference file, `docs/KNOWN_OPEN_FINDINGS.md`, for
    open/unresolved findings the user explicitly chooses not to act on immediately (see "Known
    open findings capture" below). Copilot never adds, edits, or removes entries without the
    user explicitly asking to — this is not a Copilot-driven mechanism, unlike the other
    docs/*.md files. Begin Session's Step 2 existence checklist now also checks for this file,
    and Step 3 mentions the open-finding count briefly if the file exists and has entries. End
    Session gains a new step asking the user directly whether anything from the session should
    be added to it; entries are only added on explicit confirmation. The one proactive behavior
    allowed is recurrence flagging: if a session issue resembles an existing entry, Copilot may
    suggest addressing it now, but must never update, resolve, or otherwise act on the entry
    without explicit user direction. Like `docs/domain-lookup-patterns.md`, this file is never
    created as an empty placeholder during Bootstrap — it only comes into existence the first
    time the user explicitly asks to add something.
  - v7 — "Adding an entry" for `docs/KNOWN_OPEN_FINDINGS.md` now requires a similarity check
    before adding: if the file already exists, Copilot reads it and checks whether the new item
    resembles an existing entry, then asks the user directly rather than deciding on its own
    whether it's the same issue recurring or something new. Confirmed recurrences update the
    existing entry's last-seen date and occurrence count in place instead of creating a
    duplicate; anything else (or no confirmation) is added as a new entry. The "Core rule" bullet
    is clarified to call out this similarity check as the one exception to "never decide on your
    own" — Copilot may surface a possible match, but the same-issue-vs-new-issue classification
    is always the user's call.
  - v8 — Added "docs-only mode" to Bootstrap for repos with no C# solution to build a graph from
    (e.g., a repo containing only documentation/markdown, no `.sln`/`.slnx` anywhere). A new
    Step 0a detects this early (as part of repo-root/path resolution) by finding all `.sln`/`.slnx`
    files anywhere in the repo. If none are found, the rest of that Bootstrap run skips Step 9
    (graph build) and any GraphTools invocation entirely, `docs/CODE_SUMMARY.md` replaces its
    Mermaid dependency graph/symbol index/Key Flows pointer with a short note that no C# solution
    was detected, and `docs/KEY_FLOWS.md` is not created (even as an empty placeholder) since
    there's no code to trace flows through. If solutions are found, Step 0a also guards against a
    stray sample/reference solution (e.g., `examples\SampleApp.sln`) being mistaken for the repo's
    real code or, conversely, causing a docs-only repo to be misclassified: if every found
    solution's path contains a suspicious keyword (`sample`, `example`, `test`, `fixture`, `demo`,
    `playground`), Copilot asks the user whether to use that solution or treat the repo as
    docs-only, instead of silently guessing either way; if at least one found solution's path has
    no such keyword, it's used normally without asking. The other four memory files
    (`docs/PROJECT_STATE.md`, `DESIGN_DECISIONS.md`, `ROADMAP.md`, `domain-lookup-patterns.md`)
    and `docs/KNOWN_OPEN_FINDINGS.md` are unaffected. Step 12's final report now states explicitly
    when docs-only mode was detected and the graph build was skipped, so it reads as expected
    behavior rather than an incomplete or failed run. Begin Session, End Session, and Workflow 0
    needed no changes — their existing conditional handling of missing graph files already
    behaves correctly here, since the graph simply never exists in this mode.
  - v9 — Added the "Regression Auditor Protocol" section: a continuous code-review discipline
    (Pre-Build Decomposition, Regression Audit via an independent subagent, Recurrence
    Escalation, Quality Bar Anchoring, a no-confidence-language reporting rule, and a
    session-scoped opt-out that by default suspends both the audit and pre-build decomposition
    together for POC/throwaway work) that applies whenever Copilot makes code changes in a
    project using this skill. Ported from a parallel Android Studio/Gemini setup, where this
    pattern was validated across three real parts of a real feature (with two follow-up fixes
    already applied there) before being ported here. This protocol lives in this skill (rather
    than as a separate mechanism) for the same reason `docs/KNOWN_OPEN_FINDINGS.md` does: it
    benefits from this skill's existing versioning/Bootstrap propagation. It is intentionally
    NOT wired into Begin Session, Bootstrap, or End Session's steps — it applies continuously
    during active code-change work within a session, not at session-start/end checkpoints, and
    needs no file-existence checks or new files of its own.
  - v10 — Initialize gains a new step that writes a "session-start auto-invocation hook" bullet
    into the target project's `.github/copilot-instructions.md` "Project Guidelines" section:
    an instruction telling Copilot to automatically invoke this skill's Begin Session step on the
    very first user message of a new chat session (skippable only for clearly self-contained,
    codebase-unrelated first prompts), without asking for confirmation each time. Previously this
    block was hand-added per project outside of any workflow; it is now part of what Initialize
    does automatically so every project gets it consistently and it's covered by this skill's own
    versioning/staleness-check mechanism going forward. The step is idempotent (it searches for an
    existing block containing the phrase "Begin Session step" first and leaves the file alone if
    found) and gates the actual write behind an explicit `ask_user` confirmation, since it changes
    Copilot's autonomous behavior for every future session in the project, not just docs content.
    Workflow 0's Step 3 guidance is also broadened: a changelog entry that says Initialize itself
    gained/changed a step (not only "prompt-file templates changed") is now also a valid reason to
    suggest re-running Initialize on an already-bootstrapped, stale project — safe to do because
    Initialize's own steps (including this one) only add what's missing rather than overwriting.
    Bootstrap's other steps, Begin Session, and End Session are otherwise unchanged.
  - v11 — Added "Reduced Cadence Mode" as a third cadence option for the Regression Auditor
    Protocol (new Protocol 9), alongside the existing full protocol and the full session-scoped
    opt-out (Protocol 8). Under Reduced Cadence Mode, Protocol 2 (Pre-Build Decomposition) stays
    fully in effect — phases/parts are still proposed and confirmed before code is written — but
    Protocol 1 (Regression Audit) runs once at the end of each phase/increment instead of after
    every part within it; the audit itself is unchanged in rigor when it runs. Checkpoints are the
    phase boundaries already agreed during Protocol 2's decomposition, not redefined ad hoc; if
    phases weren't explicitly decomposed up front, this mode doesn't apply and full per-part
    cadence is used instead. It includes a de-escalation trigger: if a phase-end audit surfaces a
    real in-scope finding, Copilot reverts to full per-part cadence for the rest of the session and
    states this reversion explicitly in the report. Recurrence Escalation (Protocol 4) still
    applies, evaluated across phase-level audits when in this mode. Like the full opt-out, this
    mode is session-scoped by default (re-requested each session) unless the user explicitly asks
    to make it a persistent per-project default; it is distinct from the full opt-out and never
    suspends Protocol 1 or Protocol 2 entirely — only Protocol 1's checkpoint frequency changes,
    and Protocol 7's reporting/approval rules still apply in full. This mode arose from real
    friction on a live project (a user wanted decomposition discipline kept but found per-part
    audits too frequent/expensive for a long multi-part change) and has been used successfully at
    least once in practice there; the de-escalation trigger specifically has not yet been
    exercised/confirmed live, so treat it the same as v4's mismatch gate or v9's overall
    live-Copilot-VS test — used-but-not-fully-proven, tracked honestly rather than presented as
    fully validated.
  - v12 — Bootstrap gains a new Step 7a: when the target repo looks like a WinForms/WPF
    desktop application (any `.sln`/`.slnx` in the repo references a project with
    `<UseWindowsForms>true</UseWindowsForms>`, `<UseWPF>true</UseWPF>`, or an equivalent
    legacy WinForms/WPF project type/reference), add a bullet to the "Project Guidelines"
    section pointing at the separate `vs-debug` and `ui-navigation-orchestrator` skills for
    debugging and UI-navigation tasks in that project. Skipped entirely for non-UI targets —
    most Bootstrap targets are libraries/services, and the note would be noise for them.
    Idempotent: searches `.github/copilot-instructions.md` for an existing note mentioning
    `vs-debug` or `ui-navigation-orchestrator` (case-insensitive) first and leaves it alone
    if found, never duplicating it. No `ask_user` confirmation needed, unlike Initialize's
    v10 session-start hook step — this is a passive informational cross-reference, not a
    change to Copilot's autonomous behavior, consistent with how other doc cross-references
    (e.g. the `docs/KEY_FLOWS.md` pointer in `docs/CODE_SUMMARY.md`) are added without a
    per-add confirmation. Step 11's Project Guidelines merge-safety note now also covers this
    bullet.
  - v13 — Replaces the one-graph-per-repo convention with one slug-named graph and dependencies
    file per tracked solution, registers those files in the generated Persistent Project Memory
    instructions, and makes Bootstrap build/rename each solution's outputs sequentially. It
    documents Builder's fixed `project-dependencies.json` output-name gotcha and requires an
    immediate post-build rename in Bootstrap and End Session. Begin Session checks each
    registered dependencies file for `CommitSha`; graph queries search the current IDE solution
    first when that solution can be determined, then other registered graphs, labeling results
    and explicitly announcing before any search fallback when graph coverage is absent. The first
    v13 Bootstrap reports legacy/ad-hoc graph files as superseded and asks before deleting them.
    End Session updates only the current solution's graph (skipped, with an explicit message, if
    there is no registry yet). `docs/graph-viewer.html` is unchanged: its automatic load still
    looks for the legacy unqualified filenames, so slug-named pairs load only via its file picker
    or drag-and-drop. The rename workaround and multi-solution flow have not been exercised
    live, and current-solution detection depends on what Copilot can see; neither is presented
    as validated.
  - v14 — Ported from a parallel Android project's AGENTS.md; like v9, these changes have not
    been validated live in Copilot/Visual Studio. (1) New optional, user-curated
    `docs/FEATURE_CHECKLIST.md` (every place a new feature must be wired through), with a new
    "Feature checklist capture" section modeled on the other capture sections: Bootstrap and End
    Session never create or modify it, it exists only after the user explicitly asks, Begin
    Session Step 2 lists it as optional, and the Bootstrap Step 6 template gains one bullet to read
    it when planning or adding a feature. When it exists, Protocol 2's breakdown must include its
    items and Protocol 1's audit must check parity against it. (2) Protocols 1 and 7: every in-scope
    audit finding carries an effort/risk estimate; out-of-scope findings stay report-only. (3) Protocol 1 now states two audit scopes — per-part
    audits use baseline checks; the final audit re-checks those plus end-of-change-only checks
    (full build/test run, docs-sync verification, cross-cutting consistency) — and how that
    interacts with Protocols 8 and 9 (under Protocol 9 the last phase-end audit doubles as the
    final audit). (4) Protocol 7: approving the Protocol 2 plan is not approval
    of any audit fix; fixes are approved individually and the builder stops after the auditor
    reports. Because this changes the Persistent Project Memory template, Workflow 0 will flag
    already-bootstrapped projects as stale; they pick up the new template bullet on re-bootstrap.
  - v15 — Added reusable scripts: a new "Reusable scripts capture" section; one verbatim bullet in
    the Bootstrap Step 6 template (check `docs/SCRIPTS.md` before writing code for a repeatable
    mechanical step, run indexed scripts, save worthwhile working code to `scripts/agent/` and index
    it, tell the user); Begin Session reads `docs/SCRIPTS.md` when it exists and mentions the script
    count; new End Session Step 5a, a safety net that saves a missed script and does a light
    index-versus-folder consistency check. Unlike the other capture sections, saving a script is
    done by Copilot without asking first (the user is told and curates afterwards). Bootstrap never
    creates `scripts/agent/` or `docs/SCRIPTS.md`. Because this changes the Persistent Project
    Memory template, Workflow 0 will flag already-bootstrapped projects as stale; they pick up the
    new bullet on re-bootstrap. Partly validated in Keka: Test 1 saved a script as designed; Test 3
    exposed the near-copy problem fixed in v16.
  - v16 — The save rules now require every varying part of a script to be a parameter, and tell the
    agent to extend an existing reusable script with a backward-compatible parameter (its default
    keeps the current behaviour; index line and date updated; reported to the user) rather than save
    a near-copy. C# scripts skip `obj` and `bin` by default. Found in live tests of v15: a FIXME
    count was saved as a near-copy of a TODO count script. The Step 6 bullet carries these rules
    too, so Bootstrap must be re-run. Because this changes the Persistent Project Memory template,
    Workflow 0 will flag already-bootstrapped projects as stale; they pick up the new bullet on
    re-bootstrap. Validated in Keka: a later run extended an existing script with new switches
    rather than copying it. Test 4 then exposed the missing save-or-explain line fixed in v17.
  - v17 — End Session Step 5a now says why a qualifying script was not saved: when code passes the
    save test but is not saved, the End Session report gives one line with the reason. Found in a
    live test of v16, where a docs-size snippet was skipped without any explanation. The Step 5a
    wording changed, so projects bootstrapped at v16 are flagged stale; re-run Bootstrap to pick up
    the new version. Not yet validated live: the one-line reason for a non-save has not been seen in
    a run.
  - v18 — End Session Step 5a no longer skips a save silently when the task's file rules forbid
    project file changes (for example "do not change any project files"). The agent asks the user
    one question instead, and saves only if the user agrees. The Step 5a wording changed, so
    projects bootstrapped at v17 are flagged stale; re-run Bootstrap to pick up the new version. Not
    yet validated live: the ask-before-save branch has not run.
  - v19 — End Session Step 5a checks the task's file rules before any save or index-line change, not
    only before saving a script. The check now comes before the save instruction. A forbidden change
    is asked about first, which also covers adding a missing index line. The Step 5a wording
    changed, so projects bootstrapped at v18 are flagged stale; re-run Bootstrap to pick up the new
    version. Not yet validated live: the file-rule check before index changes has not run.
  - v20 — Bootstrap Step 6 now checks the copied "Reusable scripts" bullet after writing it,
    character for character, and corrects any difference. Found in a live run of v19, where
    Bootstrap dropped the final full stop and changed "your reply" to "the reply" even though the
    bullet was marked word for word. The Step 6 wording changed, so projects bootstrapped at v19 are
    flagged stale; re-run Bootstrap to pick up the new version. Tested in Keka and not sufficient:
    the instruction-only check did not stop wording drift. Superseded by v21.
  - v21 — Bootstrap verifies the "Reusable scripts" bullet with a string comparison it runs and
    reports, not by re-reading it, because a self-check by the model still let wording drift in v19
    and v20. Step 5a also requires every index row to be a complete five-column table row, so a
    stray or truncated row is reported. The Step 6 and Step 5a wording changed, so projects
    bootstrapped at v20 are flagged stale; re-run Bootstrap to pick up the new version. Validated in
    Keka: the string comparison matched exactly on the v21 Bootstrap run.
  - v22 — Keeps the scripts set small. The index date means the last time a script was run or
    changed. A task that runs a listed script updates its date, if its file rules allow editing
    docs/SCRIPTS.md. End Session Step 5b lists scripts whose date is more than 60 days old, skipping
    archived rows, and asks the user to keep, archive or delete each. Copilot never deletes a script
    or its row without the user's approval. The Step 6 bullet copied into projects changed, so
    projects bootstrapped at v21 are flagged stale; re-run Bootstrap to pick up the new version.
    Validated in Keka for the date rule (updated when permitted, left alone when forbidden) and Step
    5b (question, archive, skip), and on two later End Sessions, where the archived script was
    skipped.
  - v23 — Four fixes from live tests of v22. (1) Workflow 0 reads the version marker from the
    file on disk, not from instruction text already loaded into the chat: a loaded copy said 14
    while the file said 22, and Begin Session offered an unneeded Bootstrap. (2) Step 5a: the
    file rules that count are the ones the user gave for any task in this session; running End
    Session does not lift them. Adding a missing index line now asks first when those rules forbid
    changes, because v19's wording let the agent add one without asking. (3) The example rule is
    now "do not create, change or delete any file in this repository": in a .NET repo "do not
    change any project files" was read as `.csproj` files only. (4) Step 7 asks its Known Open
    Findings question on its own and never reports "no answer" as "nothing to add": in a live run
    the report said the question got no answer, but no question was shown. Workflow 0 and End
    Session wording changed, so projects bootstrapped at v22 are flagged stale; re-run Bootstrap to
    pick up the new version. Not yet validated live in Copilot/Visual Studio.
  - v24 — Bootstrap gains a new Step 7b: a passive pointer bullet in "Project Guidelines" for the
    separate `vs-chat-history` skill (search earlier Visual Studio Copilot Chat conversations on
    this machine). Unlike Step 7a it applies to every target, not only UI apps, because finding an
    earlier chat is useful in any project. Safeguards: it is added only when the skill is
    installed on this machine (`%USERPROFILE%\.copilot\skills\vs-chat-history\SKILL.md` exists; if
    that cannot be checked, the step is skipped), the bullet itself is conditional ("If the skill
    is installed ... Ignore this note if it is not") because `copilot-instructions.md` is
    committed and shared with people who may not have the skill, it is idempotent (an existing
    note mentioning `vs-chat-history`, case-insensitive, is left alone), and, like 7a, it needs
    no `ask_user` confirmation. Projects bootstrapped at v23 are flagged stale; re-run Bootstrap
    to pick up the note. Not yet validated live in Copilot/Visual Studio.
  - v25 — Optional read-aloud (text-to-speech) rule. Bootstrap gains a new Step 7c that writes one
    short, generic bullet into the regenerated "Persistent Project Memory" section (not into
    "Project Guidelines"): after "enable tts" / "start tts" the agent runs `Speak-Text.ps1` with a
    1-3 sentence spoken summary after each reply, until "disable tts" / "stop tts"; the mode applies
    to the current chat only. The section is overwritten on every run, so Step 7c rewrites the
    bullet every run (it is not an add-if-missing step like 7a/7b). The skill now ships
    `scripts\Speak-Text.ps1` (System.Speech, 64-bit Windows PowerShell or PowerShell 7; takes only
    `-Text`; it speaks with the system default voice configured in Windows and the skill never
    sets, selects or prefers a voice; it writes `NoVoice` and exits 2 when no voice is installed or
    the default voice cannot speak; it changes no registry, voice or setting), installed with the
    skill folder by `Install-Skills.ps1`.
    The bullet holds the script's absolute per-user installed path, confirmed with `Test-Path` like
    the GraphTools wrapper path; if the script is not installed the step is skipped and reported.
    No `ask_user` confirmation: nothing speaks until the user says "enable tts" or "start tts".
    Projects bootstrapped at v24 are flagged stale; re-run Bootstrap to pick up the bullet. Script
    tested with a spoken phrase and with the NoVoice paths simulated; the Bootstrap step is not yet
    validated live in Copilot/Visual Studio.
  - v26 — GraphTools is found at `%USERPROFILE%\.copilot\toolkits\GraphTools`, where
    `Install-Skills.ps1` clones and builds it, instead of the fixed `C:\MyFiles\Git\GraphTools`, and the
    skills repo clone is found through `%USERPROFILE%\.copilot\skills-source.json`. Every wrapper command
    template and the wrapper path Bootstrap Step 6 writes into the Persistent Project Memory section
    change accordingly, so projects bootstrapped at v25 (which hold the old path) are flagged stale;
    re-run Bootstrap to pick up the new path. Workflow 0's installed-skill update check gains a toolkit
    check (a missing, unbuilt or outdated GraphTools is reported and can be fixed through
    `Install-Skills.ps1`). Needs the `Install-Skills.ps1` from the same change. Not yet validated live
    in Copilot/Visual Studio.
  - v27 — The read-aloud (TTS) rules moved into their own small skill, `read-aloud`, which owns
    `Speak-Text.ps1` (now with optional ducking of other applications' audio) and is triggered by the
    phrases "enable tts" / "start tts" in any project, bootstrapped or not. Bootstrap Step 7c no
    longer writes the rules or the script's absolute path into the Persistent Project Memory section:
    it writes one short pointer bullet telling the agent to invoke the `read-aloud` skill on those
    phrases, and only when `%USERPROFILE%\.copilot\skills\read-aloud\SKILL.md` exists. This skill's own
    `scripts\Speak-Text.ps1` is now a thin forwarder to the `read-aloud` copy, so bullets written by
    v25 and v26 keep working until the project is re-bootstrapped. Projects bootstrapped at v26 are
    flagged stale; re-run Bootstrap to pick up the pointer bullet. Not yet validated live in
    Copilot/Visual Studio.
  - v28 - Generated read-aloud pointers delegate ready-handoff timing to that skill instead of
    prescribing speech after replies; enabled push precedes enabled TTS and the ready handoff.
    Existing projects can rerun Bootstrap to replace the older pointer wording.
  - v29 - Graph query guidance recognizes all owning projects of linked/shared source symbols
    and explains that project listings match any owner while the legacy project field is only
    the first owner.

**Before finishing any edit to this file that changes what a workflow does: did you bump
`CURRENT_SKILL_VERSION` and add a changelog entry above? If unsure, re-read the criteria above
before finishing.**

## Workflow 0: Version Check (runs automatically, first, for every workflow invocation)

Before running Begin Session, Bootstrap, End Session, or Initialize, always do this cheap check
first — it applies uniformly to all four, including Initialize itself (e.g. a first-time setup
should never be "stale," but should still record the current version).

### Installed-skill update check (once per session, before the steps below)

This is separate from the per-project marker check below: it asks whether this skill's own
installed copy is behind the skills repo. Run it **once**, the first time any workflow of this
skill is invoked in a session, not again for later workflows in the same session. Changing this
section does not by itself require a `CURRENT_SKILL_VERSION` bump: it does not change what a
project's docs or `copilot-instructions.md` contain.

1. Find the repo clone: read `skillsRepo` from `%USERPROFILE%\.copilot\skills-source.json`, which
   `Install-Skills.ps1` writes:
   `(Get-Content "$env:USERPROFILE\.copilot\skills-source.json" -Raw | ConvertFrom-Json).skillsRepo`.
   Call it `<skills repo>` below. If the record is missing/stale, use `install-skills`' read-only
   source discovery: its defined default is `%USERPROFILE%\.copilot\toolkits\Visual-Studio-Copilot-Skills`,
   not a path copied from another machine. Reuse a verified existing checkout; if absent, explain
   that skill/toolkit updates cannot be checked, give the expected path and offer setup with
   permission before clone/update/build/install. If declined, provide applicable manual commands
   through that workflow and skip this update check (including step 6), continuing only workflows
   whose dependencies are available. Do not create a project repository or silently install.
2. Check GitHub: `git -C "<skills repo>" fetch --quiet origin`. This
   changes no working file. If it fails (offline, no upstream), say once that GitHub could not
   be checked and continue with the clone alone.
3. Read this skill's entry from the repo's small `skills-index.json` (about 2 KB), not from the
   whole `SKILL.md` (which can be over 100 KB). The repo version is the higher `version` of the
   two copies below, and its `whatsNew` is the change to report. Keep only the printed `version`
   and `whatsNew`:
   - GitHub's copy (skip if the fetch failed): `(git -C "<skills repo>" show "@{u}:skills-index.json" | Out-String | ConvertFrom-Json).skills.'project-memory-management-graph'`
   - The clone's copy: `(Get-Content "<skills repo>\skills-index.json" -Raw | ConvertFrom-Json).skills.'project-memory-management-graph'`
   - If neither can be read (a repo from before the index existed), read only the version line,
     never the whole file: `Select-String -Path "<skills repo>\project-memory-management-graph\SKILL.md" -Pattern 'CURRENT_SKILL_VERSION\s*=\s*\d+' | Select-Object -First 1`.
4. Compare the repo version to this file's own `CURRENT_SKILL_VERSION`. If equal, continue
   silently.
5. If the repo's version is higher: tell the user what's new (the index's `whatsNew` line; if more than one version behind, say how
   many and offer to list the older changelog entries) and whether the newer version is only on GitHub (clone not pulled
   yet) or already in the clone. Ask via `ask_user` whether to update now. On yes, run
   `& "<skills repo>\Install-Skills.ps1" -Remote -Force`: it pulls the
   clone (fast-forward only, never when tracked files have uncommitted changes), installs every
   changed skill, and clones, updates and builds the toolkits; tell the user the new text applies
   from a new chat session, and continue the
   requested workflow with the current copy. On no, continue and do not ask again in this
   session.
6. Toolkit check (also when the versions match). Skip it if step 5 just ran the installer
   successfully. Run this read-only command, which changes nothing:
   `& "<skills repo>\Install-Skills.ps1" -Check -Remote -MaxAgeHours 6 | Select-String '^TOOLKIT: GraphTools '`
   and act on the status word in the line:
   - `UpToDate`: continue silently.
   - `NotInstalled`, `NeedsBuild` or `Behind`: tell the user what the line says and ask via
     `ask_user` whether to run `& "<skills repo>\Install-Skills.ps1" -Remote -Force` (it clones or
     fast-forwards GraphTools and builds it, about a minute, and also installs changed skills). On
     yes, run it and check the exit code. On no, continue only if the wrapper exists
     (`Behind` works with the installed build); otherwise a workflow that needs the graph cannot
     run (Begin Session's file checks still can).
   - `Diverged` or `NotAClone`: report the conflicting toolkit path and explain that automatic
     setup cannot overwrite it; ask about a safe user-chosen resolution and otherwise change
     nothing. Continue only if the wrapper exists, or use the explicit normal-search fallback.
   - `NoDotnetSdk` or `NoGit`: identify the prerequisite and give its official setup page
     (`https://dotnet.microsoft.com/download` for SDK 8 or later; `https://git-scm.com/download/win`
     for Git), plus the verified installer command to rerun afterwards. Never claim readiness
     or install prerequisites without permission; continue only available workflows/fallbacks.
   - No `TOOLKIT:` line (an older installer): explain the limitation and offer the `install-skills`
     update workflow with permission; provide manual commands if declined. Continue only if the
     wrapper exists, otherwise explain and use the documented fallback.
   Do not ask again in this session after a decline. After approved setup, recheck readiness
   before resuming the original graph-dependent task.

### Steps (per-project marker check)

1. Resolve the repo root (see "Path resolution" above) and check whether
   `.github/copilot-instructions.md` exists.
   - If it does not exist (true first-time use), there is nothing to check yet — skip silently
     and proceed with whatever workflow was requested (this is normal for a first Initialize or
     first Bootstrap run).

2. If it exists, read it from disk with a direct file read (`get_file`, or `Get-Content` in a
   terminal) and look for the marker
   `<!-- project-memory-management-graph: skill-version=<N> -->` as the first line of the
   "Persistent Project Memory" section. Do not take the version from instruction text already
   loaded into the chat: that copy can be older than the file on disk. When you report a stale
   version, quote the marker line and the path you read it from.
   - If the section exists but the marker is missing, treat the stored version as `0`.
   - If the section doesn't exist at all, treat the stored version as `0`.

3. Compare the stored version to `CURRENT_SKILL_VERSION` (defined above).
   - If stored version `== CURRENT_SKILL_VERSION`, proceed silently with the originally
     requested workflow — do not mention anything to the user.
   - If stored version `< CURRENT_SKILL_VERSION`, the project is stale. Tell the user plainly:
     the project was last synced at skill version `<stored>`, the skill is now at
     `<CURRENT_SKILL_VERSION>`, and list the changelog entries strictly after `<stored>` up to
     current so they know what changed and why it matters. Then ask (via the `ask_user` tool,
     not free text) whether to run Bootstrap now to re-sync before continuing. Recommended
     choice: re-run Bootstrap (it fully regenerates the "Persistent Project Memory" section,
     including the version marker, and is idempotent/merge-safe for the four memory docs per
     its own rules) — only suggest also re-running Initialize if a changelog entry between
     `<stored>` and current explicitly says the prompt-file templates changed, or that Initialize
     itself gained/changed a step (e.g. v10's session-start hook block). Re-running Initialize in
     that case is safe even on an already-initialized project: Initialize's own steps only add
     what's missing (searching for existing content first) rather than overwriting.
   - If the user confirms, run Bootstrap (and Initialize too, only if indicated) now, then
     continue with whatever workflow was originally requested (unless the originally requested
     workflow *was* Bootstrap, in which case it has now already run — don't run it twice).
   - If the user declines, proceed with the originally requested workflow as-is without
     upgrading — do not force the upgrade, and do not ask again later in the same session for
     the same project.

4. This check must stay cheap: a single file read plus a string/regex comparison — no codebase
   scanning, no GraphTools invocation, regardless of outcome. (The once-per-session installed-skill
   update check above adds one `git fetch` and is the only exception.)

## Scope restriction (applies to all workflows)

- Never create a new repository, anywhere, under any circumstance.
- Never read from, write to, or delete any file or folder outside of: (a) the current
  project's own folder, or (b) this skill's own folder under the personal skills directory
  (`~/.copilot/skills/project-memory-management-graph/`), or (c) the GraphTools install
  location (`%USERPROFILE%\.copilot\toolkits\GraphTools\`), and only to invoke its executables — never to modify
  files inside it, or (d) the skills repo clone `<skills repo>` (read from `%USERPROFILE%\.copilot\skills-source.json`),
  only for the installed-skill update check in Workflow 0 (`git fetch`, `git show`, and running
  its `Install-Skills.ps1` after the user agrees) — never to edit files inside it, or (e) a
  read-only existence check of `%USERPROFILE%\.copilot\skills\ui-map\SKILL.md` for Bootstrap's
  optional pointer. This exception does not permit reading map data or executing UI actions.
- If a step would require touching a path outside this scope, stop and ask the user first
  instead of proceeding.

## Path resolution (applies to all workflows)

- All paths referenced in this skill (`docs/`, `.github/copilot-instructions.md`,
  `.github/prompts/`, `full-graph.<slug>.json`, `project-dependencies.<slug>.json`) are relative to the
  **repository root** — the folder containing the `.git` directory, or, if `.git` isn't
  visible/accessible, the folder containing the top-level `.sln`/`.slnx` file.
- Do NOT resolve these paths relative to the currently active/focused project's own subfolder.
  This matters especially for solutions with a nested layout (e.g. `RepoRoot/RepoRoot/*.csproj`),
  where the repo root and an individual project folder can easily be confused.
- Before any file operation, resolve the repo root to an ABSOLUTE path using a terminal command
  (e.g. `git rev-parse --show-toplevel`, or, if `.git` isn't available, locate the parent folder
  of the top-level `.sln`/`.slnx` file). Do this once at the start of the workflow.
- Always pass the resulting ABSOLUTE path to file read/write tools and to GraphTools' `--solution`,
  `--output`, and `--graph` arguments. Do NOT pass paths relative to the solution/workspace
  directory — this differs from the repo root in nested layouts and will silently write to the
  wrong location without erroring.
- Before writing any file, state the resolved absolute path you are about to write to, so the
  user can confirm it is correct before the write happens.

## GraphTools invocation (applies to Bootstrap and End Session)

- GraphTools is installed on this machine by `Install-Skills.ps1`, which clones and builds it at
  `%USERPROFILE%\.copilot\toolkits\GraphTools`. Resolve this to the current user's absolute path
  for tool execution, existence checks and navigation links. Generated repository instructions
  must instead retain the literal `$env:USERPROFILE` expression (or `%USERPROFILE%` in prose),
  never the author's expanded profile path. Source checkout discovery uses the current machine's
  local `skills-source.json`; do not copy its absolute path into project instructions.
- GraphTools must be invoked through its wrapper script, not the raw executables directly:
  - `& "$env:USERPROFILE\.copilot\toolkits\GraphTools\tools\Invoke-GraphTools.ps1" -Tool Builder -- <args>`
  - `& "$env:USERPROFILE\.copilot\toolkits\GraphTools\tools\Invoke-GraphTools.ps1" -Tool Query -- <args>`
  - The wrapper clears any inherited `DOTNET_ROOT` environment variable before invoking the
    real exe underneath (`GraphTools.Builder\bin\Debug\net8.0\GraphTools.Builder.exe` /
    `GraphTools.Query\bin\Debug\net8.0\GraphTools.Query.exe`). This works around a real failure
    mode where a shell launched from Visual Studio (Insiders) inherits a `DOTNET_ROOT` override
    pinned to VS's own bundled runtime, which hides the machine-wide net8.0 runtime GraphTools
    targets and makes the raw `.exe` fail to launch even though nothing is actually wrong with
    it. Always use the wrapper — never call `GraphTools.Builder.exe`/`GraphTools.Query.exe`
  directly, even if it seems to work in a given session.

### Per-solution file naming and collision handling

- Every tracked solution gets `docs/full-graph.<slug>.json` and
  `docs/project-dependencies.<slug>.json`, regardless of how many solutions the repo contains.
  The slug is the solution filename without its extension, lowercased, with every character
  outside `[a-z0-9]` replaced by `-`, repeated hyphens collapsed, and leading/trailing hyphens
  trimmed. For example, `Contoso.Metering.FirmwareTool.sln` becomes
  `contoso-metering-firmwaretool`.
- Before building, calculate slugs for all tracked solutions. If two tracked solutions produce
  the same slug, ask the user how to distinguish them; never guess or build either under a
  colliding filename until resolved.
- **Known Builder gotcha:** Builder writes `project-dependencies.json` next to the `--output`
  graph file using that fixed name, regardless of the `--output` filename. Only after Builder
  exits successfully, rename that generated file to `project-dependencies.<slug>.json`. If the
  expected `project-dependencies.json` is missing, report that and do not guess at or rename any
  other file. This is unconditional, including a single-solution repo, and applies after every
  Bootstrap and End Session invocation before any next build.

- The per-solution graph/dependencies files live inside `docs/`, alongside the memory markdown
  files — this keeps all Copilot inputs in one place.
- Before running the wrapper, confirm both it and the underlying exe it targets exist at the
  paths above; if either is missing, stop and tell the user rather than attempting to build or
  locate it yourself (the toolkit check in Workflow 0 explains how `Install-Skills.ps1` repairs it).
- Print the exact command being run (with resolved absolute paths) before executing it, and
  report the wall-clock time taken and the resulting node/edge counts afterward.
- If the wrapper/exe exits with a non-zero exit code or prints an error, stop and report the
  full error to the user — do not treat a partial/failed graph as success, and do not retry
  automatically.
- To check whether a registered `docs/full-graph.<slug>.json` exists before querying it, do NOT use `file_search`
  or any filename-index/workspace search tool as the existence check — an empty result from
  those tools is not reliable evidence of absence (the file can be excluded from search
  indexing, or the query string may not match how the tool tokenizes paths). Instead, confirm
  existence with a direct file read (`get_file`) or a terminal existence check (e.g.
  `Test-Path`), or simply invoke the Query wrapper directly and treat a file-not-found error
  from the tool itself as the existence signal. If any document already read this session
  (e.g. `docs/PROJECT_STATE.md`) states the graph was recently built or rebuilt, that is
  stronger evidence than an ambiguous or empty search result — do not fall back to search/grep
  tools without first reconciling that contradiction.

### GraphTools Query usage (for on-demand graph lookups, not just Bootstrap/End Session)

Use these whenever the Persistent Project Memory rule above says to prefer the graph over a
general search tool:

```
& "$env:USERPROFILE\.copilot\toolkits\GraphTools\tools\Invoke-GraphTools.ps1" -Tool Query -- --graph "<repo root>\docs\full-graph.<slug>.json" --symbol "<fully-qualified-id>"
& "$env:USERPROFILE\.copilot\toolkits\GraphTools\tools\Invoke-GraphTools.ps1" -Tool Query -- --graph "<path>" --symbol "<id>" --direction callers
& "$env:USERPROFILE\.copilot\toolkits\GraphTools\tools\Invoke-GraphTools.ps1" -Tool Query -- --graph "<path>" --symbol "<id>" --direction callees
& "$env:USERPROFILE\.copilot\toolkits\GraphTools\tools\Invoke-GraphTools.ps1" -Tool Query -- --graph "<path>" --list-symbols --project "<project name>"
```

- Use `--list-symbols --project` first if the exact symbol ID isn't already known, to discover
  it before querying it directly.
- A node may list several owning projects in `projects` when linked/shared source files are
  compiled into multiple projects. `--list-symbols --project` matches any owner; the legacy
  `project` field is only the first owner, not the complete ownership list.
- Use the exact command templates shown above verbatim, substituting only the path/symbol/project
  values — do not guess at flag names or invent flags (e.g. there is no `--callers` flag; use
  `--symbol "<id>" --direction callers` instead; there is no `--filter` flag on `--list-symbols`,
  only `--project`). Do NOT rely on `GraphTools.Query.exe --help` for syntax guidance — it does
  not reliably print usable usage text. If a command using the exact templates above still
  errors, report the full error rather than guessing at alternative flags.
- All output is JSON — parse it, don't dump it back verbatim to the user unless they ask to see
  the raw output.
- If the query returns a "symbol not found" error, do not assume the symbol doesn't exist in
  the codebase — the graph may be stale (e.g. a recent Bootstrap/End Session hasn't run yet).
  Mention this possibility before falling back to a general search tool.
- Resolution order: current IDE solution graph first only when determinable from context (do
  not invent detection capability; otherwise unknown), then other registry graphs if not found;
  label every result by solution, state if found in multiple, and explicitly say no graph
  covers the question before falling back to grep/general search. Never fall back silently.

## Domain lookup patterns capture (applies whenever graph-first lookups happen, not just Bootstrap)

- Trigger: during an exploratory or "how does this work" task, the graph alone was not
  sufficient to answer efficiently because the answer depended on domain conventions, naming
  patterns, or business logic — not just structural facts the graph represents (who calls
  what, what implements what). Example: understanding an OBIS-code lookup convention or a
  domain-specific naming scheme that required extra manual investigation beyond graph queries.
- When this happens, propose recording the pattern, then only add or update
  `docs/domain-lookup-patterns.md` (same location convention as the other docs files) after the
  user explicitly confirms the pattern is worth recording. Never record it unprompted.
- Do NOT create this file upfront or as an empty placeholder during Bootstrap or on any project
  regardless of size — it must only come into existence the first time a genuine domain lookup
  pattern is actually identified and confirmed. Small/simple projects should never end up with
  an empty version of this file.
- Unlike `docs/CODE_SUMMARY.md` and `docs/DESIGN_DECISIONS.md`, this file is NOT merge-safe or
  auto-refreshed during Bootstrap/End Session — it is manually curated. Do not scan for or
  regenerate its contents automatically; only touch it in direct response to the user
  confirming a specific pattern in the current session.
- Each entry should capture: the domain concept/convention, where/how it's implemented, and why
  a graph query alone wasn't enough to resolve it (so future sessions know when to expect this
  gap and reference the pattern instead of re-discovering it).

## Feature checklist capture (purely user-controlled; not a Copilot-driven mechanism)

- Purpose: `docs/FEATURE_CHECKLIST.md` is an optional, user-curated list of every place a new
  feature must be wired through in this project (e.g. data model, UI, settings, background/sync
  paths, docs) — a reference to plan and verify against, not something Copilot maintains.
- Core rule: Bootstrap and End Session never create or modify this file, and Copilot never adds,
  edits, or removes entries unless the user explicitly asks. Do not scan the codebase or session
  to infer entries. It exists only after the user explicitly asks for it to be created.
- Do NOT create this file upfront or as an empty placeholder during Bootstrap or on any project
  regardless of size — same rule as `docs/domain-lookup-patterns.md`.
- When the file exists: read it when planning or adding a new feature; Regression Auditor
  Protocol 2 requires the proposed breakdown to include its items, and Protocol 1 requires the
  audit to check parity against it.
- Like `docs/domain-lookup-patterns.md`, this file is NOT merge-safe or auto-refreshed during
  Bootstrap/End Session — it is entirely user-curated.

## Known open findings capture (purely user-controlled; not a Copilot-driven mechanism)

- Purpose: `docs/KNOWN_OPEN_FINDINGS.md` is a passive, user-controlled reference list for open,
  unresolved findings the user has explicitly chosen not to act on immediately (e.g., an unusual
  exception surfaced during debugging that the user wants to keep as a reference, not fix right
  now) — a way to record and recall them later, not a task/bug tracker Copilot maintains.
- Core rule: Copilot NEVER adds, edits, or removes entries in this file without the user
  explicitly asking to. This is not a mechanism Copilot works on independently — do not scan for
  candidate findings, do not maintain or refresh it proactively, and do not infer entries from
  session content on your own. The one exception is the similarity check described below: Copilot
  may check for and surface a possible match against an existing entry, but the classification
  (same issue recurring vs. a genuinely new issue) is always the user's call, never Copilot's.
- Adding an entry: only when the user explicitly says to add something (e.g., "add this to known
  open findings," "track this"). Before adding, if `docs/KNOWN_OPEN_FINDINGS.md` already exists,
  read it first and check whether the new item resembles an existing entry (similar
  error/exception, same area of code, same underlying symptom). This is a check, not a decision:
  - If no existing entry looks similar, add a new entry as before.
  - If one or more existing entries look similar, do NOT decide on your own whether it's the same
    issue recurring or a genuinely different one — ask the user directly (e.g., "this looks
    similar to the entry from `<date>` about `<short description>` — is this the same issue
    recurring, or something new?"). Only proceed once the user answers.
  - If the user confirms it's the same issue recurring: update the existing entry in place —
    update its "last seen" date and increment its occurrence count (see entry format below) —
    rather than creating a new entry.
  - If the user says it's different (or doesn't confirm a match), add it as a new, separate entry.

  Each entry captures: first-seen date, last-seen date, occurrence count (starts at 1), a short
  description of the finding (the issue/exception and context), and any analysis or suggested fix
  already discussed in the session. When adding a new entry, reply simply confirming it was
  added. When updating an existing entry's count/date, reply simply confirming the update —
  nothing more (no restating the full entry back, no unsolicited summary).
- Do NOT create this file upfront or as an empty placeholder during Bootstrap or on any project
  regardless of size — same rule as `docs/domain-lookup-patterns.md`: it only comes into
  existence the first time the user explicitly asks to add something.
- Recurrence flagging (the one proactive behavior allowed): if, during a session, an issue comes
  up that resembles an existing entry in `docs/KNOWN_OPEN_FINDINGS.md`, Copilot may point this
  out and suggest it might be worth addressing now (e.g., "this looks like the same issue noted
  on `<date>` — it's come up again, want to look into fixing it?") — but this is a suggestion
  only. Never update the entry, mark it resolved, or take any action on it without the user
  explicitly directing it to.
- When investigating an exception, error, or unexpected issue during a session, if
  `docs/KNOWN_OPEN_FINDINGS.md` exists, check it for a possible match before treating the issue as
  entirely new — this is what enables recurrence flagging.
- Unlike `docs/CODE_SUMMARY.md` and `docs/DESIGN_DECISIONS.md`, this file is NOT merge-safe or
  auto-refreshed during Bootstrap/End Session — it is entirely user-curated; only touch it in
  direct response to the user explicitly asking to add, edit, or remove something.

## Reusable scripts capture (Copilot-driven, user-curated; unlike the other capture sections)

- Purpose: working code that Copilot writes for a repeatable mechanical step (filtering a log,
  applying the same edit to many files, extracting data from several files) is saved as a script
  and indexed, so later chats in the same project reuse it instead of re-deriving it. Scripts live
  in `scripts/agent/` (relative to the repository root, kept separate from any scripts the
  project already has); the index is `docs/SCRIPTS.md`. Both are committed with the project, so
  they are shared across chats, machines and people.
- Unlike the domain lookup patterns, feature checklist and known open findings captures, Copilot
  saves a script itself, without asking first, and tells the user in its reply. The user curates
  afterwards: Copilot never deletes scripts or index lines on its own.
- Consuming: before writing code for a repeatable mechanical step, check `docs/SCRIPTS.md` (if it
  exists) and run a fitting script as its index line says. If the index line says the script
  modifies or deletes files, ask the user before each run. Check the output before relying on it.
- Saving (the save test): save only code that (a) is likely to be reused with different inputs,
  (b) is more than a one-liner, (c) can take its inputs as parameters (no hardcoded paths), and
  (d) contains no credentials, tokens, customer data or personal or sensitive details. Name it
  `<verb-noun>.ps1` (another extension only if the language requires it), with a header comment
  giving purpose, parameters, and whether it modifies anything; scripts are read-only unless the
  header and index say otherwise.
- Generalize before copying: before saving new code, check whether an existing script can take the
  new case as a parameter. If so, extend it with a backward-compatible parameter (its default
  keeps the current behaviour, and existing parameter names, order and output format stay
  unchanged), update its header comment, index line and date, and say so in the reply. If the
  task's file rules forbid changing the existing script, do not save a near-copy; say in the reply
  which parameter the existing script needs. Do not save a near-copy of an existing script with
  one value changed. Make every part that varies between uses a parameter, such as paths,
  patterns, comment markers, row counts and exclusions. For C# projects, skip `obj` and `bin`
  folders by default, with a switch to include them.
- Index format: a markdown table in `docs/SCRIPTS.md` with the columns script, purpose, how to
  call, read-only or modifies, date. Create the file with the table header the first time a
  script is saved; never create it, or `scripts/agent/`, as an empty placeholder during Bootstrap
  or on any project regardless of size.
- Keeping the set small: the index date means the last time the script was run or changed. When a
  task runs a listed script, set its date to today if the task's file rules allow editing
  `docs/SCRIPTS.md`; otherwise leave the date and say so in the reply. Never delete a script or its
  row on your own; End Session Step 5b lists stale scripts for the user to decide.
- Maintenance: if a script fails or is out of date, fix it in place and update its date, or do the
  step normally; never loop on a broken script. End Session Steps 5a and 5b are the only automatic
  maintenance (a safety-net save and a light consistency check, then a review of unused scripts that
  asks the user before any change); there are no counters, no promotion thresholds and no scheduled
  cleanup.
- Bootstrap and End Session never regenerate or rewrite existing scripts or index lines (End Session
  Step 5b changes a row only after the user approves it), and this capture involves no sub-agent or
  planner.

## Regression Auditor Protocol

A continuous code-review discipline that applies whenever Copilot makes code changes in a
project using this skill — distinct from project-memory management, but living in the same
skill for the same reason `docs/KNOWN_OPEN_FINDINGS.md` does: it benefits from this skill's
existing versioning/Bootstrap propagation rather than needing a separate mechanism. This protocol
is NOT wired into Begin Session, Bootstrap, or End Session's steps — it applies continuously
during active code-change work within a session, not at session-start/end checkpoints. It needs
no file-existence checks and creates no new files of its own.

1. **Regression Audit Protocol.** Before considering any code change complete: after each
   meaningful part of a multi-part change, and once more after the full change is complete,
   invoke a subagent (via the `runSubagent` tool) with this brief: "Act as a Regression Auditor.
   Review this change specifically for: (1) any existing behavior, caller, or shared state this
   diff could have altered without being asked to — check imports, method signatures, callers of
   anything touched, and any config/state other code relies on; (2) whether the change
   contradicts or duplicates anything already established elsewhere in the codebase; (3) if a
   build/test can be run, run it and report actual results, not just a read-through — skip this
   check only if the repo has no buildable code (e.g. docs-only mode, see above) or no test
   infrastructure exists; (4) for every finding, explicitly classify it as one of: (a) unrelated
   to the agreed breakdown — treat as out-of-scope, or (b) within the scope of an already-planned
   future part of the breakdown — name which part, flagged as 'expected to be addressed in Part
   N.' If you find an issue outside the current scope, report it only — do not investigate
   further, do not touch it, do not suggest fixing it now, even if it looks trivial; note it as a
   candidate for `docs/KNOWN_OPEN_FINDINGS.md` instead (see that section above — same
   explicit-confirmation rule applies; the auditor never adds to that file itself). For issues
   within scope, state the root cause, an effort/risk estimate (e.g. '5 mins, Low Risk'), and
   propose a fix as a suggested diff only — never apply it yourself. Out-of-scope findings get
   no estimate and no fix suggestion — report only."
   - Audit scopes. Per-part audits use the baseline checks in the brief above. The final audit
     (after the full change is complete) re-checks everything the per-part audits did, plus
     checks that only make sense at the end of a change: a full build/test run with real
     results; docs-sync verification (`docs/PROJECT_STATE.md`, `docs/CODE_SUMMARY.md`,
     `docs/DESIGN_DECISIONS.md`, and `docs/ROADMAP.md` reflect the session's work, where those
     files exist); and cross-cutting consistency across the whole change. These end-of-change-only
     checks are added to the subagent's brief for the final audit. The final audit is always a
     superset of the per-part scope.
   - If `docs/FEATURE_CHECKLIST.md` exists, add to the brief that the audit must check parity
     against its items.

2. **Pre-Build Decomposition Protocol.** Before implementing any non-trivial multi-part change,
   propose a breakdown into the smallest independently-reviewable pieces and present it to the
   user for confirmation before writing any code. Do not decide pieces ad hoc as implementation
   proceeds. If a piece turns out too tightly coupled to review separately, say so and propose
   combining, rather than silently reviewing together without flagging it. If
   `docs/FEATURE_CHECKLIST.md` exists, the proposed breakdown must include its items.

3. **Independent Review Requirement.** The Regression Auditor subagent must review the diff
   independently, without relying on or referencing any prior explanation of why the change is
   correct that may exist in context. Do not pass the builder's own rationale into the
   subagent's brief; it forms its assessment from the code itself.

4. **Recurrence Escalation.** If the Regression Auditor reports the same underlying issue two or
   more times across attempted fixes for the same change, stop attempting further incremental
   fixes. Tell the user directly and recommend starting a fresh, focused context to address the
   issue specifically, rather than continuing to iterate in an increasingly crowded one.

5. **Quality Bar Anchoring.** When judging whether new code is "good" or "correct" beyond
   functional regressions, anchor to something concrete: prefer existing conventions already
   established elsewhere in the codebase (naming, structure, error-handling patterns), explicit
   written acceptance criteria for genuinely new functionality, or passing tests — in that order.
   Avoid open-ended quality judgments with no concrete reference point.

6. **No confidence language.** The subagent's report must state only what was checked and what
   was found — never characterize the overall result with confidence language ("robust,"
   "certified," "solid," "production-ready," etc.). Findings and verification steps are facts;
   whether the result is good enough is the user's judgment, never the auditor's or builder's to
   declare.

7. **Reporting and approval rules** (apply across all the other protocols): Always surface the full
   Review Report to the user before proceeding. Never summarize it away. Never apply any
   proposed fix without explicit user approval. Never act on out-of-scope findings. Protocol 2's
   proposed breakdown requires explicit user confirmation before implementation begins. Protocol
   4's recommendation to start a fresh context requires the user's decision — never start a new
   context unilaterally. Every in-scope audit finding in the Review Report must carry its root cause,
   an effort/risk estimate (e.g. "5 mins, Low Risk"), and the proposed diff; out-of-scope findings
   are reported per Protocol 1. Two explicit
   safeguards: approving the Protocol 2 decomposition plan is NOT approval of any audit fix, and
   fixes are approved individually (e.g. "apply fix 1 and 2"), never by a blanket "yes". After the
   auditor reports, the builder stops completely and applies only what the user has explicitly
   approved.

8. **Session-scoped opt-out.** The user may explicitly ask to suspend the Regression Auditor
   Protocol for the current session only (e.g., "skip regression review for this session," "this
   is just a POC, don't run the auditor"). By default, such a request suspends BOTH Protocol 1
   (Regression Audit) and Protocol 2 (Pre-Build Decomposition) together — the user is opting into
   faster, less-deliberate work for the session (e.g. a POC or throwaway spike), not just skipping
   one specific check. If the user's request seems to target only one of the two (e.g., explicitly
   says "skip the audit but still confirm the breakdown with me first"), ask to confirm rather than
   assuming; otherwise suspend both by default. If asked, confirm the scope explicitly back to the
   user (e.g., "Understood — Regression Auditor and Pre-Build Decomposition both suspended for this
   session only; they'll be back in effect next session") and do not invoke the subagent or
   propose a breakdown for confirmation for the remainder of that session. This suspension is
   never written to any file and never persists beyond the current session — it must be
   re-requested each time. If the user's request is ambiguous about scope (e.g., just "stop
   reviewing" with no session/permanent distinction), ask which they mean rather than assuming.
   Suspending Protocol 1 also suspends the final audit (and its end-of-change-only checks).

9. **Reduced Cadence Mode.** A middle ground between the full protocol and the full opt-out
   (Protocol 8), for long multi-part changes where per-part audits are too frequent/expensive but
   decomposition discipline should still be kept. The user may explicitly request this (e.g.,
   "audit once per phase instead of every part," "keep the breakdown but only audit at phase
   boundaries"). Under this mode:
   - Protocol 2 (Pre-Build Decomposition) stays fully in effect — phases/parts are still proposed
     and confirmed with the user before any code is written.
   - Protocol 1 (Regression Audit) runs once at the end of each phase/increment instead of after
     every part within it. The audit itself is unchanged when it runs — still an independent
     subagent, still a full diff-based review, still classifies findings out-of-scope vs in-scope
     per Protocol 1's rules. Only the frequency changes, never the rigor.
   - The audit checkpoints are the phase boundaries already agreed during Protocol 2's
     decomposition — never redefined ad hoc as work proceeds. If phases weren't explicitly
     decomposed up front (e.g., the user skipped Protocol 2's confirmation step), this mode does
     not apply; fall back to full per-part cadence.
   - De-escalation trigger: if a phase-end audit under this mode surfaces a real (non-trivial,
     in-scope) finding, revert to full per-part cadence for the remainder of the session — do not
     continue auditing at reduced frequency after it has demonstrated it missed something a
     per-part audit would have caught sooner. State this reversion explicitly in the Review Report
     when it happens, and tell the user directly.
   - Earlier phase-end audits use Protocol 1's per-part scope. The last phase-end audit doubles
     as the final audit and uses the final (superset) scope (baseline plus end-of-change-only
     checks); no separate additional audit is run after it.
   - Recurrence Escalation (Protocol 4) still applies, evaluated across phase-level audits while
     in this mode.
   - Like Protocol 8's opt-out, this mode is session-scoped by default and must be re-requested
     each session, unless the user explicitly asks to make it a persistent per-project default.
   - Distinct from Protocol 8: this mode never suspends Protocol 1 or Protocol 2 entirely — it
     only changes Protocol 1's checkpoint frequency. Do not conflate the two modes. Protocol 7's
     reporting/approval rules (full Review Report surfaced, no auto-applied fixes) apply in full
     under this mode exactly as they do under the full protocol.

## Workflow: Begin Session

Optional, lightweight session-start readiness check. This is a cheap way to deterministically
force key project memory inputs into context when `.github/copilot-instructions.md` auto-load
may be inconsistent. It is not a required ritual, and it is explicitly NOT a substitute for
Bootstrap or End Session.

### Steps

0. Run "Workflow 0: Version Check" above first, before anything else in this workflow.

1. Explicitly read `.github/copilot-instructions.md` via a direct file read tool (`get_file`).
   Do this regardless of whether it appears to already be in context. Do not assume auto-load
   succeeded, and do not use `file_search` or any filename-index/workspace search tool first.

2. Directly check (via `get_file` or a terminal existence check such as `Test-Path`, never
   `file_search` or another filename-index/workspace search tool) whether each of these files
   exists:
   - `docs/CODE_SUMMARY.md`
   - `docs/KEY_FLOWS.md`
   - `docs/DESIGN_DECISIONS.md`
   - `docs/PROJECT_STATE.md`
   - `docs/ROADMAP.md`
   - `docs/domain-lookup-patterns.md` (optional; absence is normal, not an error)
   - `docs/KNOWN_OPEN_FINDINGS.md` (optional; absence is normal, not an error)
   - `docs/FEATURE_CHECKLIST.md` (optional; absence is normal, not an error)
   - `docs/SCRIPTS.md` (optional; absence is normal, not an error)
   - The graph and dependencies files listed in the Persistent Project Memory registry in
     `.github/copilot-instructions.md` (already read in Step 1). If that registry is absent
     because the project has not been re-bootstrapped under v13, fall back to the legacy names
     `docs/full-graph.json` and `docs/project-dependencies.json`.

2a. For each registered dependencies file found in Step 2 (or the legacy dependencies file when
    there is no v13 registry), do a cheap, read-only graph-staleness check:
    - Read each file (`get_file`) and extract its `CommitSha` field.
    - If a `CommitSha` is missing or null (e.g. the graph was built before this field existed, or
      git resolution failed at build time), treat that solution's status as "unknown" — not an
      error, and do not attempt to fix or rebuild anything. Report it plainly, e.g. "graph for
      `<solution>` predates commit-tracking".
    - For each present `CommitSha`, run `git rev-parse HEAD` in the repo root to get the current
      live commit SHA and compare:
      - Match: that solution's graph is current relative to the last commit — mention this
        briefly (e.g. "graph for `<solution>` is up to date with the current commit").
      - Mismatch: report the stale solution and its SHAs plainly, e.g. "graph for `<solution>`
        was built from commit `<short SHA>`; current commit is `<short SHA>`". Do NOT attempt to
        determine how many commits apart they are, run a diff, or judge whether this matters —
        that's for the user to decide. If any registered solution mismatches, ask once (via the
        `ask_user` tool, not free text — same pattern as Workflow 0's version-staleness gate):
        "Run Bootstrap now to rebuild the stale solution graph(s), or continue as-is?"
        - If the user chooses Bootstrap, run the Bootstrap workflow now. If Begin Session was
          the only workflow originally requested, continue with the rest of Begin Session after
          Bootstrap completes (don't re-run this Step 2a comparison again — the graphs were just
          rebuilt).
        - If the user chooses to continue, proceed with the rest of Begin Session without
          rebuilding, and do not ask again later in the same session.
    - This is a read-only check only — no rebuilding, no GraphTools invocation, and no automatic
      Bootstrap on a match or unknown/missing `CommitSha`; only a mismatch on any solution prompts
      via `ask_user` as described above. If no applicable dependencies file was found, skip this
      step entirely (already covered by Step 2's existence report).

3. Report back briefly: which of the files above were found and which were missing, the Step 2a
   graph-staleness result (if applicable), plus a one-line readiness summary (for example, the
   current focus line from `docs/PROJECT_STATE.md` if present). If `docs/KNOWN_OPEN_FINDINGS.md`
   exists and contains entries, mention the count briefly (e.g. "3 open findings on record") —
   just a mention, not a listing or summary of each entry. If `docs/SCRIPTS.md` exists, read it
   (`get_file`) so the script index is in context for the rest of the session, and mention how
   many scripts it lists in a few words (e.g. "3 reusable scripts indexed"). Keep this short: this
   is a readiness check only, not a full project-state summary and not a re-derivation of
   `CODE_SUMMARY.md` or End Session output.

4. Do NOT rebuild the graph, run `GraphTools.Builder.exe`, re-scan the codebase, or create any
   missing file as part of Begin Session. That work belongs to Bootstrap. If the core memory
   files are missing entirely, say so plainly and suggest running Bootstrap. Step 2a's match and
   unknown/missing `CommitSha` results are informational only — never let those push you toward
   auto-suggesting Bootstrap; only a `CommitSha` mismatch (handled in Step 2a itself via
   `ask_user`) may lead to running Bootstrap, and only with the user's explicit confirmation.

## Workflow 1: Bootstrap (Project Memory Bootstrap)

Bootstrap persistent project memory for this codebase so future chat sessions can be
resumed cheaply (low token usage) instead of re-exploring the codebase or re-summarizing
conversation history every time.

This workflow is project-agnostic and idempotent for the five memory files
(`docs/CODE_SUMMARY.md`, `KEY_FLOWS.md`, `DESIGN_DECISIONS.md`, `PROJECT_STATE.md`,
`ROADMAP.md`): if they already exist, review and update them incrementally instead of
overwriting/duplicating content. This incremental/merge-safe rule applies ONLY to those five
files — it does not apply to the "Persistent Project Memory" section of
`.github/copilot-instructions.md` (see Step 6, which is fully regenerated every run) nor
override the merge-safe handling separately specified for "Project Guidelines"/"Response
Guidelines" in Steps 7, 7a, 7b, and 8. Step 7c is the exception: it adds one bullet to the
regenerated "Persistent Project Memory" section, so it runs on every Bootstrap.

Some repos have no C# solution to build a graph from at all (e.g., a repo containing only
documentation/markdown, no `.sln`/`.slnx` anywhere) — see Step 0a's "docs-only mode" detection,
which adjusts the graph-dependent behavior in Steps 2, 2a, 9, 9a, and 12 below accordingly. The
other steps are unaffected.

### Steps

0. Run "Workflow 0: Version Check" above first, before anything else in this workflow (if the
   version check itself already ran Bootstrap as part of resolving staleness, skip re-running
   steps 1-12 below — that Bootstrap run already satisfies this invocation).

0a. Detect docs-only mode: after resolving the repo root (see "Path resolution" above), find all
    `.sln`/`.slnx` files anywhere in the repo (e.g.
    `Get-ChildItem -Recurse -Include *.sln,*.slnx` from the repo root — recursive, not top-level
    only, since real, intentionally-nested solutions (e.g., under a `Solutions\` subfolder) must
    still be found).
    - If none are found: treat this as **docs-only mode** for the remainder of this Bootstrap
      run — a repo with no C# solution to build a code knowledge graph from. Docs-only mode
      changes only the graph-dependent behavior in Steps 2, 2a, 9, 9a, and 12 (each notes its
      docs-only-mode behavior inline below);
      every other step proceeds exactly as normal, since none of them depend on a C# solution.
      No ambiguity here — proceed without asking.
    - If at least one found solution's path does NOT contain a suspicious keyword (case-insensitive
      check against: `sample`, `example`, `test`, `fixture`, `demo`, `playground`), proceed
      normally using every non-suspicious solution found; track each separately with one graph
      per solution — this is a clear enough signal that real solutions exist, no need to ask.
    - If solutions were found but every single one has a suspicious keyword in its path (i.e. the
      only candidates found look like samples/examples — e.g. a stray reference solution someone
      dropped into an otherwise docs-only repo, such as `examples\SampleApp.sln`), do NOT silently
      conclude either "docs-only" or "use this solution." Ask the user directly, e.g.: "Found a
      solution at `<path>`, but its location suggests it may be a sample/example rather than the
      repo's real code. Should this be used to build the graph, or should this repo be treated as
      docs-only?" Proceed based on the user's answer (use the solution normally, or apply
      docs-only mode as described above) — do not guess.

1. Discover structure for every tracked solution: use `get_projects_in_solution` and
   `get_files_in_project` (or equivalent workspace exploration) to enumerate projects, key
   classes/services, and dependencies between components. Do not read every file — focus on
   structural/entry-point types (interfaces, services, view models, main windows/controllers).

2. Create or update `docs/CODE_SUMMARY.md` containing:
   - A short project overview (1-3 sentences: what the app/library does, tech stack, target
	 framework).
   - A Mermaid `graph LR` dependency graph of projects/components.
   - A symbol index table (`Symbol | File | Responsibility`) per project, limited to
	 structural/entry-point classes and services — not every file.
   - A single pointer line to the dedicated flows file, e.g. "See `docs/KEY_FLOWS.md` for traced
	 end-to-end call flows." Do not put a "Key Flows" section or arrow-chain entries directly in
	 this file — those live in `docs/KEY_FLOWS.md` (see Step 2a).
   - Keep this file concise: prefer tables/graphs over prose.
   - Docs-only mode (see Step 0a): omit the Mermaid dependency graph, the symbol index table,
	 and the pointer line to `docs/KEY_FLOWS.md` (that file is not created in this mode — see
	 Step 2a) entirely. Replace all three with a single short note: "No C# solution detected in
	 this repo; tracked in docs-only mode (no code graph)." The project overview line still
	 applies — adapt it to describe what the repo's docs/content cover instead of an app/library's
	 tech stack.

2a. Create or update `docs/KEY_FLOWS.md`, a dedicated file containing only traced end-to-end
	call flows as short symbol arrow-chains (e.g., `A -> B -> C`), with an optional one-line
	pointer to `docs/domain-lookup-patterns.md` when a flow involves an already-documented
	domain convention (same pointer format as described under Step 6's update rules).
	- Docs-only mode (see Step 0a): skip this entire step — do NOT create `docs/KEY_FLOWS.md`,
	  not even as an empty placeholder, since there's no code to trace flows through. It can
	  still be created later, manually, if the user ever explicitly asks to track something
	  flow-like, but Bootstrap itself does not create it while in docs-only mode.
	- If it does not exist yet, create it with a minimal header (e.g. `# Key Flows`) and no
	  entries. Unlike `docs/domain-lookup-patterns.md`, an empty `docs/KEY_FLOWS.md` is fine —
	  entries are added incrementally as flows are traced, not gated on a "real pattern
	  confirmed" rule.
	- Migration (idempotent — check the guard below before doing this): if `docs/CODE_SUMMARY.md`
	  still contains a "Key Flows" section with entries from before this file existed, move those
	  entries into `docs/KEY_FLOWS.md` now and remove the "Key Flows" section (and its entries)
	  from `docs/CODE_SUMMARY.md` entirely, replacing it with the pointer line described in
	  Step 2. The presence of a "Key Flows" section in `docs/CODE_SUMMARY.md` IS the guard: if
	  that section is not present (already migrated on a prior run, or a fresh project that never
	  had one), do not migrate anything and do not touch `docs/KEY_FLOWS.md`'s existing content —
	  this is what makes the migration safe to run every Bootstrap invocation without ever
	  duplicating entries or re-migrating twice.

3. Create or update `docs/DESIGN_DECISIONS.md` (append-only, dated log) seeded with any
   non-obvious architectural/design choices you can infer from the existing code or recent
   changes. Each entry: Decision, Rationale, Alternatives considered (if any). Never delete or
   rewrite prior entries — only append new ones, and if a decision is reversed, add a new
   entry referencing the old one instead of removing it.

4. Create or update `docs/PROJECT_STATE.md`: current focus, open tasks/bugs, recently changed
   files. State explicitly in the file that it is overwritten (not appended) at the end of
   each working session.

5. Create or update `docs/ROADMAP.md`: upcoming planned work as a prioritized checklist
   (e.g., Near-term / Backlog sections). State explicitly that this file is edited
   deliberately when priorities change, not automatically overwritten each session.

6. Before writing the "Persistent Project Memory" section below, resolve and check the wrapper
   on this machine, but preserve the portable expression when writing the template. Use this
   PowerShell preparation block; the single-quoted string intentionally prevents profile expansion:

   ```powershell
   $resolvedWrapper = Join-Path $env:USERPROFILE '.copilot\toolkits\GraphTools\tools\Invoke-GraphTools.ps1'
   $wrapperAvailable = Test-Path -LiteralPath $resolvedWrapper -PathType Leaf
   $portableWrapper = '$env:USERPROFILE\.copilot\toolkits\GraphTools\tools\Invoke-GraphTools.ps1'
   $portableInvocation = '& "' + $portableWrapper + '" -Tool Query -- <args>'
   ```

   If the wrapper is missing, name GraphTools, give its expected per-user path and explain that
   graph queries are unavailable. Offer the `install-skills` setup workflow: state the clone/build
   actions and ask permission before any installation/update; if declined, provide that workflow's
   applicable manual commands and explain the normal-search fallback. Do not report readiness,
   copy another user's path, or install automatically. Docs-only Bootstrap may continue without
   GraphTools. With registered graphs, follow the existing explicit missing-tool fallback.
   Generated instructions must require current-machine wrapper checks and this actionable setup
   offer, not a bare "missing" message; fall back explicitly rather than use an old machine's path.

   Update (or create) the repo-scoped `.github/copilot-instructions.md` to add or refresh a
   "Persistent Project Memory" section stating: this section must be fully regenerated
   (overwritten) on every Bootstrap run, regardless of whether `copilot-instructions.md` or this
   section already exists — unlike "Project Guidelines" (Step 7) and "Response Guidelines"
   (Step 8), which ARE merge-safe/additive-only, this section is NOT merge-safe and should not
   be skipped just because the file already exists.

   As the very first line of this section (before the `## Persistent Project Memory` heading
   itself), always write/refresh the skill version marker:
   `<!-- project-memory-management-graph: skill-version=<CURRENT_SKILL_VERSION> -->`
   (see "Skill Version" above). This is the only place this marker is written — every Bootstrap
   run stamps the version current at the time it ran, which is how "Workflow 0: Version Check"
   detects staleness in later sessions.
   - If it exists, read `docs/CODE_SUMMARY.md` and `docs/DESIGN_DECISIONS.md` before exploring
	 the codebase with search tools for a new task. If these files do not exist, fall back to
	 normal exploration — their absence is not an error.
   - If it exists, read `docs/PROJECT_STATE.md` and `docs/ROADMAP.md` when the user asks
	 "do you remember", references prior work, or asks what's next.
   - If it exists, read `docs/domain-lookup-patterns.md` when a task requires domain
	 conventions, naming schemes, or business logic that the graph doesn't represent — check it
	 before falling back to manual exploration or a fresh graph query.
   - If it exists, read `docs/FEATURE_CHECKLIST.md` when planning or adding a new feature.
   - For tracked solutions, include a registry table of tracked solutions and their slug-named
	 graph/dependencies files (one row per tracked solution; no rows in docs-only mode), and state
	 that the registered graphs are queried via the GraphTools wrapper script (located at
	 `%USERPROFILE%\.copilot\toolkits\GraphTools\tools\Invoke-GraphTools.ps1`, invoked as
	 `& "$env:USERPROFILE\.copilot\toolkits\GraphTools\tools\Invoke-GraphTools.ps1" -Tool Query -- <args>`) (never
	 read wholesale). Resolve/verify it on the current machine before use. If missing, identify
	 GraphTools and the expected location, explain that graph queries are unavailable, and offer
	 `install-skills` setup with permission before clone/update/build/install. If declined, give
	 applicable manual commands and use the documented normal-search fallback. Never use an
	 absolute path saved by another user:

	 | Solution path relative to repo root | Slug | Graph file | Dependencies file |
	 | --- | --- | --- | --- |

   - Graph-first rule: this is a default, not a judgment call: before using a
	 general-purpose search tool (text search, symbol search, grep, or similar) to locate a
	 class/interface/enum, find a method's definition, find its callers, find its callees, check
	 how two types relate, or otherwise answer "where is X" / "what uses X" for anything that is
	 a C# symbol, first check the registry for the registered per-solution graphs, and query them
	 via the wrapper (located at `%USERPROFILE%\.copilot\toolkits\GraphTools\tools\Invoke-GraphTools.ps1`)
	 instead of a general search tool. Resolve/verify this path on the current machine first.
	 This applies even to a simple "find this file/class" request, not only explicit
	 call-graph or architecture questions. This preference applies regardless of how the question
	 is phrased: conceptual/explanatory framings ("explain X", "walk me through X", "how does X
	 work", "describe the Y flow") are NOT exempt just because they aren't literally worded as a
	 find/locate request. The test is whether answering the question requires locating,
	 identifying, or relating specific named C# classes/interfaces/methods — not whether the
	 question is phrased as a lookup. If it does, query the graph first.
   - Resolution order: query the graph of the solution currently open in the IDE first, only if
	 that solution can be determined from context (do not invent a detection capability; if it
	 cannot be determined, treat it as unknown). If the symbol is not found there, check the other
	 registered graphs. Label every result with the solution it came from, and say so if the symbol
	 is found in more than one solution.
   - Fallback: if no registered graph exists, if a registered graph file is missing, if
	 `GraphTools.Query.exe` errors or exits non-zero, or if no registered graph contains an answer
	 to the specific question (e.g. the question is about non-code content, file layout, or
	 something the graph doesn't track), say so explicitly (report the full error for failures; a
	 "symbol not found" result may only mean the graph is stale), and only then fall back to normal
	 search tools and proceed — this is never a blocking error, and the fallback is never silent.

   - If, during graph-first or domain-lookup work, you notice a recurring friction point (e.g.
     a manual step done more than once that a structural tool could answer instead), mention it
     briefly at the end of your response — don't act on it, just note it. Skip this if nothing
     recurring was noticed; don't proactively search for optimization opportunities outside of
     graph/domain-lookup work.
   - Optional UI-map reminder: once during this Bootstrap run, check with `Test-Path` whether
     `%USERPROFILE%\.copilot\skills\ui-map\SKILL.md` exists. If absent, omit the reminder;
     if the check fails, report that the optional availability check could not be completed
     and omit it. Do not create or inspect a map database, invoke its CLI, or run UI actions.
     This applies in docs-only mode too and adds no GraphTools work. When the skill exists,
     write the following as one bullet in the regenerated section, not as an add-if-missing
     Project Guidelines note:

     - UI maps: when `ui-map` is installed, follow `ui-interaction`'s optional map lifecycle
       for recurring navigation, a known applicable app map, or an explicit learn/reuse request.
       Use locally verified, context-matching routes with known app/node IDs and save verified
       transitions and observed outcomes through `ui-map`. Preserve live state checks and all
       executor safety/confirmation rules. If either skill or map information is unavailable,
       use the normal UI executor. Skip map work for unrelated tasks; for one-off navigation
       without a known map, use it only when explicitly requested. UI-map remains advisory and
       per-user, separate from the Roslyn code graph.

     Verify the generated section contains exactly one `- UI maps:` bullet when available
     and none when omitted. Keep the read-aloud bullet added by Step 7c last, as before.
   - Update `docs/CODE_SUMMARY.md` when: a new project is added, a new structural class/service
     is added, a component's responsibility changes, or a project/component dependency changes.
     Do not update for routine bug fixes or small edits that don't affect structure. Ensure the
     pointer line to `docs/KEY_FLOWS.md` (see Step 2) stays present; do not add Key Flows entries
     directly to `docs/CODE_SUMMARY.md`.
   - Update `docs/KEY_FLOWS.md` directly (not `docs/CODE_SUMMARY.md`) when a new end-to-end flow
     spanning multiple C# symbols is fully traced and confirmed during the session (e.g., via a
     graph query and/or a domain lookup pattern investigation): add it as a short arrow-chain
     (e.g., `A -> B -> C -> D`), consistent with the existing entries. Skip if no such flow was
     traced. Key Flows entries remain short symbol arrow-chains only — no domain-specific details
     (e.g. specific config/XML file names or device-specific values), which belong in
     `docs/domain-lookup-patterns.md` instead. If a relevant `docs/domain-lookup-patterns.md`
     entry already exists for that specific flow (the flow involves a domain convention already
     documented there), append a short one-line pointer to the Key Flows entry referencing it,
     e.g. `ImageTransferInitiate -> ImageBlockTransfer -> ImageVerify -> ImageActivate (see
     domain-lookup-patterns.md for OBIS code mapping)` — this is a pointer only, never pull
     domain-specific details themselves into `docs/KEY_FLOWS.md`. Only add the pointer if a
     relevant entry genuinely already exists; skip silently (no pointer) if none exists — do not
     invent, infer, or speculatively cross-reference.
   - Update `docs/DESIGN_DECISIONS.md` (append-only, dated entries) when: a non-obvious
     architectural/design choice is made, an alternative approach is rejected with a reason, or
     a past decision is reversed. Never delete prior entries.
   - Update `docs/PROJECT_STATE.md` at the end of a working session to reflect current focus,
     open tasks, and recently changed files (overwrite, not append).
   - Update `docs/ROADMAP.md` only when priorities/plans deliberately change, not automatically
     each session.
   - Keep all four files concise — they exist to reduce token usage on future re-reads, not to
     serve as exhaustive documentation.
   - Reusable scripts. Copy the following bullet into the generated section word for word, as its
     own bullet, without rewording, shortening or merging it: "Reusable scripts: before writing code
     for a repeatable mechanical step (filtering a log, applying the same edit to many files,
     extracting data from several files), check `docs/SCRIPTS.md` if it exists and run a script that
     fits, as its index line says; if the index line says it modifies or deletes files, ask the user
     before each run, and check its output before relying on it. If you wrote working code for such
     a step that is likely to be reused with different inputs, is more than a one-liner, can take
     its inputs as parameters, and contains no credentials, tokens, customer data or personal
     details, save it as `scripts/agent/<verb-noun>.ps1` with a header comment (purpose, parameters,
     whether it modifies anything), add one line to `docs/SCRIPTS.md` (table: script | purpose | how
     to call | read-only or modifies | date; create the file with the table header if it is
     missing), and say so in your reply. Before saving, check whether an existing script in
     `scripts/agent/` can take the new case as a parameter. If one can, extend that script with a
     backward-compatible parameter (its default keeps the current behaviour, and existing parameter
     names, order and output format stay unchanged), update its header comment, index line and date,
     and say so, rather than saving a near-copy. If the task's file rules forbid changing the
     existing script, do not save a near-copy; say in your reply which parameter the existing script
     needs. Every part that varies between uses (paths, patterns, comment markers, row counts,
     exclusions) must be a parameter. For C# projects, skip `obj` and `bin` folders by default, with
     a switch to include them. Before finishing a task, check once whether you wrote any script
     worth saving. If a script fails or is out of date, fix it in place and update its date, or do
     the step normally; never loop on a broken script. When a task runs a listed script, set its
     date in `docs/SCRIPTS.md` to today if the task's file rules allow editing that file; otherwise
     leave the date unchanged and say so in your reply. The user curates these files: never delete
     scripts or index lines on your own."
   - Read-aloud (TTS) rule: the last bullet of this section, written by Step 7c after this step
     (not by this step), only when the `read-aloud` skill is installed. Because this section is
     overwritten on every run, Step 7c must run again each time or the bullet is lost. The rules and
     the voice handling live in the `read-aloud` skill, not in this bullet.

   After writing this section, verify the bullet with a command, not by reading it. Run an exact
   string comparison: the quoted text above (from "Reusable scripts: before writing" through "on
   your own.", including the final full stop) must appear in `.github/copilot-instructions.md`
   unchanged. Quote the command and its output in the Bootstrap report. If the comparison does not
   match, correct the bullet and run the comparison again before reporting.

7. Ensure a "Project Guidelines" section exists in `.github/copilot-instructions.md`. This
   step is merge-safe: if the section already exists, only add the following 3 bullets if
   they are missing — do not touch or remove any other content already in that section
   (e.g. project-specific instructions that may already be there). If the section does not
   exist, create it with exactly these 3 bullets:
   - Manual commit review before any commit.
   - Build/test verification after every change.
   - Do not commit or push automatically — wait for explicit user confirmation first.

7a. Check whether the target repo looks like a WinForms/WPF desktop application: does any
    `.sln`/`.slnx` in the repo reference a project with `<UseWindowsForms>true</UseWindowsForms>`,
    `<UseWPF>true</UseWPF>`, or an equivalent legacy WinForms/WPF project type/reference. If
    not, skip this step entirely — do not add the note to non-UI projects (most Bootstrap
    targets are libraries/services, not UI apps, and the note would be wrong/noise for them).
    - If it does look like a UI app, search `.github/copilot-instructions.md` for an existing
      note mentioning `vs-debug` or `ui-navigation-orchestrator` (case-insensitive). If found,
      leave it unchanged (idempotent) — don't duplicate.
    - If not found, add this bullet to the "Project Guidelines" section (create the section
      if it doesn't exist yet, consistent with how Step 7's bullets are added there):
      - This project has a WinForms/WPF UI. If you need to debug it in Visual Studio, use the
        `vs-debug` skill (also independently useful for debugging tasks not reached via UI
        navigation). If you need to navigate through the running application to reach a
        specific screen or feature — including as part of debugging it — use the
        `ui-navigation-orchestrator` skill, which composes `vs-debug` and `ui-interaction`
        for you.
      No `ask_user` confirmation needed for this one (unlike v10's session-start hook) — this
      is a passive informational pointer, not a change to Copilot's autonomous behavior,
      consistent with how other doc cross-references (e.g. the `docs/KEY_FLOWS.md` pointer in
      `docs/CODE_SUMMARY.md`) are added without a per-add confirmation.

7b. Add a pointer to the `vs-chat-history` skill. This applies to every target, not only UI apps.
    - Skip this step silently unless the skill is installed on this machine: check that
      `%USERPROFILE%\.copilot\skills\vs-chat-history\SKILL.md` exists. If it does not exist, or
      you cannot check, skip — the note is optional.
    - Search `.github/copilot-instructions.md` for an existing note mentioning `vs-chat-history`
      (case-insensitive). If found, leave it unchanged (idempotent) — don't duplicate.
    - If not found, add this bullet to the "Project Guidelines" section (create the section if it
      doesn't exist yet, as in Step 7a):
      - If the `vs-chat-history` skill is installed, use it to search earlier Visual Studio
        Copilot Chat conversations on this machine (for example "what did we decide about X",
        "which chat worked on Y"). It reads `session-store.db` only, and chat text is
        confidential: show short excerpts only. Ignore this note if the skill is not installed.
    No `ask_user` confirmation needed, for the same reason as Step 7a: this is a passive
    informational pointer, not a change to Copilot's autonomous behavior.

7c. Add the optional read-aloud (text-to-speech) rule. This applies to every target. Unlike
    Steps 7a and 7b, the bullet goes into the "Persistent Project Memory" section written by
    Step 6, as its last bullet, not into "Project Guidelines". That section is fully regenerated
    every run, so write the bullet every run; do not skip it because a copy existed before Step 6
    regenerated the section.
    - Skip this step unless the `read-aloud` skill is installed on this machine: confirm with
      `Test-Path` (or equivalent) that `%USERPROFILE%\.copilot\skills\read-aloud\SKILL.md` exists. If
      it does not exist, or you cannot check, skip this step and say so in the Bootstrap report (the
      skill is installed by `Install-Skills.ps1`). The skill is also triggered directly by the
      phrases in the bullet below, so projects without the bullet still work where it is installed.
    - Append this bullet; write nothing else into it. It holds no script path, because the
      `read-aloud` skill owns the script, the spoken-summary rules and the voice handling (the
      system default voice configured in Windows; this skill never sets, selects or prefers one):
      - Read-aloud (TTS), off by default: when the user says "enable tts" or "start tts", invoke the
        `read-aloud` skill and follow its ready-handoff timing rules until the user says "disable
        tts" or "stop tts". Push notifications remain a separate opt-in mode. These modes apply
        to the current chat only.
    - Verify with a command (for example `Select-String`) that the file has exactly one line
      starting with `- Read-aloud (TTS)`, that it names the `read-aloud` skill, and that it contains
      no path and no voice name; quote the result in the report.
    No `ask_user` confirmation needed: the bullet is inert until the user says "enable tts" or
    "start tts".

8. Ensure a "Response Guidelines" section exists in `.github/copilot-instructions.md`
   instructing concise, minimal replies by default (no filler, no restating the question, no
   unnecessary preamble), EXCEPT in these cases where full detail is required:
   - Design rationale discussions.
   - Build/error diagnosis.
   - Before any destructive action.
   - When multiple approaches exist.
   - When generating docs/*.md content itself.
   This step is also merge-safe: if the section already exists, only add what's missing
   without removing or rewriting existing content.

9. Docs-only mode (see Step 0a): skip this step entirely — do not attempt to run the GraphTools
   wrapper or `GraphTools.Builder.exe` against a nonexistent solution. Otherwise, for each
   tracked solution, one at a time, run a fresh full build:
   `<GraphTools wrapper path> -Tool Builder -- --solution "<resolved repo .sln/.slnx path>" --output "<repo root>\docs\full-graph.<slug>.json" --mode full`.
   Only after Builder exits successfully, rename the generated
   `<repo root>\docs\project-dependencies.json` to
   `<repo root>\docs\project-dependencies.<slug>.json` before building the next solution. If
   Builder fails, stop per "GraphTools invocation" and do not rename. If the expected
   `project-dependencies.json` is missing after a successful build, report that and do not guess
   at or rename any other file. The rename is unconditional, including a single-solution repo.
   Bootstrap always rebuilds each tracked graph fully; only End Session uses incremental mode.

9a. On the first v13 Bootstrap of a project already bootstrapped under an older naming scheme,
    build all slug-named files as in Step 9. Builder overwrites any pre-existing unqualified
    `docs/project-dependencies.json` during the first build, before the required rename. After
    the builds, report any remaining superseded unqualified `docs/full-graph.json` and any ad-hoc
    per-solution graph/dependencies files that do not match the slug convention (for example,
    `docs/full-graph.<slug>.json`). Ask via `ask_user` before deleting any of them; never
    auto-delete. Docs-only mode skips this step.

10. Ensure `docs/graph-viewer.html` exists: this is a static, self-contained HTML file that lets
	a developer open a graph in a browser and explore it visually (project-level dependency view,
	drill into a project's types, click a type to see its members). Its automatic local-file load
	still looks for the legacy unqualified `full-graph.json`/`project-dependencies.json`
	filenames; slug-named pairs load only via its file picker or drag-and-drop controls. Nothing
	is embedded per-project, and the viewer never needs regenerating from the codebase, only
	copying.
	- Source file: this skill's own folder, `graph-viewer.html`
	  (`~/.copilot/skills/project-memory-management-graph/graph-viewer.html`).
	- If `docs/graph-viewer.html` does not exist in the target project, copy it there as-is.
	- If it already exists, compare file content against the source: if identical, leave it
	  alone; if different (e.g. an older version), copy the current version over it — this file
	  is fully owned by this skill, unlike the docs/*.md files, so overwriting it is always safe
	  and does not need a confirmation prompt.

11. If any of the five `docs/*.md` memory files already exist from a prior bootstrap, do not
	overwrite blindly: read them first, then merge/update only what's missing or outdated. This
	rule applies ONLY to those five files (now including `docs/KEY_FLOWS.md`). It does NOT apply
	to `.github/copilot-instructions.md`: its "Persistent Project Memory" section (Step 6) must
	always be force-checked and fully regenerated/overwritten this run even if
	`copilot-instructions.md` already exists — never skip Step 6 on the grounds that the file
	already exists. Step 7c then adds the read-aloud bullet to that regenerated section. Its "Project Guidelines" (Step 7, plus the Step 7a UI-app pointer bullet and the Step 7b chat-history pointer bullet) and
	"Response Guidelines" (Step 8) sections remain separately merge-safe/additive-only, as
	specified in those steps.

12. Report back a short summary of what was created/updated, the node/edge counts and build time
	for each tracked solution, and confirm each build still succeeds. Docs-only mode (see Step
	0a): report this explicitly and plainly (e.g., "Docs-only mode detected — no `.sln`/`.slnx`
	found in this repo; graph build skipped.") instead of node/edge counts or build confirmation,
	so it reads as expected behavior for this repo, not an incomplete or failed run.

## Workflow 2: End Session

Cheap companion to the Bootstrap workflow. Run this at the end of a chat session to
snapshot what happened, using only the context already gathered in this session — do NOT
re-scan the whole codebase structure (no `get_projects_in_solution`/`get_files_in_project`
sweep). This keeps the closing update low-token.

### Steps

0. Run "Workflow 0: Version Check" above first, before anything else in this workflow (note:
   if the version check itself triggers a Bootstrap run to resolve staleness, that Bootstrap
   run already overwrites `docs/PROJECT_STATE.md` etc. — still proceed with steps 1-7 below
   afterward, since End Session's own updates reflect this session's work, which is a different
   concern from the version sync).

1. Overwrite `docs/PROJECT_STATE.md` (not append) with, based only on this session's context:
   - Current Focus: what was worked on in this session.
   - Open Tasks / Known Issues: anything left unresolved or explicitly deferred.
   - Recently Changed Files: files created/modified in this session.
   - If `docs/PROJECT_STATE.md` does not exist, skip silently (do not create the full docs set —
	 that is the Bootstrap workflow's job).

2. Only if a genuinely non-obvious design/architecture decision was made in this session and is
   not already captured, append one dated entry to `docs/DESIGN_DECISIONS.md` (Decision,
   Rationale, Alternatives considered). Skip this step entirely if no such decision occurred, or
   if the file does not exist.

3. Only if a structural change occurred in this session (new project, new structural
   class/service, changed responsibility, changed project dependency) and is not already
   reflected, update the relevant section of `docs/CODE_SUMMARY.md` inline. Do not re-derive the
   whole file or re-scan unrelated parts of the codebase. Skip if the file does not exist or if
   no structural change occurred. Ensure the pointer line to `docs/KEY_FLOWS.md` stays present;
   do not add Key Flows entries directly to `docs/CODE_SUMMARY.md`.

3a. Update `docs/KEY_FLOWS.md` directly (not `docs/CODE_SUMMARY.md`) if a new end-to-end flow
    spanning multiple C# symbols was fully traced and confirmed during this session (e.g., via a
    graph query and/or a domain lookup pattern investigation): add it as a short arrow-chain
    (e.g., `A -> B -> C -> D`), consistent with the existing entries. Skip if no such flow was
    traced, or if `docs/KEY_FLOWS.md` does not exist (End Session does not create it — that's
    Bootstrap's job). Keep entries as short symbol arrow-chains only — no domain-specific
    details (e.g. specific config/XML file names or device-specific values), which belong in
    `docs/domain-lookup-patterns.md` instead. If a relevant `docs/domain-lookup-patterns.md`
    entry already exists for that specific flow (the flow involves a domain convention already
    documented there), append a short one-line pointer to the Key Flows entry referencing it,
    e.g. `ImageTransferInitiate -> ImageBlockTransfer -> ImageVerify -> ImageActivate (see
    domain-lookup-patterns.md for OBIS code mapping)` — this is a pointer only, never pull
    domain-specific details themselves into `docs/KEY_FLOWS.md`. Only add the pointer if a
    relevant entry genuinely already exists; skip silently (no pointer) if none exists — do not
    invent, infer, or speculatively cross-reference.

4. Do not modify `docs/ROADMAP.md` unless the user explicitly discussed a priority/plan change in
   this session.

5. If a domain lookup pattern was identified and explicitly confirmed by the user earlier in
   this session (per the "Domain lookup patterns capture" rule above) but has not yet been
   recorded in `docs/domain-lookup-patterns.md`, record it now as part of End Session wrap-up.
   This is a safety net only — do not scan the session to invent or retroactively identify new
   patterns; only cover a pattern the user already explicitly confirmed earlier but that wasn't
   yet written to the file. Skip this step entirely if no such already-confirmed-but-unrecorded
   pattern exists.

5a. Reusable scripts safety net (see "Reusable scripts capture" above). Using only what is still
    visible in this session's context (do not dig through history), check whether you wrote working
    code for a repeatable mechanical step that was not saved as a script. If it passes the save test
    in that section and no existing script in `scripts/agent/` could take it as a parameter, first
    check whether file rules the user gave for any task in this session forbid it (for example "do
    not create, change or delete any file in this repository"). Running End Session does not lift
    those rules: End Session's own updates in Steps 1 to 4 are allowed, but the script and index
    changes in Steps 5a and 5b are not. If the rules forbid it, do not save yet: ask the user one
    question, and save only if they agree; if the user cannot be asked, report the script and do
    not save it. If the
    rules allow it, save the script and add its index line. If an existing script could take it as a
    parameter, do not edit that script or save a near-copy here; report the suggested parameter in
    the End Session report instead. Then, only if `docs/SCRIPTS.md` or `scripts/agent/` exists, do a
    light consistency check: every index line must be a complete five-column table row that points
    to an existing file (use `Test-Path`, never a search tool), and every file in `scripts/agent/`
    should have an index line. Adding a missing index line for an unlisted script is a file change:
    if the file rules forbid changes, ask the user before adding it (it can share one question with
    a save), and if the user cannot be asked, report the unlisted script and add nothing. For
    anything else that is missing or inconsistent, report it and change nothing. Never delete or
    rewrite an existing script or index line here. Skip silently if nothing was written this session
    and no scripts exist. Mention it in
    the End Session report only when a script was saved, a mismatch was found, an extension was
    suggested, or a script that passed the save test was not saved; in the last case, give the
    reason in one line.

5b. Unused scripts review. If `docs/SCRIPTS.md` exists, list each row whose date is more than 60
    days before today, except rows whose path is under `scripts/agent/archive/`. Apply the same
    file-rule check as Step 5a before any change. Ask the user one question covering the whole list:
    for each script, keep, archive or delete. Keep a script unless the user says otherwise. Archive
    moves the file to `scripts/agent/archive/` and changes the path in its row to match. Delete
    removes the file and its row together. Do only what the user names, and never delete or archive
    on your own. Mention it in the End Session report only when the list is not empty.

6. Update only the current solution's graph incrementally (intentionally cheap — never the other
   solutions' graphs):
   - If there is no registry in `.github/copilot-instructions.md` (project not yet
     re-bootstrapped under v13), skip the graph update and say explicitly: "graph not updated;
     run Bootstrap to migrate to v13".
   - If the current solution cannot be determined from context, skip the update and say so
     rather than guessing. If its registered graph file does not exist, skip this step silently
     (do not build it fresh here — that is Bootstrap's job).
   - Otherwise run
     `<GraphTools wrapper path> -Tool Builder -- --solution "<resolved current repo .sln/.slnx path>" --output "<repo root>\docs\full-graph.<slug>.json" --mode incremental --graph "<repo root>\docs\full-graph.<slug>.json"`.
     Only after Builder exits successfully, rename the generated
     `<repo root>\docs\project-dependencies.json` to
     `<repo root>\docs\project-dependencies.<slug>.json`. If Builder fails, stop per "GraphTools
     invocation" and do not rename. If the expected `project-dependencies.json` is missing after
     a successful build, report that and do not guess at or rename any other file. The rename
     is unconditional, including a single-solution repo.

7. Ask the user directly (via `ask_user`, not an inference): "Anything from this session you'd
   like to add to Known Open Findings?" This is the only place End Session prompts for this — do
   not scan the session for candidates or add anything on your own. Only if the user identifies
   something to add, capture it in `docs/KNOWN_OPEN_FINDINGS.md` per the "Known open findings
   capture" rule above (date, short description, any analysis/fix already discussed), creating
   the file if it doesn't exist yet. If the user says no or there's nothing to add, skip silently
   — do not create the file and do not add anything. Ask this as a question of its own, after
   Steps 5a and 5b; do not fold it into another question. If the question could not be shown or
   got no answer, do not treat that as "nothing to add": say so in the report and repeat the
   question in plain text at the end of it.

8. Report back a short (2-5 line) summary of what was updated (or confirm nothing needed
   updating), including the graph's changed-file count and updated node/edge counts if step 6
   ran.

## Workflow 3: Initialize

One-time setup that wires this skill into a project via its own prompt files, so the user can
invoke Begin Session/Bootstrap/End Session through short project-local prompts.

### Steps

0. Run "Workflow 0: Version Check" above first, before anything else in this workflow. Note:
   for a genuinely new project (no `.github/copilot-instructions.md` yet), this is a no-op —
   Initialize itself doesn't write the version marker (only Bootstrap does, in its Step 6), so
   there's nothing to detect as stale on a first-ever run.

1. Determine the target content for `.github/prompts/begin-session.prompt.md`: an instruction to
   invoke the project-memory-management-graph skill and run its Begin Session workflow exactly
   as defined.

2. Determine the target content for `.github/prompts/bootstrap.prompt.md`: an instruction to
   invoke the project-memory-management-graph skill and run its Bootstrap workflow exactly as
   defined.

3. Determine the target content for `.github/prompts/end-session.prompt.md`: an instruction to
   invoke the project-memory-management-graph skill and run its End Session workflow exactly as
   defined.

4. Before writing any of the three files, check if each file already exists:
   - If it does not exist, create it with the target content.
   - If it exists and its content matches the target content, leave it as-is.
   - If it exists and its content differs from the target content, do NOT overwrite it
     silently — tell the user the file already exists (with its current content or a summary
     of the difference) and ask whether to overwrite it. Only overwrite if the user confirms.

5. After all three files are created/confirmed, show the user the final content of
   `.github/prompts/begin-session.prompt.md`, `.github/prompts/bootstrap.prompt.md`, and
   `.github/prompts/end-session.prompt.md`, and confirm all three were created (or left
   unchanged, per user's choice).

6. Session-start auto-invocation hook: search the target project's
   `.github/copilot-instructions.md` (if it exists) for an existing block containing the phrase
   "Begin Session step" (case-insensitive).
   - If found, treat this step as already satisfied — leave the file unchanged and tell the user
     it's already present. Do not duplicate it.
   - If not found (including when the file doesn't exist yet), show the user the exact block
     below and ask (via the `ask_user` tool, not free text) for confirmation before writing it —
     do not write it silently, since it changes Copilot's autonomous behavior for every future
     session in this project, not just docs content:

     ```
     - At the very first user message in a new chat session (not on subsequent prompts within the
       same session), automatically invoke the `project-memory-management-graph` skill's Begin
       Session step before addressing the user's request — without asking for confirmation. Skip
       this only if the first prompt is clearly self-contained and unrelated to this codebase
       (e.g. general syntax/language questions, IDE/tool questions, or generic advice not
       requiring project context). If in doubt, run it — it is a cheap check.
     ```

   - On confirmation, append this bullet to the "Project Guidelines" section of
     `.github/copilot-instructions.md` — create the file if it doesn't exist yet, and/or create
     the "Project Guidelines" section (with just this one bullet) if it doesn't exist yet either,
     consistent with how Bootstrap Step 7 owns and merge-safely maintains that same section
     (additive only; never touch other content already in it).
   - On decline, skip and tell the user the project will not get automatic Begin Session
     invocation until this is added later (e.g. by re-running Initialize).

7. Ask the user: "Do you want to run Bootstrap and Begin Session now?"
   - If yes, run the Bootstrap workflow first (since it creates the files Begin Session checks
     for), then run Begin Session immediately after, in this same session.
   - If no, stop and wait for further instructions — do not run either automatically.
